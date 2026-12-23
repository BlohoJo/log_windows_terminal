<#
.SYNOPSIS
    Runs a batch file (or any command line) in Windows Terminal with live, coloured output
    and writes exactly what is displayed to a plain-text log (optionally also .html / .rtf).

.DESCRIPTION
    logterminal.ps1 starts the command through cmd.exe inside a Windows pseudo console (ConPTY).
    Because the child processes see a real console, they keep producing colours (ANSI escape
    sequences as well as legacy console colours such as "color 0A" or Write-Host -ForegroundColor).

    The raw output stream is passed straight through to the terminal you are sitting in, so you
    see everything live. The same stream is fed to a built-in terminal emulator that keeps track
    of the screen. Whenever a line scrolls off the top of the (emulated) screen it is final and is
    appended to the log for good. That is how progress bars that redraw themselves with CR or
    cursor movement end up in the log as the final text only - no duplicates, no escape codes.
    The rows that are still on screen are written too, as a "provisional" end of the file that is
    rewritten (up to 4 times per second, at least once per second) until they become final.

    Keyboard input is forwarded to the child, so "pause", "set /p", "choice" and Ctrl+C work as in
    a normal cmd window.

    Output files:
      <LogPath>            plain text, UTF-8, one line per displayed line, trailing spaces removed
      <base>.html          (with -Html) dark page, Windows Terminal "Campbell" colours
      <base>.rtf           (with -Rtf)  Consolas, text and background colours (Word / WordPad)
    where <base> is LogPath without its extension. All files are written while the command runs
    and flushed to disk at least once per second. At every flush each file holds everything shown
    so far and is complete (the .html / .rtf closing tags are always present), so a crash, Ctrl+C
    or a killed process loses at most the last second. When the console window is closed, the
    script uses the few seconds Windows allows to write the final screen and close the files.

    The first line of each file is the command as typed, prompt style
    (e.g. "E:\USER\test>.\logterminal.ps1 test_colors.bat .\result\test_colors.log -html -rtf").
    Use -NoHeader to leave it out.

    When the script starts, the current window content is scrolled up into the scrollback (it is
    not erased) so the pseudo console's cursor positions line up with the window.

.PARAMETER Command
    Batch file or command line to run (executed as: cmd.exe /s /c "<Command>").
    Quote it if it contains spaces or arguments, e.g. '"C:\my dir\build.bat" release'.

.PARAMETER LogPath
    Path of the plain-text log file. Missing folders are created.

.PARAMETER Html
    Also write <base>.html with text and background colours.

.PARAMETER Rtf
    Also write <base>.rtf with text and background colours.

.PARAMETER Append
    Append to existing output files instead of overwriting them.

.PARAMETER NoHeader
    Do not write the "<current folder>><command line>" header line at the top of the output files.

.PARAMETER KeepWrap
    Write each screen row as its own log line, exactly as laid out on screen, even where the emulator
    knows that a line was soft-wrapped. (Cannot be combined with -NoLineBreaks.)

.PARAMETER NoLineBreaks
    Join lines that were broken at the right edge of the terminal window back into one long line in
    the .log/.html/.rtf. ConPTY on Windows 10 sends a wrapped line as "text + CR LF", which cannot be
    told apart from a line that really ends there, so this option joins every row that is filled to the
    last column with the row below it. Side effect: a line that is exactly as wide as the window is
    joined with the next line as well. Tip: run with a wider window (or -Width 300) so that fewer lines
    wrap in the first place.

.PARAMETER Width
    Override the width (columns) of the pseudo console. Default: current window width.

.PARAMETER Height
    Override the height (rows) of the pseudo console. Default: current window height.

.PARAMETER RawDump
    Diagnostic: also write the raw, unprocessed byte stream received from the pseudo console
    (escape codes included) to this file. Useful when reporting a logging problem.

.PARAMETER AutoKeys
    Text to type into the child process automatically, AutoKeysDelay seconds after start
    (for unattended runs / tests, e.g. -AutoKeys 'N').

.PARAMETER AutoKeysDelay
    Seconds to wait before sending -AutoKeys. Default: 5. Ignored when -AutoKeysWhen is given.

.PARAMETER AutoKeysWhen
    Regular expression; -AutoKeys is sent as soon as the text currently on screen matches it
    (e.g. -AutoKeysWhen 'Press any key'), instead of after a fixed delay.

