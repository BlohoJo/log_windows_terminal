# logterminal.ps1

Run a long batch file (or any command line) in Windows Terminal, **see its output live with all
its colours**, and get a plain-text log that contains **exactly what was displayed** – no ANSI
escape codes, no duplicated progress-bar redraws, no invisible characters. Optionally also writes
an `.html` and/or `.rtf` copy with text and background colours.

Single file, no modules, no installs. Works with Windows PowerShell 5.1 and PowerShell 7.

## Requirements

* Windows 10 version 1809 (October 2018 Update) or later – 22H2 is fine. Windows 11 works too.
  (The script uses the Windows pseudo console, ConPTY, which appeared in 1809.)
* Windows PowerShell 5.1 (built in) or PowerShell 7.
* Windows Terminal recommended; the classic console window also works.

## Usage

```powershell
.\logterminal.ps1 mybatchfile.bat "C:\temp\mybatchfile.log"
.\logterminal.ps1 mybatchfile.bat "C:\temp\mybatchfile.log" -rtf -html
```

The second example writes `C:\temp\mybatchfile.log`, `C:\temp\mybatchfile.html` and
`C:\temp\mybatchfile.rtf` (same folder and base name as the log).

If your execution policy blocks scripts, run it like this (from PowerShell or from cmd):

```powershell
powershell -ExecutionPolicy Bypass -File .\logterminal.ps1 mybatchfile.bat "C:\temp\mybatchfile.log" -rtf -html
```

or with PowerShell 7: `pwsh -ExecutionPolicy Bypass -File .\logterminal.ps1 ...`

### Parameters

| Parameter           | Meaning |
|---------------------|---------|
| `Command` (pos. 1)  | Batch file or any command line. It is run as `cmd.exe /s /c "<Command>"`, so anything that works at a cmd prompt works here. Quote it if it contains spaces or arguments: `'"C:\my dir\build.bat" release'`. |
| `LogPath` (pos. 2)  | Plain-text log file. Missing folders are created. |
| `-Html`             | Also write `<base>.html` (dark page, Windows Terminal "Campbell" colours). |
| `-Rtf`              | Also write `<base>.rtf` (Consolas, text + background colours; opens in Word / WordPad / LibreOffice). |
| `-Append`           | Append to existing output files instead of overwriting. |
| `-NoHeader`         | Do not write the command line (`<current folder>><command you typed>`) as the first line of the files. |
| `-NoLineBreaks`     | Join lines that were broken at the right edge of the window back into one long line in the files. Every row that is filled to the last column is joined with the row below it, so a line that is *exactly* as wide as the window gets joined with the next line too (see notes). |
| `-KeepWrap`         | Write every screen row as its own log line, even where the emulator knows a line was soft-wrapped. |
| `-Width`, `-Height` | Force the size of the pseudo console (default: the current window size). |
| `-RawDump <file>`   | Diagnostic: also save the raw byte stream from the pseudo console (escape codes included). Attach it when reporting a logging problem. |
| `-AutoKeys <text>`, `-AutoKeysDelay <sec>`, `-AutoKeysWhen <regex>` | Type `<text>` into the child automatically, after the delay or as soon as the screen text matches the regex (unattended runs / tests). |

Switch names are case-insensitive, so `-rtf -html` as in the examples is fine.
`Get-Help .\logterminal.ps1 -Full` shows the built-in help.

The script's exit code is the exit code of the command (`$LASTEXITCODE` after the run).
Exit code 2 = wrong usage, 3 = could not start (no ConPTY, log file locked, ...).

### Try it

```powershell
.\logterminal.ps1 .\test_colors.bat .\out\test_colors.log -html -rtf
$LASTEXITCODE        # 7 - set by test_colors.bat on purpose
notepad .\out\test_colors.log
```

`test_colors.bat` prints ANSI colours (16, 256 and 24-bit), legacy console colours
(`Write-Host -ForegroundColor`, `color 0A`), a progress bar that redraws with CR, a two-line
status that redraws with cursor-up, a long line that wraps, Unicode text, tabs, a `choice` prompt
(to check that your keyboard reaches the batch) and a window-title escape. In the `.log` every
line must appear once, the progress bar only as `100%`, and there must be no escape codes.

## How it works

Piping, `Start-Transcript` or `Tee-Object` strip colours because programs notice they are not
writing to a console; and stripping escape codes out of a raw stream gives duplicated lines and
garbage because of cursor movement and screen repaints. So instead:

1. The command runs inside a **pseudo console** (ConPTY) that has the same size as your terminal
   window. The child processes see a real console and keep producing colours – ANSI sequences as
   well as legacy console attributes, which ConPTY converts to ANSI.
2. The raw output stream is **passed straight through to your terminal**, so you see everything
   live, in colour. Your keyboard is forwarded to the child, so `pause`, `set /p`, `choice` and
   Ctrl+C (`Terminate batch job (Y/N)?`) behave as in a normal cmd window. Window resizes are
   forwarded as well. When the pseudo console asks for it (`ESC[?9001h`, newer conhost versions
   on Windows 11 / Server 2022+), keys are forwarded as complete win32-input-mode key records,
   so arrow keys, function keys and modifier combinations arrive intact and `choice` does not
   discard them; older systems (Windows 10) get plain characters as before.
