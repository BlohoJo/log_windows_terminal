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
// LogTerminal - embedded C# (must compile with the C# 5 compiler used by Windows PowerShell 5.1)
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace LogTerminal
{
    // Lets the script detect that an older build of these types is already loaded in this PowerShell session.
    public static class BuildInfo
    {
        public const string Id = "925f7a8a6e3c";
    }

    // ------------------------------------------------------------------
    // Screen model
    // ------------------------------------------------------------------
    public struct Cell
    {
        public string Text;   // null = blank cell
        public int Fg;        // -1 = default, 0..255 = palette index, TRUECOLOR|rgb = 24-bit
        public int Bg;
        public byte Attr;     // Emulator.A_* flags
        public byte Wide;     // 0 = normal, 1 = wide lead cell, 2 = continuation of a wide char
    }

    public sealed class Row
    {
        public Cell[] Cells;
        public bool Wrapped;  // soft-wrapped: the logical line continues on the next row

        public Row(int cols, int fg, int bg)
        {
            Cells = new Cell[cols];
            Fill(0, cols, fg, bg);
        }

        public void Fill(int from, int to, int fg, int bg)
        {
            for (int i = from; i < to; i++)
            {
                Cells[i].Text = null;
                Cells[i].Fg = fg;
                Cells[i].Bg = bg;
                Cells[i].Attr = 0;
                Cells[i].Wide = 0;
            }
        }

        public bool IsBlank()
        {
            for (int i = 0; i < Cells.Length; i++)
            {
                if (Cells[i].Text != null) return false;
            }
            return true;
        }
    }

    public interface ILineSink
    {
        void OnLine(Cell[] cells, int count);
        // Rows that are still on screen (they can change): replaces the previous provisional tail.
        void WriteProvisional(List<Cell[]> lines);
        void Flush();
        void Close();
    }

    // ------------------------------------------------------------------
    // Colors (Windows Terminal "Campbell" palette + xterm 256 palette)
    // ------------------------------------------------------------------
    public static class Palette
    {
        public static readonly int[] Rgb = BuildPalette();
        public const int DefaultFg = 0xCCCCCC;
        public const int DefaultBg = 0x0C0C0C;

        private static int[] BuildPalette()
        {
            int[] p = new int[256];
            int[] campbell = new int[] {
                0x0C0C0C, 0xC50F1F, 0x13A10E, 0xC19C00, 0x0037DA, 0x881798, 0x3A96DD, 0xCCCCCC,
                0x767676, 0xE74856, 0x16C60C, 0xF9F1A5, 0x3B78FF, 0xB4009E, 0x61D6D6, 0xF2F2F2 };
            for (int i = 0; i < 16; i++) p[i] = campbell[i];
            int[] levels = new int[] { 0, 95, 135, 175, 215, 255 };
            for (int r = 0; r < 6; r++)
                for (int g = 0; g < 6; g++)
                    for (int b = 0; b < 6; b++)
                        p[16 + r * 36 + g * 6 + b] = (levels[r] << 16) | (levels[g] << 8) | levels[b];
            for (int i = 0; i < 24; i++)
            {
                int v = 8 + i * 10;
                p[232 + i] = (v << 16) | (v << 8) | v;
            }
            return p;
        }

        public static int ToRgb(int color)
        {
            if ((color & Emulator.TRUECOLOR) != 0) return color & 0xFFFFFF;
            if (color >= 0 && color < 256) return Rgb[color];
            return DefaultFg;
        }

        // Nearest palette index (0..255) for an RGB value.
        public static int Nearest(int rgb)
        {
            int best = 0; long bestD = long.MaxValue;
            int r = (rgb >> 16) & 0xFF, g = (rgb >> 8) & 0xFF, b = rgb & 0xFF;
            for (int i = 0; i < 256; i++)
            {
                int pr = (Rgb[i] >> 16) & 0xFF, pg = (Rgb[i] >> 8) & 0xFF, pb = Rgb[i] & 0xFF;
                long d = (long)(pr - r) * (pr - r) + (long)(pg - g) * (pg - g) + (long)(pb - b) * (pb - b);
                if (d < bestD) { bestD = d; best = i; }
            }
            return best;
        }

        // Effective colors as displayed: applies bold->bright, reverse video.
        // bgRgb = -1 means "default background" (nothing to paint).
        public static void Resolve(Cell c, out int fgRgb, out int bgRgb)
        {
            int f = c.Fg;
            bool bold = (c.Attr & Emulator.A_BOLD) != 0;
            if (bold)
            {
                if (f >= 0 && f < 8) f += 8;
                else if (f == -1) f = 15;
            }
            fgRgb = (f == -1) ? DefaultFg : ToRgb(f);
            bgRgb = (c.Bg == -1) ? -1 : ToRgb(c.Bg);
            if ((c.Attr & Emulator.A_REVERSE) != 0)
            {
                int nf = (bgRgb == -1) ? DefaultBg : bgRgb;
                int nb = fgRgb;
                fgRgb = nf; bgRgb = nb;
            }
        }

        public static string Hex(int rgb)
        {
            return "#" + (rgb & 0xFFFFFF).ToString("X6");
        }
    }

    // ------------------------------------------------------------------
    // Virtual terminal emulator
    // ------------------------------------------------------------------
    public sealed class Emulator
    {
        public const byte A_BOLD = 1, A_DIM = 2, A_ITALIC = 4, A_UNDERLINE = 8, A_BLINK = 16, A_REVERSE = 32, A_HIDDEN = 64, A_STRIKE = 128;
        public const int TRUECOLOR = 0x1000000;

        private const int S_GROUND = 0, S_ESC = 1, S_ESCINT = 2, S_CSI = 3, S_OSC = 4, S_OSCESC = 5, S_STR = 6, S_STRESC = 7;

        private int _cols, _rows;
        private Row[] _screen;
        private Row[] _mainScreen;
        private bool _inAlt;
        private int _cx, _cy;
        private bool _wrapPending;
        private int _fg = -1, _bg = -1;
        private byte _attr;
        private int _sCx, _sCy, _sFg = -1, _sBg = -1;
        private byte _sAttr;
        private bool _sOrigin;
        private int _top, _bottom;
        private bool _origin, _autoWrap = true, _insert;
        private Decoder _decoder = new UTF8Encoding(false, false).GetDecoder();
        private char[] _charBuf = new char[8192];
        private char _hiSur;
        private int _state = S_GROUND;
        private StringBuilder _params = new StringBuilder();
        private StringBuilder _inter = new StringBuilder();
        private int _lastCp = -1;
        private List<ILineSink> _sinks = new List<ILineSink>();
        private bool _joinWrapped;
        // -NoLineBreaks: also treat a row whose last column holds a character as continuing on the next
        // row. Needed because ConPTY (Windows 10) sends a soft-wrapped line as text + CR LF, so the wrap
        // flag is never set and there is nothing else to tell a wrapped line from one that just fits.
        public bool JoinFullRows;

        private bool Continues(Row r)
        {
            if (r.Wrapped) return true;
            if (!JoinFullRows) return false;
            Cell last = r.Cells[r.Cells.Length - 1];
            if (last.Text != null && last.Text != " ") return true;
            if (r.Cells.Length >= 2 && last.Wide == 2 && r.Cells[r.Cells.Length - 2].Text != null) return true; // wide char in the last two columns
            return false;
        }
        private List<Cell> _pending = new List<Cell>();
        private bool _dirty;
        private bool _liveDirty;
        private long _lineCount;

        public Emulator(int cols, int rows, bool joinWrapped)
        {
            if (cols < 2) cols = 2;
            if (rows < 1) rows = 1;
            _cols = cols; _rows = rows; _joinWrapped = joinWrapped;
            _screen = NewScreen(cols, rows);
            _top = 0; _bottom = rows - 1;
        }

        public int Cols { get { return _cols; } }
        public int Rows { get { return _rows; } }
        public int CursorX { get { return _cx; } }
        public int CursorY { get { return _cy; } }
        public long LineCount { get { return _lineCount; } }

        public void AddSink(ILineSink sink) { _sinks.Add(sink); }

        private Row[] NewScreen(int cols, int rows)
        {
            Row[] s = new Row[rows];
            for (int i = 0; i < rows; i++) s[i] = new Row(cols, -1, -1);
            return s;
        }

        // ---------------- input ----------------
        public void Feed(byte[] data, int offset, int count)
        {
            if (count <= 0) return;
            _liveDirty = true;
            int need = _decoder.GetCharCount(data, offset, count, false);
            if (need > _charBuf.Length) _charBuf = new char[need + 16];
            int n = _decoder.GetChars(data, offset, count, _charBuf, 0, false);
            for (int i = 0; i < n; i++)
            {
                char ch = _charBuf[i];
                if (_hiSur != '\0')
                {
                    char hi = _hiSur; _hiSur = '\0';
                    if (char.IsLowSurrogate(ch)) { Process(char.ConvertToUtf32(hi, ch)); continue; }
                    Process(0xFFFD);
                }
                if (char.IsHighSurrogate(ch)) { _hiSur = ch; continue; }
                if (char.IsLowSurrogate(ch)) { Process(0xFFFD); continue; }
                Process(ch);
            }
        }

        public void FeedString(string s)
        {
            byte[] b = Encoding.UTF8.GetBytes(s);
            Feed(b, 0, b.Length);
        }

        private void Process(int cp)
        {
            switch (_state)
            {
                case S_GROUND:
                    if (cp < 0x20 || cp == 0x7F) Execute(cp);
                    else Print(cp);
                    break;
                case S_ESC:
                    Escape(cp);
                    break;
                case S_ESCINT:
                    // character set designations etc.: one final byte, ignored
                    if (cp >= 0x20 && cp <= 0x2F) { /* more intermediates */ }
                    else _state = S_GROUND;
                    break;
                case S_CSI:
                    if (cp >= 0x30 && cp <= 0x3F) _params.Append((char)cp);
                    else if (cp >= 0x20 && cp <= 0x2F) _inter.Append((char)cp);
                    else if (cp >= 0x40 && cp <= 0x7E) { _state = S_GROUND; CsiDispatch((char)cp); }
                    else if (cp == 0x1B) { _state = S_ESC; }
                    else if (cp == 0x18 || cp == 0x1A) { _state = S_GROUND; }
                    else if (cp < 0x20) Execute(cp);
                    else _state = S_GROUND; // garbage
                    break;
                case S_OSC:
                case S_STR:
                    if (cp == 0x07) _state = S_GROUND;
                    else if (cp == 0x1B) _state = (_state == S_OSC) ? S_OSCESC : S_STRESC;
                    else if (cp == 0x18 || cp == 0x1A) _state = S_GROUND;
                    break;
                case S_OSCESC:
                case S_STRESC:
                    if (cp == '\\') _state = S_GROUND;
                    else { _state = S_ESC; Escape(cp); }
                    break;
            }
        }

        private void Execute(int cp)
        {
            switch (cp)
            {
                case 0x08: if (_cx > 0) _cx--; _wrapPending = false; break;
                case 0x09: Tab(1); break;
                case 0x0A:
                case 0x0B:
                case 0x0C: LineFeed(); break;
                case 0x0D: _cx = 0; _wrapPending = false; break;
                case 0x1B: _state = S_ESC; _params.Length = 0; _inter.Length = 0; break;
                default: break; // BEL, NUL, SO/SI, DEL ... ignored
            }
        }

        private void Escape(int cp)
        {
            _state = S_GROUND;
            switch (cp)
            {
                case '[': _state = S_CSI; _params.Length = 0; _inter.Length = 0; break;
                case ']': _state = S_OSC; break;
                case 'P': case '^': case '_': case 'X': _state = S_STR; break;
                case '7': SaveCursor(); break;
                case '8': RestoreCursor(); break;
                case 'D': LineFeed(); break;
                case 'E': _cx = 0; LineFeed(); break;
                case 'M': ReverseIndex(); break;
                case 'H': break; // HTS: fixed tab stops only
                case 'c': FullReset(); break;
                case '(': case ')': case '*': case '+': case '-': case '.': case '/': case '#': case '%': case ' ':
                    _state = S_ESCINT; break;
                default: break; // '=', '>', '\\', etc.
            }
        }

        // ---------------- printing ----------------
        private static bool IsWide(int cp)
        {
            if (cp < 0x1100) return false;
            return (cp >= 0x1100 && cp <= 0x115F) || (cp >= 0x2E80 && cp <= 0x303E) || (cp >= 0x3041 && cp <= 0x33FF) ||
                   (cp >= 0x3400 && cp <= 0x4DBF) || (cp >= 0x4E00 && cp <= 0x9FFF) || (cp >= 0xA000 && cp <= 0xA4CF) ||
                   (cp >= 0xAC00 && cp <= 0xD7A3) || (cp >= 0xF900 && cp <= 0xFAFF) || (cp >= 0xFE30 && cp <= 0xFE4F) ||
                   (cp >= 0xFF00 && cp <= 0xFF60) || (cp >= 0xFFE0 && cp <= 0xFFE6) || (cp >= 0x1F300 && cp <= 0x1F64F) ||
                   (cp >= 0x1F900 && cp <= 0x1F9FF) || (cp >= 0x20000 && cp <= 0x3FFFD);
        }

        private static bool IsZeroWidth(int cp)
        {
            return (cp >= 0x0300 && cp <= 0x036F) || (cp >= 0x1AB0 && cp <= 0x1AFF) || (cp >= 0x1DC0 && cp <= 0x1DFF) ||
                   (cp >= 0x20D0 && cp <= 0x20FF) || (cp >= 0xFE20 && cp <= 0xFE2F) || (cp >= 0x200B && cp <= 0x200F) ||
                   (cp >= 0xFE00 && cp <= 0xFE0F) || cp == 0xFEFF;
        }

        private void Print(int cp)
        {
            if (IsZeroWidth(cp))
            {
                int px = _wrapPending ? _cx : _cx - 1;
                if (px >= 0 && px < _cols)
                {
                    Cell[] cells = _screen[_cy].Cells;
                    if (cells[px].Wide == 2 && px > 0) px--;
                    if (cells[px].Text != null) cells[px].Text += char.ConvertFromUtf32(cp);
                }
                return;
            }
            int width = IsWide(cp) ? 2 : 1;
            if (_wrapPending)
            {
                _wrapPending = false;
                _screen[_cy].Wrapped = true;
                _cx = 0;
                LineFeed();
            }
            if (width == 2 && _cx == _cols - 1)
            {
                // wide char does not fit in the last column
                Row r = _screen[_cy];
                ClearWide(r.Cells, _cx);
                r.Fill(_cx, _cx + 1, _fg, _bg);
                if (_autoWrap) { r.Wrapped = true; _cx = 0; LineFeed(); }
                else _cx = _cols - 2;
            }
            Row row = _screen[_cy];
            Cell[] c = row.Cells;
            if (_insert) ShiftRight(c, _cx, width);
            ClearWide(c, _cx);
            if (width == 2) ClearWide(c, _cx + 1);
            c[_cx].Text = char.ConvertFromUtf32(cp);
            c[_cx].Fg = _fg; c[_cx].Bg = _bg; c[_cx].Attr = _attr; c[_cx].Wide = (byte)(width == 2 ? 1 : 0);
            if (width == 2)
            {
                c[_cx + 1].Text = null; c[_cx + 1].Fg = _fg; c[_cx + 1].Bg = _bg; c[_cx + 1].Attr = _attr; c[_cx + 1].Wide = 2;
            }
            _lastCp = cp;
            _cx += width;
            if (_cx >= _cols)
            {
                _cx = _cols - 1;
                if (_autoWrap) _wrapPending = true;
            }
        }

        // If we are about to overwrite half of a wide character, blank the other half.
        private static void ClearWide(Cell[] c, int x)
        {
            if (x < 0 || x >= c.Length) return;
            if (c[x].Wide == 2 && x > 0) { c[x - 1].Text = null; c[x - 1].Wide = 0; }
            else if (c[x].Wide == 1 && x + 1 < c.Length) { c[x + 1].Text = null; c[x + 1].Wide = 0; }
            c[x].Wide = 0;
        }

        private void ShiftRight(Cell[] c, int at, int n)
        {
            for (int i = c.Length - 1; i >= at + n; i--) c[i] = c[i - n];
            for (int i = at; i < at + n && i < c.Length; i++) { c[i].Text = null; c[i].Fg = _fg; c[i].Bg = _bg; c[i].Attr = 0; c[i].Wide = 0; }
        }

        private void Tab(int n)
        {
            _wrapPending = false;
            for (int i = 0; i < n; i++)
            {
                int nx = ((_cx / 8) + 1) * 8;
                if (nx > _cols - 1) nx = _cols - 1;
                _cx = nx;
            }
        }

        private void BackTab(int n)
        {
            _wrapPending = false;
            for (int i = 0; i < n; i++)
            {
                if (_cx == 0) break;
                _cx = ((_cx - 1) / 8) * 8;
            }
        }

        // ---------------- cursor / scrolling ----------------
        private void LineFeed()
        {
            _wrapPending = false;
            if (_cy == _bottom) ScrollUp(_top, _bottom, 1);
            else if (_cy < _rows - 1) _cy++;
        }

        private void ReverseIndex()
        {
            _wrapPending = false;
            if (_cy == _top) ScrollDown(_top, _bottom, 1);
            else if (_cy > 0) _cy--;
        }

        private void ScrollUp(int top, int bottom, int n)
        {
            if (n < 1) return;
            if (n > bottom - top + 1) n = bottom - top + 1;
            for (int k = 0; k < n; k++)
            {
                Row gone = _screen[top];
                if (top == 0 && !_inAlt) FinalizeRow(gone);
                for (int i = top; i < bottom; i++) _screen[i] = _screen[i + 1];
                _screen[bottom] = new Row(_cols, -1, _bg);
            }
        }

        private void ScrollDown(int top, int bottom, int n)
        {
            if (n < 1) return;
            if (n > bottom - top + 1) n = bottom - top + 1;
            for (int k = 0; k < n; k++)
            {
                for (int i = bottom; i > top; i--) _screen[i] = _screen[i - 1];
                _screen[top] = new Row(_cols, -1, _bg);
            }
        }

        private void SaveCursor()
        {
            _sCx = _cx; _sCy = _cy; _sFg = _fg; _sBg = _bg; _sAttr = _attr; _sOrigin = _origin;
        }

        private void RestoreCursor()
        {
            _cx = Math.Min(_sCx, _cols - 1); _cy = Math.Min(_sCy, _rows - 1);
            _fg = _sFg; _bg = _sBg; _attr = _sAttr; _origin = _sOrigin; _wrapPending = false;
        }

        private void MoveTo(int x, int y)
        {
            _wrapPending = false;
            if (x < 0) x = 0; if (x > _cols - 1) x = _cols - 1;
            if (y < 0) y = 0; if (y > _rows - 1) y = _rows - 1;
            _cx = x; _cy = y;
        }

        private void FullReset()
        {
            FinalizeVisible();
            if (_inAlt) { _screen = _mainScreen; _inAlt = false; }
            _screen = NewScreen(_cols, _rows);
            _cx = 0; _cy = 0; _wrapPending = false; _fg = -1; _bg = -1; _attr = 0;
            _top = 0; _bottom = _rows - 1; _origin = false; _autoWrap = true; _insert = false;
        }

        // ---------------- CSI ----------------
        private List<int> _pv = new List<int>();
        private List<bool> _pcolon = new List<bool>();

        private void ParseParams(string s)
        {
            _pv.Clear(); _pcolon.Clear();
            int val = -1; bool colon = false;
            for (int i = 0; i < s.Length; i++)
            {
                char ch = s[i];
                if (ch >= '0' && ch <= '9')
                {
                    if (val < 0) val = 0;
                    if (val < 100000) val = val * 10 + (ch - '0');
                }
                else if (ch == ';' || ch == ':')
                {
                    _pv.Add(val < 0 ? -1 : val); _pcolon.Add(colon);
                    val = -1; colon = (ch == ':');
                }
                // '?', '>', '=', '<' prefixes are handled by the caller
            }
            _pv.Add(val < 0 ? -1 : val); _pcolon.Add(colon);
        }

        private int P(int i, int def)
        {
            if (i >= _pv.Count || _pv[i] < 0) return def;
            return _pv[i];
        }

        private int P1(int i)
        {
            int v = P(i, 1);
            return v < 1 ? 1 : v;
        }

        private void CsiDispatch(char final)
        {
            string ps = _params.ToString();
            char prefix = '\0';
            if (ps.Length > 0 && (ps[0] == '?' || ps[0] == '>' || ps[0] == '=' || ps[0] == '<')) { prefix = ps[0]; ps = ps.Substring(1); }
            string inter = _inter.ToString();
            ParseParams(ps);

            if (prefix == '?')
            {
                if (final == 'h' || final == 'l') PrivateMode(final == 'h');
                return;
            }
            if (prefix != '\0') return; // ESC[>c, ESC[=c etc.
            if (inter.Length > 0)
            {
                if (inter == "!" && final == 'p') SoftReset();
                return; // ESC[ q (cursor shape) and friends
            }

            switch (final)
            {
                case '@': InsertChars(P1(0)); break;
                case 'A': CursorUp(P1(0)); break;
                case 'B': CursorDown(P1(0)); break;
                case 'C': MoveTo(_cx + P1(0), _cy); break;
                case 'D': MoveTo(_cx - P1(0), _cy); break;
                case 'E': _cx = 0; CursorDown(P1(0)); break;
                case 'F': _cx = 0; CursorUp(P1(0)); break;
                case 'G': case '`': MoveTo(P1(0) - 1, _cy); break;
                case 'H': case 'f':
                    {
                        int y = P1(0) - 1, x = P1(1) - 1;
                        if (_origin) { y += _top; if (y > _bottom) y = _bottom; }
                        MoveTo(x, y);
                        break;
                    }
                case 'I': Tab(P1(0)); break;
                case 'J': EraseDisplay(P(0, 0)); break;
                case 'K': EraseLine(P(0, 0)); break;
                case 'L': InsertLines(P1(0)); break;
                case 'M': DeleteLines(P1(0)); break;
                case 'P': DeleteChars(P1(0)); break;
                case 'S': ScrollUp(_top, _bottom, P1(0)); break;
                case 'T': ScrollDown(_top, _bottom, P1(0)); break;
                case 'X': EraseChars(P1(0)); break;
                case 'Z': BackTab(P1(0)); break;
                case 'a': MoveTo(_cx + P1(0), _cy); break;
                case 'b': { int n = P1(0); if (_lastCp >= 0) for (int i = 0; i < n && i < 10000; i++) Print(_lastCp); break; }
                case 'd': MoveTo(_cx, P1(0) - 1); break;
                case 'e': CursorDown(P1(0)); break;
                case 'h': if (P(0, 0) == 4) _insert = true; break;
                case 'l': if (P(0, 0) == 4) _insert = false; break;
                case 'm': Sgr(); break;
                case 'r':
                    {
                        int t = P1(0) - 1;
                        int b = P(1, _rows) - 1;
                        if (b > _rows - 1) b = _rows - 1;
                        if (t < 0) t = 0;
                        if (t < b) { _top = t; _bottom = b; MoveTo(0, _origin ? _top : 0); }
                        break;
                    }
                case 's': SaveCursor(); break;
                case 'u': RestoreCursor(); break;
                default: break; // c, g, n, t, q ... ignored
            }
        }

        private void PrivateMode(bool set)
        {
            for (int i = 0; i < _pv.Count; i++)
            {
                switch (_pv[i])
                {
                    case 6: _origin = set; MoveTo(0, set ? _top : 0); break;
                    case 7: _autoWrap = set; if (!set) _wrapPending = false; break;
                    case 47:
                    case 1047:
                        if (set) EnterAlt(false); else LeaveAlt(false);
                        break;
                    case 1048:
                        if (set) SaveCursor(); else RestoreCursor();
                        break;
                    case 1049:
                        if (set) EnterAlt(true); else LeaveAlt(true);
                        break;
                    case 9001: _win32Input = set; break; // ConPTY asks the terminal for win32-input-mode key records
                    default: break; // 25 (cursor), 1, 12, 2004, 1004 ...
                }
            }
        }

        private void SoftReset()
        {
            _fg = -1; _bg = -1; _attr = 0; _origin = false; _autoWrap = true; _insert = false;
            _top = 0; _bottom = _rows - 1; _wrapPending = false;
        }

        private void EnterAlt(bool saveCursor)
        {
            if (_inAlt) return;
            if (saveCursor) SaveCursor();
            _mainScreen = _screen;
            _screen = NewScreen(_cols, _rows);
            _inAlt = true;
            _top = 0; _bottom = _rows - 1; _wrapPending = false;
            MoveTo(0, 0);
        }

        private void LeaveAlt(bool restoreCursor)
        {
            if (!_inAlt) return;
            // What was shown on the alternate screen is logged as it looked when it was left.
            FinalizeVisible();
            _screen = _mainScreen; _mainScreen = null; _inAlt = false;
            _top = 0; _bottom = _rows - 1; _wrapPending = false;
            if (restoreCursor) RestoreCursor();
        }

        private void CursorUp(int n)
        {
            int limit = (_cy >= _top) ? _top : 0;
            int y = _cy - n; if (y < limit) y = limit;
            MoveTo(_cx, y);
        }

        private void CursorDown(int n)
        {
            int limit = (_cy <= _bottom) ? _bottom : _rows - 1;
            int y = _cy + n; if (y > limit) y = limit;
            MoveTo(_cx, y);
        }

        private void EraseDisplay(int mode)
        {
            _wrapPending = false;
            switch (mode)
            {
                case 0:
                    _screen[_cy].Fill(_cx, _cols, _fg, _bg);
                    if (_cx == 0) _screen[_cy].Wrapped = false;
                    for (int y = _cy + 1; y < _rows; y++) { _screen[y].Fill(0, _cols, _fg, _bg); _screen[y].Wrapped = false; }
                    break;
                case 1:
                    for (int y = 0; y < _cy; y++) { _screen[y].Fill(0, _cols, _fg, _bg); _screen[y].Wrapped = false; }
                    _screen[_cy].Fill(0, Math.Min(_cx + 1, _cols), _fg, _bg);
                    break;
                case 2:
                case 3:
                    // The visible text disappears from the terminal: log it first so nothing displayed is lost.
                    FinalizeVisible();
                    for (int y = 0; y < _rows; y++) { _screen[y].Fill(0, _cols, _fg, _bg); _screen[y].Wrapped = false; }
                    break;
            }
        }

        private void EraseLine(int mode)
        {
            _wrapPending = false;
            Row r = _screen[_cy];
            switch (mode)
            {
                case 0: ClearWide(r.Cells, _cx); r.Fill(_cx, _cols, _fg, _bg); if (_cx == 0) r.Wrapped = false; break;
                case 1: ClearWide(r.Cells, _cx); r.Fill(0, Math.Min(_cx + 1, _cols), _fg, _bg); break;
                case 2: r.Fill(0, _cols, _fg, _bg); r.Wrapped = false; break;
            }
        }

        private void EraseChars(int n)
        {
            _wrapPending = false;
            Row r = _screen[_cy];
            int end = Math.Min(_cx + n, _cols);
            ClearWide(r.Cells, _cx); ClearWide(r.Cells, end - 1);
            r.Fill(_cx, end, _fg, _bg);
        }

        private void InsertChars(int n)
        {
            _wrapPending = false;
            if (n > _cols - _cx) n = _cols - _cx;
            ShiftRight(_screen[_cy].Cells, _cx, n);
        }

        private void DeleteChars(int n)
        {
            _wrapPending = false;
            Cell[] c = _screen[_cy].Cells;
            if (n > _cols - _cx) n = _cols - _cx;
            ClearWide(c, _cx);
            for (int i = _cx; i < _cols - n; i++) c[i] = c[i + n];
            _screen[_cy].Fill(_cols - n, _cols, _fg, _bg);
        }

        private void InsertLines(int n)
        {
            _wrapPending = false;
            if (_cy < _top || _cy > _bottom) return;
            ScrollDown(_cy, _bottom, n);
            _cx = 0;
        }

        private void DeleteLines(int n)
        {
            _wrapPending = false;
            if (_cy < _top || _cy > _bottom) return;
            if (n > _bottom - _cy + 1) n = _bottom - _cy + 1;
            for (int k = 0; k < n; k++)
            {
                for (int i = _cy; i < _bottom; i++) _screen[i] = _screen[i + 1];
                _screen[_bottom] = new Row(_cols, -1, _bg);
            }
            _cx = 0;
        }

        // ---------------- SGR ----------------
        private void Sgr()
        {
            if (_pv.Count == 1 && _pv[0] < 0) { _fg = -1; _bg = -1; _attr = 0; return; }
            int i = 0;
            while (i < _pv.Count)
            {
                int v = _pv[i] < 0 ? 0 : _pv[i];
                if (v == 38 || v == 48 || v == 58)
                {
                    int color = -1; int consumed = 1;
                    // colon form: 38:2:r:g:b / 38:2::r:g:b / 38:5:n
                    if (i + 1 < _pv.Count && _pcolon[i + 1])
                    {
                        List<int> sub = new List<int>();
                        int j = i + 1;
                        while (j < _pv.Count && _pcolon[j]) { sub.Add(_pv[j]); j++; }
                        consumed = j - i;
                        if (sub.Count >= 1 && sub[0] == 5 && sub.Count >= 2) color = Clamp255(sub[1]);
                        else if (sub.Count >= 1 && sub[0] == 2)
                        {
                            if (sub.Count >= 5) color = TRUECOLOR | (Clamp255(sub[2]) << 16) | (Clamp255(sub[3]) << 8) | Clamp255(sub[4]);
                            else if (sub.Count >= 4) color = TRUECOLOR | (Clamp255(sub[1]) << 16) | (Clamp255(sub[2]) << 8) | Clamp255(sub[3]);
                        }
                    }
                    else if (i + 1 < _pv.Count)
                    {
                        int kind = _pv[i + 1];
                        if (kind == 5 && i + 2 < _pv.Count) { color = Clamp255(_pv[i + 2]); consumed = 3; }
                        else if (kind == 2 && i + 4 < _pv.Count)
                        {
                            color = TRUECOLOR | (Clamp255(_pv[i + 2]) << 16) | (Clamp255(_pv[i + 3]) << 8) | Clamp255(_pv[i + 4]);
                            consumed = 5;
                        }
                        else consumed = 2;
                    }
                    if (v == 38) { if (color != -1) _fg = color; }
                    else if (v == 48) { if (color != -1) _bg = color; }
                    i += consumed;
                    continue;
                }
                // skip colon sub-parameters of attributes we do not model (e.g. 4:3)
                int next = i + 1;
                while (next < _pv.Count && _pcolon[next]) next++;
                if (v == 0) { _fg = -1; _bg = -1; _attr = 0; }
                else if (v == 1) _attr |= A_BOLD;
                else if (v == 2) _attr |= A_DIM;
                else if (v == 3) _attr |= A_ITALIC;
                else if (v == 4) { if (next == i + 1 || _pv[i + 1] != 0) _attr |= A_UNDERLINE; else _attr &= unchecked((byte)~A_UNDERLINE); }
                else if (v == 5 || v == 6) _attr |= A_BLINK;
                else if (v == 7) _attr |= A_REVERSE;
                else if (v == 8) _attr |= A_HIDDEN;
                else if (v == 9) _attr |= A_STRIKE;
                else if (v == 21) _attr |= A_UNDERLINE;
                else if (v == 22) _attr &= unchecked((byte)~(A_BOLD | A_DIM));
                else if (v == 23) _attr &= unchecked((byte)~A_ITALIC);
                else if (v == 24) _attr &= unchecked((byte)~A_UNDERLINE);
                else if (v == 25) _attr &= unchecked((byte)~A_BLINK);
                else if (v == 27) _attr &= unchecked((byte)~A_REVERSE);
                else if (v == 28) _attr &= unchecked((byte)~A_HIDDEN);
                else if (v == 29) _attr &= unchecked((byte)~A_STRIKE);
                else if (v >= 30 && v <= 37) _fg = v - 30;
                else if (v == 39) _fg = -1;
                else if (v >= 40 && v <= 47) _bg = v - 40;
                else if (v == 49) _bg = -1;
                else if (v >= 90 && v <= 97) _fg = v - 90 + 8;
                else if (v >= 100 && v <= 107) _bg = v - 100 + 8;
                i = next;
            }
        }

        private static int Clamp255(int v) { return v < 0 ? 0 : (v > 255 ? 255 : v); }

        // ---------------- resize ----------------
        public void Resize(int cols, int rows)
        {
            if (cols < 2) cols = 2;
            if (rows < 1) rows = 1;
            if (cols == _cols && rows == _rows) return;
            _wrapPending = false;
            _liveDirty = true;
            if (_inAlt) { ResizeScreen(ref _mainScreen, cols, rows, false); ResizeScreen(ref _screen, cols, rows, false); }
            else ResizeScreen(ref _screen, cols, rows, true);
            _cols = cols; _rows = rows;
            if (_cx > cols - 1) _cx = cols - 1;
            if (_cy > rows - 1) _cy = rows - 1;
            _top = 0; _bottom = rows - 1; _origin = false;
        }

        private void ResizeScreen(ref Row[] scr, int cols, int rows, bool trackCursor)
        {
            int oldRows = scr.Length;
            int oldCols = (oldRows > 0) ? scr[0].Cells.Length : 0;
            // width
            if (cols != oldCols)
            {
                for (int y = 0; y < oldRows; y++)
                {
                    Cell[] nc = new Cell[cols];
                    Array.Copy(scr[y].Cells, nc, Math.Min(cols, oldCols));
                    for (int x = oldCols; x < cols; x++) { nc[x].Fg = -1; nc[x].Bg = -1; }
                    if (cols < oldCols) ClearWide(nc, cols - 1);
                    scr[y].Cells = nc;
                }
            }
            if (rows == oldRows) return;
            Row[] ns = new Row[rows];
            if (rows > oldRows)
            {
                for (int y = 0; y < oldRows; y++) ns[y] = scr[y];
                for (int y = oldRows; y < rows; y++) ns[y] = new Row(cols, -1, -1);
            }
            else
            {
                int remove = oldRows - rows;
                // prefer dropping blank rows below the cursor; otherwise rows scroll off the top
                int blankBelow = 0;
                for (int y = oldRows - 1; y > (trackCursor ? _cy : -1) && blankBelow < remove; y--)
                {
                    if (scr[y].IsBlank()) blankBelow++; else break;
                }
                int dropTop = remove - blankBelow;
                for (int y = 0; y < dropTop; y++) { if (trackCursor && !_inAlt) FinalizeRow(scr[y]); }
                for (int y = 0; y < rows; y++) ns[y] = scr[y + dropTop];
                if (trackCursor) { _cy -= dropTop; if (_cy < 0) _cy = 0; }
            }
            scr = ns;
        }

        // ---------------- output to sinks ----------------
        private void FinalizeRow(Row r)
        {
            if (_joinWrapped)
            {
                _pending.AddRange(r.Cells);
                if (Continues(r)) return;
                Cell[] line = _pending.ToArray();
                _pending.Clear();
                Emit(line);
            }
            else Emit(r.Cells);
        }

        private void Emit(Cell[] cells)
        {
            _lineCount++;
            _dirty = true;
            for (int i = 0; i < _sinks.Count; i++) _sinks[i].OnLine(cells, cells.Length);
        }

        // Logs rows 0..last non-blank row of the current screen (used for cls, alt-screen exit, end of run).
        private void FinalizeVisible()
        {
            int last = -1;
            for (int y = _rows - 1; y >= 0; y--) { if (!_screen[y].IsBlank()) { last = y; break; } }
            for (int y = 0; y <= last; y++) FinalizeRow(_screen[y]);
            if (_pending.Count > 0) { Cell[] line = _pending.ToArray(); _pending.Clear(); Emit(line); }
            for (int y = 0; y <= last; y++) _screen[y].Wrapped = false;
        }

        // Called once at the end of the session: writes what is still on screen.
        public void Finish()
        {
            _liveDirty = true;
            if (_inAlt) LeaveAlt(false);
            FinalizeVisible();
            for (int y = 0; y < _rows; y++) _screen[y].Fill(0, _cols, -1, -1);
            _cx = 0; _cy = 0;
        }

        // Flush sinks if lines were emitted since the last flush. Returns true if a flush happened.
        public bool FlushIfDirty()
        {
            if (!_dirty) return false;
            _dirty = false;
            for (int i = 0; i < _sinks.Count; i++) _sinks[i].Flush();
            return true;
        }

        // Writes the current screen (rows that have not scrolled out yet) to the sinks as a provisional
        // tail and flushes everything to disk, so the files always hold the whole session so far.
        // Called periodically while the child runs. Returns true if anything was written.
        public bool FlushLive()
        {
            if (!_liveDirty && !_dirty) return false;
            if (_liveDirty)
            {
                List<Cell[]> lines = SnapshotLive();
                for (int i = 0; i < _sinks.Count; i++) _sinks[i].WriteProvisional(lines);
                _liveDirty = false;
            }
            _dirty = false;
            for (int i = 0; i < _sinks.Count; i++) _sinks[i].Flush();
            return true;
        }

        // The lines Finish() would write right now, without changing any state.
        public List<Cell[]> SnapshotLive()
        {
            List<Cell[]> res = new List<Cell[]>();
            List<Cell> pend = new List<Cell>(_pending);
            if (_inAlt) SnapshotScreen(_screen, pend, res);
            SnapshotScreen(_inAlt ? _mainScreen : _screen, pend, res);
            return res;
        }

        private void SnapshotScreen(Row[] scr, List<Cell> pend, List<Cell[]> res)
        {
            int last = -1;
            if (scr != null)
            {
                for (int y = scr.Length - 1; y >= 0; y--) { if (!scr[y].IsBlank()) { last = y; break; } }
            }
            for (int y = 0; y <= last; y++)
            {
                if (_joinWrapped)
                {
                    pend.AddRange(scr[y].Cells);
                    if (Continues(scr[y])) continue;
                    res.Add(pend.ToArray());
                    pend.Clear();
                }
                else res.Add((Cell[])scr[y].Cells.Clone());
            }
            if (pend.Count > 0) { res.Add(pend.ToArray()); pend.Clear(); }
        }

        // Writes a plain text line (default colours) to the sinks, e.g. the command header.
        // Not counted in LineCount.
        public void WriteText(string text)
        {
            string[] parts = (text ?? "").Replace("\r\n", "\n").Split('\n');
            for (int p = 0; p < parts.Length; p++)
            {
                Cell[] cells = TextCells(parts[p]);
                for (int i = 0; i < _sinks.Count; i++) _sinks[i].OnLine(cells, cells.Length);
            }
            _dirty = true;
            _liveDirty = true;
        }

        public static Cell[] TextCells(string text)
        {
            List<Cell> list = new List<Cell>(text.Length);
            for (int i = 0; i < text.Length; i++)
            {
                Cell c = new Cell(); c.Fg = -1; c.Bg = -1;
                char ch = text[i];
                if (ch < 0x20) ch = ' ';
                if (char.IsHighSurrogate(ch) && i + 1 < text.Length && char.IsLowSurrogate(text[i + 1]))
                {
                    c.Text = text.Substring(i, 2); i++;
                }
                else c.Text = (ch == ' ') ? null : ch.ToString();
                list.Add(c);
            }
            return list.ToArray();
        }

        public void CloseSinks()
        {
            for (int i = 0; i < _sinks.Count; i++)
            {
                try { _sinks[i].Close(); } catch (Exception) { }
            }
            _sinks.Clear();
        }

        private bool _win32Input;
        // True after the pseudo console sent ESC[?9001h (win32-input-mode): keys must then be sent as
        // ESC[Vk;Sc;Uc;Kd;Cs;Rc_ records rather than plain characters. Newer conhost versions
        // (Windows 11 / Server 2022+) request this; plain characters would be re-synthesised into
        // key events by VkKeyScan, including a separate Shift press that makes choice.exe discard
        // the key (microsoft/terminal#3608).
        public bool Win32InputMode { get { return _win32Input; } }

        // Current screen as plain text (for tests / diagnostics).
        public string ScreenText()
        {
            StringBuilder sb = new StringBuilder();
            for (int y = 0; y < _rows; y++)
            {
                sb.Append(TextSink.LineText(_screen[y].Cells, _cols));
                sb.Append('\n');
            }
            return sb.ToString();
        }
    }

    // ------------------------------------------------------------------
    // Output sinks
    // ------------------------------------------------------------------
    internal static class FileUtil
    {
        public static FileStream Open(string path, bool append)
        {
            string dir = Path.GetDirectoryName(Path.GetFullPath(path));
            if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir)) Directory.CreateDirectory(dir);
            FileStream fs = new FileStream(path, append ? FileMode.OpenOrCreate : FileMode.Create,
                                           FileAccess.ReadWrite, FileShare.ReadWrite | FileShare.Delete, 4096);
            if (append) fs.Seek(0, SeekOrigin.End);
            return fs;
        }

        // If the file ends with 'footer' (ignoring trailing whitespace), cut it off so we can append more content.
        public static bool TruncateFooter(FileStream fs, string footer)
        {
            if (fs.Length == 0) return false;
            int tail = (int)Math.Min(fs.Length, 4096);
            byte[] buf = new byte[tail];
            fs.Seek(-tail, SeekOrigin.End);
            int n = 0;
            while (n < tail) { int r = fs.Read(buf, n, tail - n); if (r <= 0) break; n += r; }
            string s = Encoding.UTF8.GetString(buf, 0, n);
            string trimmed = s.TrimEnd(' ', '\r', '\n', '\t');
            int idx = trimmed.LastIndexOf(footer, StringComparison.Ordinal);
            if (idx >= 0 && idx + footer.Length == trimmed.Length)
            {
                int cutBytes = Encoding.UTF8.GetByteCount(s.Substring(idx));
                fs.SetLength(fs.Length - cutBytes);
                fs.Seek(0, SeekOrigin.End);
                return true;
            }
            fs.Seek(0, SeekOrigin.End);
            return false;
        }
    }

    // Base of the file sinks. Lines that have left the screen are committed: they are only ever appended.
    // Rows still on screen can still change, so they are written as a provisional tail, followed by the
    // file's footer; the tail is cut off and rewritten on the next update. Every flush therefore leaves a
    // complete, valid file on disk that is at most one flush interval behind the terminal.
    public abstract class FileSink : ILineSink
    {
        protected FileStream _fs;
        protected StreamWriter _w;
        private long _committedLength = -1; // file length without the provisional tail; -1 = no tail written

        protected abstract string FormatLine(Cell[] cells, int count); // including the line break
        protected virtual string FooterText { get { return null; } }     // closing markup, including the line break

        private void DropProvisional()
        {
            if (_committedLength < 0) return;
            _w.Flush();
            _fs.SetLength(_committedLength);
            _fs.Seek(0, SeekOrigin.End);
            _committedLength = -1;
        }

        public void OnLine(Cell[] cells, int count) { DropProvisional(); _w.Write(FormatLine(cells, count)); }

        public void WriteProvisional(List<Cell[]> lines)
        {
            DropProvisional();
            _w.Flush();
            long committed = _fs.Position;
            for (int i = 0; i < lines.Count; i++) _w.Write(FormatLine(lines[i], lines[i].Length));
            string footer = FooterText;
            if (footer != null) _w.Write(footer);
            _committedLength = committed;
        }

        public void Flush() { _w.Flush(); _fs.Flush(true); }

        public void Close()
        {
            try
            {
                DropProvisional();
                string footer = FooterText;
                if (footer != null) _w.Write(footer);
                _w.Flush();
            }
            finally { _w.Close(); }
        }
    }

    public sealed class TextSink : FileSink
    {
        public TextSink(string path, bool append)
        {
            _fs = FileUtil.Open(path, append);
            _w = new StreamWriter(_fs, new UTF8Encoding(false));
            _w.NewLine = "\r\n";
        }

        public static string LineText(Cell[] cells, int count)
        {
            StringBuilder sb = new StringBuilder(count);
            for (int i = 0; i < count; i++)
            {
                if (cells[i].Wide == 2) continue;
                if (cells[i].Text == null || (cells[i].Attr & Emulator.A_HIDDEN) != 0) sb.Append(' ');
                else sb.Append(cells[i].Text);
            }
            int end = sb.Length;
            while (end > 0 && sb[end - 1] == ' ') end--;
            sb.Length = end;
            return sb.ToString();
        }

        protected override string FormatLine(Cell[] cells, int count) { return LineText(cells, count) + "\r\n"; }
    }

    public sealed class HtmlSink : FileSink
    {
        private const string Footer = "</pre></body></html>";
        protected override string FooterText { get { return Footer + "\n"; } }

        public HtmlSink(string path, bool append, string title)
        {
            _fs = FileUtil.Open(path, append);
            bool continuing = append && _fs.Length > 0 && FileUtil.TruncateFooter(_fs, Footer);
            _w = new StreamWriter(_fs, new UTF8Encoding(false));
            _w.NewLine = "\n";
            if (!continuing)
            {
                _w.Write("<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><title>");
                _w.Write(Escape(title));
                _w.Write("</title>\n<style>\nbody{background:" + Palette.Hex(Palette.DefaultBg) + ";color:" + Palette.Hex(Palette.DefaultFg) + ";margin:0;padding:8px}\n");
                _w.Write("pre{font-family:Consolas,\"Cascadia Mono\",\"Courier New\",monospace;font-size:13px;line-height:1.25;white-space:pre;margin:0}\n");
                _w.Write(".u{text-decoration:underline}.i{font-style:italic}.s{text-decoration:line-through}.us{text-decoration:underline line-through}\n");
                _w.Write("</style></head><body><pre>");
                _w.Write("\n");
            }
        }

        private static string Escape(string s)
        {
            StringBuilder sb = new StringBuilder(s.Length + 8);
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                if (c == '&') sb.Append("&amp;");
                else if (c == '<') sb.Append("&lt;");
                else if (c == '>') sb.Append("&gt;");
                else if (c == '"') sb.Append("&quot;");
                else sb.Append(c);
            }
            return sb.ToString();
        }

        protected override string FormatLine(Cell[] cells, int count)
        {
            // trim trailing cells that show nothing (blank, no background)
            int end = count;
            while (end > 0)
            {
                Cell c = cells[end - 1];
                int f, b; Palette.Resolve(c, out f, out b);
                if (c.Text == null && b == -1) end--; else break;
            }
            StringBuilder sb = new StringBuilder();
            StringBuilder run = new StringBuilder();
            string curStyle = null; string curCls = null;
            for (int i = 0; i < end; i++)
            {
                Cell c = cells[i];
                if (c.Wide == 2) continue;
                int f, b; Palette.Resolve(c, out f, out b);
                string style = "";
                if (f != Palette.DefaultFg) style += "color:" + Palette.Hex(f) + ";";
                if (b != -1) style += "background:" + Palette.Hex(b) + ";";
                string cls = "";
                bool ul = (c.Attr & Emulator.A_UNDERLINE) != 0, st = (c.Attr & Emulator.A_STRIKE) != 0;
                if (ul && st) cls = "us"; else if (ul) cls = "u"; else if (st) cls = "s";
                if ((c.Attr & Emulator.A_ITALIC) != 0) cls = (cls.Length > 0 ? cls + " i" : "i");
                if (style != curStyle || cls != curCls)
                {
                    FlushRun(sb, run, curStyle, curCls);
                    curStyle = style; curCls = cls;
                }
                if (c.Text == null || (c.Attr & Emulator.A_HIDDEN) != 0) run.Append(' ');
                else run.Append(Escape(c.Text));
            }
            FlushRun(sb, run, curStyle, curCls);
            sb.Append('\n');
            return sb.ToString();
        }

        private static void FlushRun(StringBuilder sb, StringBuilder run, string style, string cls)
        {
            if (run.Length == 0) return;
            bool span = (style != null && style.Length > 0) || (cls != null && cls.Length > 0);
            if (span)
            {
                sb.Append("<span");
                if (cls != null && cls.Length > 0) sb.Append(" class=\"").Append(cls).Append("\"");
                if (style != null && style.Length > 0) sb.Append(" style=\"").Append(style).Append("\"");
                sb.Append(">").Append(run.ToString()).Append("</span>");
            }
            else sb.Append(run.ToString());
            run.Length = 0;
        }

    }

    public sealed class RtfSink : FileSink
    {
        private int _padCols;
        protected override string FooterText { get { return "}\r\n"; } }

        public RtfSink(string path, bool append, int padCols)
        {
            _padCols = padCols;
            _fs = FileUtil.Open(path, append);
            bool continuing = append && _fs.Length > 0 && FileUtil.TruncateFooter(_fs, "}");
            _w = new StreamWriter(_fs, new UTF8Encoding(false)); // non-ASCII is escaped, so the file stays 7-bit
            _w.NewLine = "\r\n";
            if (!continuing)
            {
                StringBuilder h = new StringBuilder();
                h.Append("{\\rtf1\\ansi\\ansicpg1252\\deff0\\deflang1033\\viewbksp1");
                h.Append("{\\fonttbl{\\f0\\fmodern\\fcharset0 Consolas;}{\\f1\\fmodern\\fcharset0 Cascadia Mono;}}\r\n");
                h.Append("{\\colortbl;");
                for (int i = 0; i < 256; i++)
                {
                    int rgb = Palette.Rgb[i];
                    h.Append("\\red").Append((rgb >> 16) & 0xFF).Append("\\green").Append((rgb >> 8) & 0xFF).Append("\\blue").Append(rgb & 0xFF).Append(';');
                    if (i % 8 == 7) h.Append("\r\n");
                }
                h.Append("}\r\n");
                // dark page background (honoured by Word; other readers just show the highlighted text)
                h.Append("{\\*\\background{\\shp{\\*\\shpinst{\\sp{\\sn fillColor}{\\sv ").Append(BgrInt(Palette.DefaultBg)).Append("}}{\\sp{\\sn fillBackColor}{\\sv ").Append(BgrInt(Palette.DefaultBg)).Append("}}}}}\r\n");
                h.Append("\\paperw15840\\paperh12240\\landscape\\margl720\\margr720\\margt720\\margb720\r\n");
                h.Append("\\pard\\plain\\f0\\fs18\\cf8\\highlight1 ");
                _w.Write(h.ToString());
            }
        }

        private static int BgrInt(int rgb)
        {
            return ((rgb & 0xFF) << 16) | (rgb & 0xFF00) | ((rgb >> 16) & 0xFF);
        }

        private static int ColorIndex(int rgb)
        {
            // 1-based index into the color table
            return Palette.Nearest(rgb) + 1;
        }

        private static void AppendEscaped(StringBuilder sb, string s)
        {
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                if (c == '\\' || c == '{' || c == '}') { sb.Append('\\').Append(c); }
                else if (c < 0x20) { sb.Append(' '); }
                else if (c < 0x80) sb.Append(c);
                else { sb.Append("\\u").Append((int)(short)c).Append('?'); }
            }
        }

        protected override string FormatLine(Cell[] cells, int count)
        {
            StringBuilder sb = new StringBuilder();
            int end = count;
            while (end > 0)
            {
                Cell c = cells[end - 1];
                int f, b; Palette.Resolve(c, out f, out b);
                if (c.Text == null && b == -1) end--; else break;
            }
            int curCf = -1, curCb = -1; bool curUl = false, curSt = false, curIt = false, curBold = false;
            int visible = 0;
            for (int i = 0; i < end; i++)
            {
                Cell c = cells[i];
                if (c.Wide == 2) continue;
                int f, b; Palette.Resolve(c, out f, out b);
                int cf = ColorIndex(f);
                int cb = (b == -1) ? ColorIndex(Palette.DefaultBg) : ColorIndex(b);
                bool ul = (c.Attr & Emulator.A_UNDERLINE) != 0, st = (c.Attr & Emulator.A_STRIKE) != 0, it = (c.Attr & Emulator.A_ITALIC) != 0;
                bool bold = (c.Attr & Emulator.A_BOLD) != 0;
                if (cf != curCf || cb != curCb || ul != curUl || st != curSt || it != curIt || bold != curBold)
                {
                    sb.Append("\\cf").Append(cf).Append("\\highlight").Append(cb);
                    if (ul != curUl) sb.Append(ul ? "\\ul" : "\\ulnone");
                    if (st != curSt) sb.Append(st ? "\\strike" : "\\strike0");
                    if (it != curIt) sb.Append(it ? "\\i" : "\\i0");
                    if (bold != curBold) sb.Append(bold ? "\\b" : "\\b0");
                    sb.Append(' ');
                    curCf = cf; curCb = cb; curUl = ul; curSt = st; curIt = it; curBold = bold;
                }
                if (c.Text == null || (c.Attr & Emulator.A_HIDDEN) != 0) sb.Append(' ');
                else AppendEscaped(sb, c.Text);
                visible += (c.Wide == 1) ? 2 : 1;
            }
            // pad to the terminal width so the dark background forms a solid block
            if (visible < _padCols)
            {
                sb.Append("\\cf8\\highlight1");
                if (curUl) sb.Append("\\ulnone"); if (curSt) sb.Append("\\strike0"); if (curIt) sb.Append("\\i0"); if (curBold) sb.Append("\\b0");
                sb.Append(' ');
                sb.Append(' ', _padCols - visible);
            }
            else if (curUl || curSt || curIt || curBold)
            {
                sb.Append("\\plain\\f0\\fs18\\cf8\\highlight1 ");
            }
            sb.Append("\\par\r\n");
            return sb.ToString();
        }
    }

    // ------------------------------------------------------------------
    // Win32 / ConPTY
    // ------------------------------------------------------------------
    internal static class Native
    {
        public const int STD_INPUT_HANDLE = -10, STD_OUTPUT_HANDLE = -11;
        public const uint ENABLE_PROCESSED_INPUT = 0x0001, ENABLE_LINE_INPUT = 0x0002, ENABLE_ECHO_INPUT = 0x0004,
                          ENABLE_WINDOW_INPUT = 0x0008, ENABLE_MOUSE_INPUT = 0x0010, ENABLE_VIRTUAL_TERMINAL_INPUT = 0x0200;
        public const uint ENABLE_VIRTUAL_TERMINAL_PROCESSING = 0x0004, DISABLE_NEWLINE_AUTO_RETURN = 0x0008;
        public const uint EXTENDED_STARTUPINFO_PRESENT = 0x00080000;
        public const uint WAIT_OBJECT_0 = 0, WAIT_TIMEOUT = 0x102;
        public const ushort KEY_EVENT = 0x0001, WINDOW_BUFFER_SIZE_EVENT = 0x0004;
        public static readonly IntPtr PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE = (IntPtr)0x00020016;

        [StructLayout(LayoutKind.Sequential)]
        public struct COORD { public short X; public short Y; }

        [StructLayout(LayoutKind.Sequential)]
        public struct SMALL_RECT { public short Left; public short Top; public short Right; public short Bottom; }

        [StructLayout(LayoutKind.Sequential)]
        public struct CONSOLE_SCREEN_BUFFER_INFO
        {
            public COORD dwSize; public COORD dwCursorPosition; public ushort wAttributes; public SMALL_RECT srWindow; public COORD dwMaximumWindowSize;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct SECURITY_ATTRIBUTES { public int nLength; public IntPtr lpSecurityDescriptor; public int bInheritHandle; }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct STARTUPINFO
        {
            public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
            public int dwX; public int dwY; public int dwXSize; public int dwYSize; public int dwXCountChars; public int dwYCountChars;
            public int dwFillAttribute; public int dwFlags; public short wShowWindow; public short cbReserved2; public IntPtr lpReserved2;
            public IntPtr hStdInput; public IntPtr hStdOutput; public IntPtr hStdError;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct STARTUPINFOEX { public STARTUPINFO StartupInfo; public IntPtr lpAttributeList; }
        public const int STARTF_USESTDHANDLES = 0x00000100;

        [StructLayout(LayoutKind.Sequential)]
        public struct PROCESS_INFORMATION { public IntPtr hProcess; public IntPtr hThread; public int dwProcessId; public int dwThreadId; }

        [StructLayout(LayoutKind.Explicit, Size = 20, CharSet = CharSet.Unicode)]
        public struct INPUT_RECORD
        {
            [FieldOffset(0)] public ushort EventType;
            [FieldOffset(4)] public int bKeyDown;
            [FieldOffset(8)] public ushort wRepeatCount;
            [FieldOffset(10)] public ushort wVirtualKeyCode;
            [FieldOffset(12)] public ushort wVirtualScanCode;
            [FieldOffset(14)] public char UnicodeChar;
            [FieldOffset(16)] public uint dwControlKeyState;
            [FieldOffset(4)] public short SizeX;
            [FieldOffset(6)] public short SizeY;
        }

        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern short VkKeyScanW(char ch);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern uint MapVirtualKeyW(uint uCode, uint uMapType);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern IntPtr GetStdHandle(int nStdHandle);
        public delegate bool ConsoleCtrlDelegate(uint ctrlType);
        public const uint CTRL_C_EVENT = 0, CTRL_BREAK_EVENT = 1, CTRL_CLOSE_EVENT = 2, CTRL_LOGOFF_EVENT = 5, CTRL_SHUTDOWN_EVENT = 6;
        [DllImport("kernel32.dll", SetLastError = true)] public static extern bool SetConsoleCtrlHandler(ConsoleCtrlDelegate handler, bool add);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern bool GetConsoleMode(IntPtr h, out uint mode);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern bool SetConsoleMode(IntPtr h, uint mode);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern bool GetConsoleScreenBufferInfo(IntPtr h, out CONSOLE_SCREEN_BUFFER_INFO info);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] public static extern bool WriteConsoleW(IntPtr h, char[] buffer, int count, out int written, IntPtr reserved);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] public static extern bool ReadConsoleInputW(IntPtr h, [Out] INPUT_RECORD[] buffer, int length, out int read);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern bool CreatePipe(out IntPtr hRead, out IntPtr hWrite, IntPtr sa, int size);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern bool ReadFile(IntPtr h, byte[] buffer, int count, out int read, IntPtr overlapped);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern bool WriteFile(IntPtr h, byte[] buffer, int count, out int written, IntPtr overlapped);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern int CreatePseudoConsole(COORD size, IntPtr hInput, IntPtr hOutput, uint flags, out IntPtr hPC);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern int ResizePseudoConsole(IntPtr hPC, COORD size);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern void ClosePseudoConsole(IntPtr hPC);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref IntPtr size);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern bool UpdateProcThreadAttribute(IntPtr list, uint flags, IntPtr attribute, IntPtr value, IntPtr size, IntPtr prev, IntPtr ret);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern void DeleteProcThreadAttributeList(IntPtr list);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern bool CreateProcessW(string app, string cmdLine, IntPtr pa, IntPtr ta, bool inherit, uint flags, IntPtr env, string cwd, ref STARTUPINFOEX si, out PROCESS_INFORMATION pi);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern uint WaitForSingleObject(IntPtr h, uint ms);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern bool GetExitCodeProcess(IntPtr h, out uint code);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern bool TerminateProcess(IntPtr h, uint code);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Ansi)] public static extern IntPtr GetProcAddress(IntPtr module, string name);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] public static extern IntPtr GetModuleHandleW(string name);
    }

    // Host console: VT mode, size, raw pass-through writes.
    public sealed class HostConsole
    {
        private IntPtr _hIn, _hOut;
        private bool _inIsConsole, _outIsConsole;
        private uint _inMode, _outMode;
        private bool _modesChanged;
        private Decoder _outDecoder = new UTF8Encoding(false, false).GetDecoder();
        private char[] _outChars = new char[16384];
        private object _writeLock = new object();

        public bool InputIsConsole { get { return _inIsConsole; } }
        public bool OutputIsConsole { get { return _outIsConsole; } }
        public IntPtr InputHandle { get { return _hIn; } }
        public bool VtEnabled { get { return _modesChanged; } }

        public HostConsole()
        {
            _hIn = Native.GetStdHandle(Native.STD_INPUT_HANDLE);
            _hOut = Native.GetStdHandle(Native.STD_OUTPUT_HANDLE);
            _inIsConsole = Native.GetConsoleMode(_hIn, out _inMode);
            _outIsConsole = Native.GetConsoleMode(_hOut, out _outMode);
        }

        public static bool IsConPtyAvailable()
        {
            try
            {
                IntPtr k32 = Native.GetModuleHandleW("kernel32.dll");
                if (k32 == IntPtr.Zero) return false;
                return Native.GetProcAddress(k32, "CreatePseudoConsole") != IntPtr.Zero;
            }
            catch (Exception) { return false; }
        }

        public void EnableVtModes()
        {
            if (_outIsConsole)
                Native.SetConsoleMode(_hOut, _outMode | Native.ENABLE_VIRTUAL_TERMINAL_PROCESSING | Native.DISABLE_NEWLINE_AUTO_RETURN);
            if (_inIsConsole)
            {
                uint m = _inMode;
                m &= ~(Native.ENABLE_PROCESSED_INPUT | Native.ENABLE_LINE_INPUT | Native.ENABLE_ECHO_INPUT | Native.ENABLE_MOUSE_INPUT);
                m |= Native.ENABLE_VIRTUAL_TERMINAL_INPUT | Native.ENABLE_WINDOW_INPUT;
                Native.SetConsoleMode(_hIn, m);
            }
            _modesChanged = true;
        }

        public void RestoreModes()
        {
            if (!_modesChanged) return;
            _modesChanged = false;
            if (_outIsConsole) Native.SetConsoleMode(_hOut, _outMode);
            if (_inIsConsole) Native.SetConsoleMode(_hIn, _inMode);
        }

        // Window size of the host console (columns, rows) and cursor row relative to the window top.
        public bool GetWindow(out int cols, out int rows, out int cursorRow)
        {
            cols = 120; rows = 30; cursorRow = 0;
            Native.CONSOLE_SCREEN_BUFFER_INFO info;
            if (!_outIsConsole || !Native.GetConsoleScreenBufferInfo(_hOut, out info)) return false;
            cols = info.srWindow.Right - info.srWindow.Left + 1;
            rows = info.srWindow.Bottom - info.srWindow.Top + 1;
            cursorRow = info.dwCursorPosition.Y - info.srWindow.Top;
            if (cols < 2) cols = 2; if (rows < 1) rows = 1;
            if (cursorRow < 0) cursorRow = 0; if (cursorRow > rows - 1) cursorRow = rows - 1;
            return true;
        }

        // Raw VT bytes from the child -> host terminal.
        public void Write(byte[] data, int count)
        {
            if (count <= 0) return;
            lock (_writeLock)
            {
                if (_outIsConsole)
                {
                    int need = _outDecoder.GetCharCount(data, 0, count, false);
                    if (need > _outChars.Length) _outChars = new char[need + 64];
                    int n = _outDecoder.GetChars(data, 0, count, _outChars, 0, false);
                    WriteChars(_outChars, n);
                }
                else
                {
                    int written; int off = 0;
                    byte[] tmp = data;
                    while (off < count)
                    {
                        if (off > 0) { tmp = new byte[count - off]; Array.Copy(data, off, tmp, 0, count - off); }
                        if (!Native.WriteFile(_hOut, tmp, count - off, out written, IntPtr.Zero) || written <= 0) break;
                        off += written;
                    }
                }
            }
        }

        public void Write(string s)
        {
            byte[] b = Encoding.UTF8.GetBytes(s);
            Write(b, b.Length);
        }

        private void WriteChars(char[] chars, int n)
        {
            int off = 0;
            while (off < n)
            {
                int written;
                char[] part = chars;
                if (off > 0) { part = new char[n - off]; Array.Copy(chars, off, part, 0, n - off); }
                if (!Native.WriteConsoleW(_hOut, part, n - off, out written, IntPtr.Zero) || written <= 0) break;
                off += written;
            }
        }
    }

    // Runs a command inside a pseudo console, mirrors its output to the host and feeds the emulator.
    public sealed class PtySession : IDisposable
    {
        private readonly string _cmdLine;
        private readonly string _cwd;
        private readonly Emulator _emu;
        private readonly HostConsole _host;
        private IntPtr _hPC = IntPtr.Zero;
        private IntPtr _inWrite = IntPtr.Zero, _outRead = IntPtr.Zero;
        private IntPtr _attrList = IntPtr.Zero;
        private Native.PROCESS_INFORMATION _pi;
        private Thread _reader, _input;
        private volatile bool _stopInput;
        private volatile bool _readerDone;
        private int _cols, _rows;
        private Exception _readerError;
        private long _bytesOut;
        private readonly object _emuLock = new object();
        private FileStream _rawDump;

        // Diagnostic: every byte received from the child is also appended to this file.
        public void SetRawDump(string path)
        {
            _rawDump = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.Read);
        }

        public PtySession(string cmdLine, string cwd, Emulator emu, HostConsole host, int cols, int rows)
        {
            _cmdLine = cmdLine; _cwd = cwd; _emu = emu; _host = host; _cols = cols; _rows = rows;
        }

        public long BytesFromChild { get { return _bytesOut; } }
        public int ProcessId { get { return _pi.dwProcessId; } }
        public object EmulatorLock { get { return _emuLock; } }
        public Exception ReaderError { get { return _readerError; } }

        private static void ThrowWin32(string what)
        {
            int err = Marshal.GetLastWin32Error();
            throw new InvalidOperationException(what + " failed (Win32 error " + err + ")");
        }

        public void Start()
        {
            IntPtr inRead, outWrite;
            if (!Native.CreatePipe(out inRead, out _inWrite, IntPtr.Zero, 0)) ThrowWin32("CreatePipe (input)");
            if (!Native.CreatePipe(out _outRead, out outWrite, IntPtr.Zero, 0)) ThrowWin32("CreatePipe (output)");

            Native.COORD size; size.X = (short)_cols; size.Y = (short)_rows;
            int hr = Native.CreatePseudoConsole(size, inRead, outWrite, 0, out _hPC);
            if (hr != 0) throw new InvalidOperationException("CreatePseudoConsole failed (HRESULT 0x" + hr.ToString("X8") + ")");
            // the pseudo console holds its own duplicates of these
            Native.CloseHandle(inRead);
            Native.CloseHandle(outWrite);

            IntPtr listSize = IntPtr.Zero;
            Native.InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref listSize);
            _attrList = Marshal.AllocHGlobal(listSize);
            if (!Native.InitializeProcThreadAttributeList(_attrList, 1, 0, ref listSize)) ThrowWin32("InitializeProcThreadAttributeList");
            if (!Native.UpdateProcThreadAttribute(_attrList, 0, Native.PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, _hPC, (IntPtr)IntPtr.Size, IntPtr.Zero, IntPtr.Zero))
                ThrowWin32("UpdateProcThreadAttribute");

            Native.STARTUPINFOEX si = new Native.STARTUPINFOEX();
            si.StartupInfo.cb = Marshal.SizeOf(typeof(Native.STARTUPINFOEX));
            si.lpAttributeList = _attrList;
            // STARTF_USESTDHANDLES with NULL handles: without it, when the parent's own stdin/stdout/
            // stderr are redirected (not console handles) CreateProcess copies them into the child
            // even with bInheritHandles=false, and the child's output bypasses the pseudo console.
            si.StartupInfo.dwFlags = Native.STARTF_USESTDHANDLES;
            si.StartupInfo.hStdInput = IntPtr.Zero; si.StartupInfo.hStdOutput = IntPtr.Zero; si.StartupInfo.hStdError = IntPtr.Zero;
            if (!Native.CreateProcessW(null, _cmdLine, IntPtr.Zero, IntPtr.Zero, false, Native.EXTENDED_STARTUPINFO_PRESENT, IntPtr.Zero, _cwd, ref si, out _pi))
                ThrowWin32("CreateProcess");

            _reader = new Thread(ReaderLoop);
            _reader.IsBackground = true;
            _reader.Name = "logterminal-pty-reader";
            _reader.Start();

            if (_host.InputIsConsole)
            {
                _input = new Thread(InputLoop);
                _input.IsBackground = true;
                _input.Name = "logterminal-input";
                _input.Start();
            }
        }

        private void ReaderLoop()
        {
            byte[] buf = new byte[16384];
            try
            {
                while (true)
                {
                    int n;
                    if (!Native.ReadFile(_outRead, buf, buf.Length, out n, IntPtr.Zero) || n <= 0) break; // broken pipe = pty closed
                    _bytesOut += n;
                    if (_rawDump != null) { try { _rawDump.Write(buf, 0, n); _rawDump.Flush(); } catch (Exception) { } }
                    _host.Write(buf, n);
                    lock (_emuLock)
                    {
                        _emu.Feed(buf, 0, n);
                        // keep the files current while output streams in (at most 4 rewrites per second)
                        int now = Environment.TickCount;
                        if (unchecked(now - _lastLiveFlush) >= 250)
                        {
                            _lastLiveFlush = now;
                            try { _emu.FlushLive(); } catch (Exception) { } // a file problem must not stop the live display
                        }
                    }
                }
            }
            catch (Exception ex) { _readerError = ex; }
            finally { _readerDone = true; }
        }

        private void InputLoop()
        {
            Native.INPUT_RECORD[] recs = new Native.INPUT_RECORD[64];
            StringBuilder sb = new StringBuilder();
            IntPtr hIn = _host.InputHandle;
            while (!_stopInput)
            {
                uint w = Native.WaitForSingleObject(hIn, 50);
                if (w != Native.WAIT_OBJECT_0) continue;
                if (_stopInput) break;
                int read;
                if (!Native.ReadConsoleInputW(hIn, recs, recs.Length, out read)) break;
                sb.Length = 0;
                bool win32;
                lock (_emuLock) { win32 = _emu.Win32InputMode; }
                for (int i = 0; i < read; i++)
                {
                    if (recs[i].EventType == Native.KEY_EVENT)
                    {
                        if (win32)
                        {
                            // Pass the key event through unchanged (arrows, F-keys, modifiers included).
                            AppendWin32Key(sb, recs[i].wVirtualKeyCode, recs[i].wVirtualScanCode, recs[i].UnicodeChar,
                                           recs[i].bKeyDown != 0, recs[i].dwControlKeyState, recs[i].wRepeatCount);
                        }
                        else if (recs[i].bKeyDown != 0 && recs[i].UnicodeChar != '\0')
                        {
                            int rep = recs[i].wRepeatCount; if (rep < 1) rep = 1;
                            for (int k = 0; k < rep; k++) sb.Append(recs[i].UnicodeChar);
                        }
                    }
                    // WINDOW_BUFFER_SIZE_EVENT is handled by polling in Tick()
                }
                if (sb.Length > 0) SendInput(sb.ToString());
            }
        }

        // Raw bytes -> the child's input pipe (plain text, VT replies or win32-input-mode records).
        public void SendInput(string text)
        {
            if (_inWrite == IntPtr.Zero) return;
            byte[] b = Encoding.UTF8.GetBytes(text);
            int written;
            Native.WriteFile(_inWrite, b, b.Length, out written, IntPtr.Zero);
        }

        // Type text into the child. In win32-input-mode each character becomes one key-down /
        // key-up record pair (virtual key and shift state from the host keyboard layout when
        // available), otherwise the characters are written as-is.
        public void SendText(string text)
        {
            bool win32;
            lock (_emuLock) { win32 = _emu.Win32InputMode; }
            if (!win32) { SendInput(text); return; }
            StringBuilder sb = new StringBuilder();
            foreach (char ch in text)
            {
                ushort vk = 0, sc = 0; uint ctrl = 0;
                if (ch == '\r' || ch == '\n') { vk = 0x0D; }
                else if (ch == '\t') { vk = 0x09; }
                else if (ch == 0x1B) { vk = 0x1B; }
                else if (ch == '\b') { vk = 0x08; }
                else
                {
                    short scan = Native.VkKeyScanW(ch);
                    if (scan != -1)
                    {
                        vk = (ushort)(scan & 0xFF);
                        int shift = (scan >> 8) & 0xFF;
                        if ((shift & 1) != 0) ctrl |= 0x0010;   // SHIFT_PRESSED
                        if ((shift & 2) != 0) ctrl |= 0x0008;   // LEFT_CTRL_PRESSED
                        if ((shift & 4) != 0) ctrl |= 0x0002;   // LEFT_ALT_PRESSED
                    }
                }
                if (vk != 0) { uint m = Native.MapVirtualKeyW(vk, 0); if (m <= 0xFFFF) sc = (ushort)m; }
                char uc = (ch == '\n') ? '\r' : ch;
                AppendWin32Key(sb, vk, sc, uc, true, ctrl, 1);
                AppendWin32Key(sb, vk, sc, uc, false, ctrl, 1);
            }
            SendInput(sb.ToString());
        }

        // win32-input-mode key record: ESC [ Vk ; Sc ; Uc ; Kd ; Cs ; Rc _
        internal static void AppendWin32Key(StringBuilder sb, ushort vk, ushort sc, char uc, bool down, uint ctrl, int repeat)
        {
            if (repeat < 1) repeat = 1;
            sb.Append((char)0x1B).Append('[')
              .Append((int)vk).Append(';').Append((int)sc).Append(';').Append((int)uc).Append(';')
              .Append(down ? 1 : 0).Append(';').Append(ctrl).Append(';').Append(repeat).Append('_');
        }

        public void Resize(int cols, int rows)
        {
            if (cols == _cols && rows == _rows) return;
            _cols = cols; _rows = rows;
            lock (_emuLock) { _emu.Resize(cols, rows); }
            if (_hPC != IntPtr.Zero)
            {
                Native.COORD size; size.X = (short)cols; size.Y = (short)rows;
                Native.ResizePseudoConsole(_hPC, size);
            }
        }

        // true when the child process has exited
        public bool WaitForExit(int ms)
        {
            if (_pi.hProcess == IntPtr.Zero) return true;
            return Native.WaitForSingleObject(_pi.hProcess, (uint)ms) == Native.WAIT_OBJECT_0;
        }

        private int _lastLiveFlush = Environment.TickCount;

        // Writes committed lines plus the current screen to the files and flushes them to disk.
        public void Flush()
        {
            lock (_emuLock) { _lastLiveFlush = Environment.TickCount; try { _emu.FlushLive(); } catch (Exception) { } }
        }

        // When the console window is closed (or the user logs off / shuts down), Windows gives the process a
        // few seconds before killing it, and PowerShell's finally block does not run. This handler uses that
        // time to write what is on screen and close the files properly. Ctrl+C / Ctrl+Break are passed on.
        private Native.ConsoleCtrlDelegate _ctrlHandler;
        private static readonly List<Native.ConsoleCtrlDelegate> s_ctrlHandlers = new List<Native.ConsoleCtrlDelegate>(); // keeps delegates alive
        private bool _closedByCtrl;
        public bool ClosedByConsoleEvent { get { return _closedByCtrl; } }

        public void InstallCloseHandler()
        {
            if (_ctrlHandler != null) return;
            _ctrlHandler = new Native.ConsoleCtrlDelegate(OnConsoleCtrl);
            lock (s_ctrlHandlers) { s_ctrlHandlers.Add(_ctrlHandler); }
            Native.SetConsoleCtrlHandler(_ctrlHandler, true);
        }

        private void RemoveCloseHandler()
        {
            if (_ctrlHandler == null) return;
            try { Native.SetConsoleCtrlHandler(_ctrlHandler, false); } catch (Exception) { }
            _ctrlHandler = null; // stays referenced in s_ctrlHandlers in case a call is in flight
        }

        private bool OnConsoleCtrl(uint ctrlType)
        {
            if (ctrlType != Native.CTRL_CLOSE_EVENT && ctrlType != Native.CTRL_LOGOFF_EVENT && ctrlType != Native.CTRL_SHUTDOWN_EVENT)
                return false;
            bool taken = false;
            try
            {
                Monitor.TryEnter(_emuLock, 2000, ref taken);
                if (taken)
                {
                    _closedByCtrl = true;
                    try { _emu.Finish(); } catch (Exception) { }
                    try { _emu.FlushIfDirty(); } catch (Exception) { }
                    try { _emu.CloseSinks(); } catch (Exception) { }
                }
            }
            catch (Exception) { }
            finally { if (taken) Monitor.Exit(_emuLock); }
            return true;
        }

        // Shut the pseudo console down and drain remaining output. Returns the child's exit code.
        public int Finish()
        {
            int code = -1;
            if (_pi.hProcess != IntPtr.Zero)
            {
                if (Native.WaitForSingleObject(_pi.hProcess, 0) != Native.WAIT_OBJECT_0)
                {
                    Native.TerminateProcess(_pi.hProcess, 0xC000013A);
                    Native.WaitForSingleObject(_pi.hProcess, 2000);
                }
                uint c;
                if (Native.GetExitCodeProcess(_pi.hProcess, out c)) code = unchecked((int)c);
            }
            // give conhost a moment to render the last frame before tearing it down
            Thread.Sleep(150);
            if (_hPC != IntPtr.Zero) { Native.ClosePseudoConsole(_hPC); _hPC = IntPtr.Zero; }
            if (_reader != null)
            {
                if (!_reader.Join(5000) && !_readerDone)
                {
                    // the pipe did not close (e.g. an orphaned child still holds it): stop waiting
                    if (_outRead != IntPtr.Zero) { Native.CloseHandle(_outRead); _outRead = IntPtr.Zero; }
                    _reader.Join(1000);
                }
                _reader = null;
            }
            _stopInput = true;
            if (_input != null) { _input.Join(1000); _input = null; }
            return code;
        }

        public void Dispose()
        {
            try { _stopInput = true; } catch (Exception) { }
            RemoveCloseHandler();
            try { if (_hPC != IntPtr.Zero) Finish(); } catch (Exception) { }
            if (_input != null) { try { _input.Join(500); } catch (Exception) { } _input = null; }
            if (_inWrite != IntPtr.Zero) { Native.CloseHandle(_inWrite); _inWrite = IntPtr.Zero; }
            if (_outRead != IntPtr.Zero) { Native.CloseHandle(_outRead); _outRead = IntPtr.Zero; }
            if (_rawDump != null) { try { _rawDump.Close(); } catch (Exception) { } _rawDump = null; }
            if (_attrList != IntPtr.Zero) { Native.DeleteProcThreadAttributeList(_attrList); Marshal.FreeHGlobal(_attrList); _attrList = IntPtr.Zero; }
            if (_pi.hThread != IntPtr.Zero) { Native.CloseHandle(_pi.hThread); _pi.hThread = IntPtr.Zero; }
            if (_pi.hProcess != IntPtr.Zero) { Native.CloseHandle(_pi.hProcess); _pi.hProcess = IntPtr.Zero; }
        }
    }
}
'@

if (('LogTerminal.PtySession' -as [type]) -and -not (('LogTerminal.BuildInfo' -as [type]) -and [LogTerminal.BuildInfo]::Id -eq '925f7a8a6e3c')) {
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