.EXAMPLE
    .\logterminal.ps1 mybatchfile.bat "C:\temp\mybatchfile.log" -rtf -html
    Runs mybatchfile.bat and writes C:\temp\mybatchfile.log, C:\temp\mybatchfile.html and
    C:\temp\mybatchfile.rtf.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\logterminal.ps1 "build.bat release" .\logs\build.log
    Runs from a cmd prompt without changing the execution policy.

.EXAMPLE
    .\logterminal.ps1 'dir /s C:\Windows\System32' dir.log -Append

.INPUTS
    None.

.OUTPUTS
    None. The script's exit code is the exit code of the command.

.NOTES
    Requires Windows 10 version 1809 or later (ConPTY) and Windows PowerShell 5.1 or PowerShell 7.
    No modules, no installs - everything is in this one file.
    Exit code 2 = usage error, 3 = could not start (e.g. ConPTY missing, log file locked).
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command,

    [Parameter(Position = 1)]
    [string]$LogPath,

    [switch]$Html,
    [switch]$Rtf,
    [switch]$Append,
    [switch]$KeepWrap,
    [switch]$NoLineBreaks,
    [switch]$NoHeader,
    [int]$Width = 0,
    [int]$Height = 0,
    [string]$RawDump = '',
    [string]$AutoKeys = '',
    [int]$AutoKeysDelay = 5,
    [string]$AutoKeysWhen = ''
)

Set-StrictMode -Version 2
if ($KeepWrap -and $NoLineBreaks) { Write-Host 'logterminal: -KeepWrap and -NoLineBreaks cannot be combined.' -ForegroundColor Red; exit 2 }
$ErrorActionPreference = 'Stop'

# The command as typed, for the header line of the output files. $MyInvocation.Line is empty when the
# script was started with "powershell -File ..."; the process command line is used then.
$invocationText = ''
try { $invocationText = [string]$MyInvocation.Line } catch { }
if ([string]::IsNullOrWhiteSpace($invocationText)) {
    $invocationText = [Environment]::CommandLine
    # "C:\Program Files\PowerShell\7\pwsh.exe" -File ...  ->  pwsh -File ...
    $invocationText = $invocationText -replace '^\s*"?(?:[^"]*\\)?((?:pwsh|powershell)(?:_ise)?)(?:\.exe)?"?', '$1'
}
$invocationText = $invocationText.Trim()

function Show-Usage {
    Write-Host ''
    Write-Host 'Usage:  .\logterminal.ps1 <command or batch file> <logfile> [-Html] [-Rtf] [-Append] [-KeepWrap] [-NoLineBreaks] [-NoHeader]'
    Write-Host 'Example: .\logterminal.ps1 mybatchfile.bat "C:\temp\mybatchfile.log" -rtf -html'
    Write-Host 'Help:    Get-Help .\logterminal.ps1 -Full'
    Write-Host ''
}

if ([string]::IsNullOrWhiteSpace($Command) -or [string]::IsNullOrWhiteSpace($LogPath)) {
    Write-Host 'logterminal: both a command and a log file path are required.' -ForegroundColor Red
    Show-Usage
    exit 2
}