3. The same stream is fed to a **built-in terminal emulator** (screen buffer with per-cell
   colours/attributes; handles CR, LF, BS, tabs, SGR colours, cursor positioning, erase,
   insert/delete, scroll regions, alternate screen, wrapping, UTF-8 split across reads, ...).
   ConPTY repaints the screen with cursor moves; the emulator turns that back into what is really
   shown.
4. **The files are written while the command runs.** When a line scrolls off the top of the
   emulated screen it cannot change any more, so it is appended to the log (and `.html` / `.rtf`)
   for good. The rows that are still on screen can still change (progress bars, prompts), so they
   are written as a *provisional tail* after the committed lines, followed by the closing
   `</pre></body></html>` / `}`; on the next update that tail is cut off and rewritten. Updates
   happen at most every 250 ms while there is output (and at least once a second), and each one is
   flushed to disk. So at any moment the `.log`, `.html` and `.rtf` hold the whole session up to
   the last fraction of a second and are complete, valid files – a crash or a killed window loses
   at most the last update. If the batch clears the screen (`cls`), what was visible is committed
   first, so nothing you saw is lost.
5. **Closing the window** (the X button), logging off or shutting down: Windows gives the process a
   few seconds; a console control handler uses them to write the final screen and close the files
   properly (PowerShell's `finally` does not run in that case). Ctrl+Break / errors go through a
   `try/finally` that does the same.

The first line of each file is the command line, the way a cmd prompt shows it, e.g.
`E:\USER\test>.\logterminal.ps1 test_colors.bat .\result\test_colors.log -html -rtf`
(when started with `pwsh -File` / `powershell -File` it shows that command line instead).
Use `-NoHeader` to leave it out. With `-Append` every run gets its own header line.

Before the command starts, the script scrolls the current window contents into the terminal's
scrollback and starts at the top of a clean window – this is what keeps the absolute cursor
positions that ConPTY emits in line with your window. It looks like `cls`, but it is only a scroll:
nothing is erased; scroll up to see it.

**After updating the script, open a new PowerShell window.** The compiled C# part stays loaded in
a PowerShell session and cannot be replaced; the script detects an older loaded version and asks
you to open a new window instead of silently running old code.

## Output formats

* **.log** – UTF-8 (no BOM), Windows line endings, trailing spaces removed, tabs expanded to the
  columns they occupied on screen. Lines that wrap at the window edge are written as they appear on
  screen unless you pass `-NoLineBreaks` (see notes).
* **.html** – one `<pre>` block on a dark background, `<span>` elements for foreground/background
  colours (bold renders as the bright colour, like Windows Terminal). The file is a complete
  document after every update, so it opens in a browser (refresh to see progress) while the run
  is in progress or after a crash.
* **.rtf** – Consolas 9 pt, landscape, colour table with the 16 Campbell colours plus the xterm
  256-colour palette (24-bit colours are mapped to the nearest entry). Lines are padded to the
  terminal width with the dark background so the page looks like the terminal. Written
  incrementally and closed with `}` after every update, so it opens in Word/WordPad during the run
  and after a crash.

## Limitations / notes

- **The CMD `color` command recolours the whole screen.** `color 0A` does not just affect new text: it rewrites
  the colour of every cell currently in the window (try it in a plain cmd window), and ConPTY then repaints the
  window in that colour. logterminal records what the screen shows, so lines that are still on screen at that
  moment are logged in the new colour, while lines that had already scrolled off keep the colours they had.
  A batch file that does `color 0A` at the top is fine (everything is green, as displayed); one that switches
  colours back and forth mid-run will leave the still-visible lines in the last colour. `test_color_command.bat`
  demonstrates this.

* **Long lines wrap in the files like on screen.** The emulator joins soft-wrapped lines when the
  terminal stream lets it see the wrap, but ConPTY on Windows 10 sends a wrapped line as `text + CR LF`,
  exactly like a line that ends there, so in practice the files show the same line breaks as the window.
  `-NoLineBreaks` joins every row that is filled to the last column with the row below it; the only
  thing it gets wrong is a line that is exactly as wide as the window, which is then glued to the next
  line. Alternatively run in a wide window, or pass `-Width 300`, so fewer lines wrap at all.
* Legacy colours set with `color`/`SetConsoleTextAttribute` arrive as the 16 standard colours
  and are shown with Windows Terminal's default *Campbell* palette in the `.html`/`.rtf`. If you
  use a different colour scheme in Windows Terminal, the live display uses your scheme while the
  files use Campbell.
* Only the final state of full-screen programs (anything using the alternate screen, e.g. some
  editors) is logged, as it looked when the program exited.
* Resizing the window during the run is supported, but programs that repaint their whole screen
  after a resize may cause a few lines to be logged twice. Best to leave the window size alone
  during long runs.
* The log reflects the *displayed* text: a program that overwrites a line keeps only the last
  version, exactly as you see it on screen.
* The first run in a PowerShell session takes a second longer: the embedded C# is compiled
  in memory with the compiler that ships with Windows (nothing is installed, nothing is written
  to disk apart from your log files).

## Files

* `logterminal.ps1` – the script (everything is in this one file)
* `test_colors.bat` – demo/verification batch file
* `src/` – the embedded C# as a separate file plus `build.py`, which re-embeds it into the `.ps1`
* `tests/` – emulator/log-writer unit tests (`run_tests.sh`; needs mono `mcs` on Linux/macOS or
  `csc` on Windows)