if ($env:OS -ne 'Windows_NT' -or -not [System.IO.Path]::DirectorySeparatorChar.Equals([char]'\')) {
    Write-Host 'logterminal: this script uses the Windows pseudo console (ConPTY) and only runs on Windows 10 1809 or later.' -ForegroundColor Red
    exit 3
}

# ---------------------------------------------------------------------------------------------
# Embedded C# (terminal emulator, log writers, ConPTY host). Compiles with the C# 5 compiler used
# by Windows PowerShell 5.1 and with PowerShell 7.
# ---------------------------------------------------------------------------------------------
$LogTerminalSource = @'
__CSHARP__
'@

if (('LogTerminal.PtySession' -as [type]) -and -not (('LogTerminal.BuildInfo' -as [type]) -and [LogTerminal.BuildInfo]::Id -eq '__BUILD_ID__')) {
    # .NET cannot unload types: an older version of this script already ran in this PowerShell window
    Write-Host 'logterminal: an older version of logterminal.ps1 was already loaded in this PowerShell session.' -ForegroundColor Red
    Write-Host '             Open a new PowerShell window (or tab) and run the script again.' -ForegroundColor Red
    exit 3
}
if (-not ('LogTerminal.PtySession' -as [type])) {
    try {
        Add-Type -TypeDefinition $LogTerminalSource -Language CSharp -ErrorAction Stop
    }
    catch {
        Write-Host 'logterminal: failed to compile the embedded C# code.' -ForegroundColor Red
        Write-Host $_.Exception.Message -ForegroundColor Red
        exit 3
    }
}

if (-not [LogTerminal.HostConsole]::IsConPtyAvailable()) {
    Write-Host 'logterminal: CreatePseudoConsole is not available. Windows 10 version 1809 (October 2018 Update) or later is required.' -ForegroundColor Red
    exit 3
}

# ----- resolve paths -------------------------------------------------------------------------
$cwd = $null
try { if ($PWD.Provider.Name -eq 'FileSystem') { $cwd = $PWD.ProviderPath } } catch { }
if (-not $cwd) { $cwd = [System.IO.Directory]::GetCurrentDirectory() }

$logFull = $LogPath
if (-not [System.IO.Path]::IsPathRooted($logFull)) { $logFull = Join-Path $cwd $logFull }
$logFull = [System.IO.Path]::GetFullPath($logFull)
$logDir = [System.IO.Path]::GetDirectoryName($logFull)
$baseName = [System.IO.Path]::GetFileNameWithoutExtension($logFull)
if ([string]::IsNullOrEmpty($baseName)) { $baseName = 'logterminal' }
$htmlFull = Join-Path $logDir ($baseName + '.html')
$rtfFull = Join-Path $logDir ($baseName + '.rtf')

try {
    if (-not (Test-Path -LiteralPath $logDir -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $logDir -Force)
    }
}
catch {
    Write-Host ("logterminal: cannot create the output folder '{0}': {1}" -f $logDir, $_.Exception.Message) -ForegroundColor Red
    exit 3
}

# ----- build the command line ----------------------------------------------------------------
$cmdText = $Command.Trim()
if ($cmdText -notmatch '^"' -and $cmdText -match '\s') {
    # a path with spaces that was passed unquoted (e.g. via tab completion): quote it for cmd
    $candidate = $cmdText
    if (-not [System.IO.Path]::IsPathRooted($candidate)) { $candidate = Join-Path $cwd $candidate }
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { $cmdText = '"' + $cmdText + '"' }
}
elseif ($cmdText -notmatch '\s' -and $cmdText -match '\.(bat|cmd)$') {
    $candidate = $cmdText
    if (-not [System.IO.Path]::IsPathRooted($candidate)) { $candidate = Join-Path $cwd $candidate }
    if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
        Write-Host ("logterminal: warning - '{0}' was not found in '{1}'; cmd.exe will search the PATH." -f $cmdText, $cwd) -ForegroundColor Yellow
    }
}
$comSpec = $env:ComSpec
if ([string]::IsNullOrEmpty($comSpec)) { $comSpec = 'cmd.exe' }
$cmdLine = '"' + $comSpec + '" /s /c "' + $cmdText + '"'
Write-Verbose ("command line: " + $cmdLine)

# ----- run -----------------------------------------------------------------------------------
$ESC = [char]27
$hostConsole = $null
$emulator = $null
$session = $null
$exitCode = 1
$finished = $false
$startedAt = Get-Date

try {
    $hostConsole = New-Object LogTerminal.HostConsole
    $cols = 0; $rows = 0; $cursorRow = 0
    [void]$hostConsole.GetWindow([ref]$cols, [ref]$rows, [ref]$cursorRow)
    if ($Width -gt 0) { $cols = $Width }
    if ($Height -gt 0) { $rows = $Height }
    if ($cols -lt 20) { $cols = 20 }
    if ($rows -lt 3) { $rows = 3 }

    $emulator = New-Object LogTerminal.Emulator($cols, $rows, (-not $KeepWrap))
    if ($NoLineBreaks) { $emulator.JoinFullRows = $true }
    try {
        $emulator.AddSink((New-Object LogTerminal.TextSink($logFull, [bool]$Append)))
        if ($Html) { $emulator.AddSink((New-Object LogTerminal.HtmlSink($htmlFull, [bool]$Append, ('logterminal - ' + $cmdText)))) }
        if ($Rtf) { $emulator.AddSink((New-Object LogTerminal.RtfSink($rtfFull, [bool]$Append, $cols))) }
    }
    catch {
        $msg = $_.Exception.Message
        if ($_.Exception.InnerException) { $msg = $_.Exception.InnerException.Message }
        Write-Host ("logterminal: cannot open the output file: {0}" -f $msg) -ForegroundColor Red
        Write-Host '             (is it open in another program, or is the folder read-only?)' -ForegroundColor Red
        $emulator.CloseSinks()
        exit 3
    }

    if (-not $NoHeader) {
        $emulator.WriteText($cwd + '>' + $invocationText)
    }
    # create the files on disk right away (header, or empty files)
    [void]$emulator.FlushLive()

    Write-Verbose ("pseudo console size: {0}x{1}; log: {2}" -f $cols, $rows, $logFull)

    $session = New-Object LogTerminal.PtySession($cmdLine, $cwd, $emulator, $hostConsole, $cols, $rows)
    if ($RawDump) { $session.SetRawDump($RawDump) }
    $hostConsole.EnableVtModes()
    if ($hostConsole.OutputIsConsole -and $Width -le 0 -and $Height -le 0) {
        # Scroll what is currently on screen into the scrollback and home the cursor, so that the
        # absolute cursor positions ConPTY emits line up with the terminal window.
        $hostConsole.Write("`r" + ("`n" * $rows) + $ESC + '[H')
    }
    $session.Start()
    if ($hostConsole.InputIsConsole -or $hostConsole.OutputIsConsole) {
        # closing the window skips the finally block below; this writes and closes the files instead
        try { $session.InstallCloseHandler() } catch { Write-Verbose ("close handler not installed: " + $_.Exception.Message) }
    }

    $lastFlush = [DateTime]::UtcNow
    $autoKeysSent = ($AutoKeys -eq '')
    while (-not $session.WaitForExit(200)) {
        if (-not $autoKeysSent) {
            # unattended use / tests: type these keys into the child when a prompt appears or after a delay
            $due = $false
            if ($AutoKeysWhen) {
                [System.Threading.Monitor]::Enter($session.EmulatorLock)
                try { $due = ($emulator.ScreenText() -match $AutoKeysWhen) } finally { [System.Threading.Monitor]::Exit($session.EmulatorLock) }
            }
            elseif (((Get-Date) - $startedAt).TotalSeconds -ge $AutoKeysDelay) { $due = $true }
            if ($due) {
                $session.SendText($AutoKeys)
                $autoKeysSent = $true
                Write-Verbose ("AutoKeys sent after {0:0.0}s (win32-input-mode: {1})" -f ((Get-Date) - $startedAt).TotalSeconds, $emulator.Win32InputMode)
            }
        }
        $c = 0; $r = 0; $dummy = 0
        if ($Width -le 0 -and $Height -le 0 -and $hostConsole.GetWindow([ref]$c, [ref]$r, [ref]$dummy)) {
            if ($c -ne $cols -or $r -ne $rows) {
                $cols = $c; $rows = $r
                $session.Resize($cols, $rows)
            }
        }
        if (([DateTime]::UtcNow - $lastFlush).TotalMilliseconds -ge 1000) {
            $session.Flush()
            $lastFlush = [DateTime]::UtcNow
        }
    }
    $exitCode = $session.Finish()
    $finished = $true
    if ($session.ReaderError) {
        Write-Host ''
        Write-Host ("logterminal: output reader stopped with an error - {0}" -f $session.ReaderError.ToString()) -ForegroundColor Red
    }
}
catch {
    Write-Host ''
    Write-Host ("logterminal: error - {0}" -f $_.Exception.Message) -ForegroundColor Red
    if (-not $session) { $exitCode = 3 }
}
finally {
    # Runs on normal exit, on errors and when the script is stopped with Ctrl+Break.
    if ($session) {
        if (-not $finished) {
            try { $exitCode = $session.Finish() } catch { }
        }
        if ($emulator) {
            [System.Threading.Monitor]::Enter($session.EmulatorLock)
            try {
                try { $emulator.Finish() } catch { }
                try { $emulator.FlushIfDirty() | Out-Null } catch { }
                try { $emulator.CloseSinks() } catch { }
            }
            finally { [System.Threading.Monitor]::Exit($session.EmulatorLock) }
        }
        try { $session.Dispose() } catch { }
    }
    elseif ($emulator) {
        try { $emulator.Finish() } catch { }
        try { $emulator.CloseSinks() } catch { }
    }
    if ($hostConsole -and $hostConsole.VtEnabled) {
        try {
            $hostConsole.Write($ESC + '[0m' + $ESC + '[?25h')
            if ($emulator -and $emulator.CursorX -gt 0) { $hostConsole.Write("`r`n") }
        }
        catch { }
        try { $hostConsole.RestoreModes() } catch { }
    }
}

if ($emulator) {
    $elapsed = (Get-Date) - $startedAt
    $extra = ''
    if ($Html) { $extra += ', ' + $htmlFull }
    if ($Rtf) { $extra += ', ' + $rtfFull }
    Write-Host ("logterminal: exit code {0}, {1} lines written to {2}{3} ({4:hh\:mm\:ss} elapsed)" -f $exitCode, $emulator.LineCount, $logFull, $extra, $elapsed) -ForegroundColor DarkGray
}
exit $exitCode
