// Unit tests for the LogTerminal emulator + sinks. Runs on mono/.NET (no Win32 calls).
// Build: mcs -langversion:5 -out:tests.exe <extracted LogTerminal.cs> EmulatorTests.cs ; mono tests.exe
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using LogTerminal;

public sealed class MemSink : ILineSink
{
    public List<string> Lines = new List<string>();
    public int Flushes;
    public void OnLine(Cell[] cells, int count) { Lines.Add(TextSink.LineText(cells, count)); }
    public int Provisionals;
    public List<string> LastProvisional = new List<string>();
    public void Flush() { Flushes++; }
    public void Close() { }
    public void WriteProvisional(List<Cell[]> lines)
    {
        Provisionals++;
        LastProvisional.Clear();
        foreach (Cell[] l in lines) LastProvisional.Add(TextSink.LineText(l, l.Length));
    }
}

public static class Tests
{
    static int _failed, _passed;
    static string _tmp;

    static void Check(bool cond, string name, string detail)
    {
        if (cond) { _passed++; Console.WriteLine("  ok   " + name); }
        else { _failed++; Console.WriteLine("  FAIL " + name + (detail != null ? "\n       " + detail.Replace("\n", "\n       ") : "")); }
    }

    static void Eq(string expected, string actual, string name)
    {
        Check(expected == actual, name, "expected: " + Show(expected) + "\nactual:   " + Show(actual));
    }

    static string Show(string s) { return s == null ? "<null>" : "\"" + s.Replace("\r", "\\r").Replace("\n", "\\n").Replace("\x1b", "\\e") + "\""; }

    // Emulator with a memory sink; returns (emu, sink)
    static Emulator Make(int cols, int rows, bool join, out MemSink sink)
    {
        Emulator e = new Emulator(cols, rows, join);
        sink = new MemSink();
        e.AddSink(sink);
        return e;
    }

    static string Joined(MemSink s) { return string.Join("\n", s.Lines.ToArray()); }

    static void Scroll(Emulator e, int n) { for (int i = 0; i < n; i++) e.FeedString("\r\n"); }

    static void Main()
    {
        _tmp = Path.Combine(Path.GetTempPath(), "logterminal-tests-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(_tmp);
        Console.WriteLine("temp dir: " + _tmp);

        TestProgressBarCR();
        TestWin32InputMode();
        TestConPtyRepaint();
        TestWrapJoin();
        TestWrapKeep();
        TestUtf8Split();
        TestColorsHtmlRtf();
        TestAltScreen();
        TestClearScreenLogsContent();
        TestScrollRegion();
        TestInsertDelete();
        TestTabsBackspace();
        TestOscDropped();
        TestCursorMoves();
        TestResizeShrink();
        TestAppendHtmlRtf();
        TestFlushOnDirty();
        TestWideChars();
        TestNoEscapesEver();
        TestCursorUpOverwrite();
        TestEraseWithBackground();
        TestFinishTrimsBlankRows();
        TestLiveFilesDuringRun();
        TestLiveNoDuplicates();
        TestLiveHeaderLine();
        TestLiveAppend();
        TestLiveAltScreen();
        TestLiveThrottleState();
        TestNoLineBreaks();

        Console.WriteLine();
        Console.WriteLine(_passed + " passed, " + _failed + " failed");
        try { Directory.Delete(_tmp, true); } catch (Exception) { }
        Environment.Exit(_failed == 0 ? 0 : 1);
    }

    // 1. \r progress bar redraws must collapse to the final state
    static void TestProgressBarCR()
    {
        Console.WriteLine("ProgressBarCR");
        MemSink s; Emulator e = Make(40, 5, true, out s);
        e.FeedString("Start\r\n");
        for (int p = 0; p <= 100; p += 10) e.FeedString("Progress: [" + new string('#', p / 10) + new string('.', 10 - p / 10) + "] " + p + "%\r");
        e.FeedString("\r\nDone\r\n");
        e.Finish();
        Eq("Start\nProgress: [##########] 100%\nDone", Joined(s), "final state only");
    }

    // 2. ConPTY style: lines painted, then cursor moved back and a line repainted/erased; later scrolls
    static void TestConPtyRepaint()
    {
        Console.WriteLine("ConPtyRepaint");
        MemSink s; Emulator e = Make(30, 6, true, out s);
        e.FeedString("\x1b[?25l\x1b[2J\x1b[m\x1b[H"); // ConPTY first paint
        e.FeedString("line 1\r\nline 2\r\nline 3\r\nline 4\r\n");
        // conhost repaints line 2 at absolute position with EL, then returns to the bottom
        e.FeedString("\x1b[2;1H\x1b[Kline 2 (updated)\x1b[5;1H");
        // paint a line, then repaint the same line again (dirty region repaint, must not duplicate)
        e.FeedString("line 5\x1b[5;1Hline 5\x1b[K\r\n");
        // scroll optimisation: newline at the bottom then paint the new row with CUP
        e.FeedString("\x1b[6;1Hline 6\x1b[?25h");
        Scroll(e, 6); // scroll everything off the top; the 6 lines must be logged exactly once
        e.Finish();
        Eq("line 1\nline 2 (updated)\nline 3\nline 4\nline 5\nline 6", Joined(s), "repaint without duplicates");
    }

    // 3. soft-wrapped lines are joined (default)
    static void TestWrapJoin()
    {
        Console.WriteLine("WrapJoin");
        MemSink s; Emulator e = Make(20, 4, true, out s);
        string longLine = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdefghi"; // 45 chars
        e.FeedString(longLine + "\r\nnext\r\n");
        e.FeedString("exactly twenty chars\r\nafter\r\n"); // 20 chars exactly: wrap pending, then CRLF -> no blank line
        e.Finish();
        Eq(longLine + "\nnext\nexactly twenty chars\nafter", Joined(s), "joined logical lines");
    }

    static void TestWrapKeep()
    {
        Console.WriteLine("WrapKeep");
        MemSink s; Emulator e = Make(20, 4, false, out s);
        string longLine = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdefghi";
        e.FeedString(longLine + "\r\nnext\r\n");
        e.Finish();
        Eq("ABCDEFGHIJKLMNOPQRST\nUVWXYZ0123456789abcd\nefghi\nnext", Joined(s), "visual rows kept");
    }

    // 5. UTF-8 sequences split across read boundaries
    static void TestUtf8Split()
    {
        Console.WriteLine("Utf8Split");
        string text = "héllo wörld ✓ 日本 \U0001F600 end";
        byte[] bytes = Encoding.UTF8.GetBytes(text + "\r\n");
        bool allOk = true; string firstBad = null;
        for (int cut = 1; cut < bytes.Length; cut++)
        {
            MemSink s; Emulator e = Make(60, 3, true, out s);
            e.Feed(bytes, 0, cut);
            e.Feed(bytes, cut, bytes.Length - cut);
            e.Finish();
            if (Joined(s) != text) { allOk = false; if (firstBad == null) firstBad = "cut=" + cut + " -> " + Show(Joined(s)); }
        }
        Check(allOk, "every split point decodes identically", firstBad);
        // byte at a time, also with an escape sequence split
        {
            MemSink s; Emulator e = Make(60, 3, true, out s);
            byte[] b2 = Encoding.UTF8.GetBytes("\x1b[31mré\x1b[0md ✓\r\n");
            for (int i = 0; i < b2.Length; i++) e.Feed(b2, i, 1);
            e.Finish();
            Eq("réd ✓", Joined(s), "byte-at-a-time with split escape");
        }
    }

    // 6. colours in HTML and RTF
    static void TestColorsHtmlRtf()
    {
        Console.WriteLine("ColorsHtmlRtf");
        string html = Path.Combine(_tmp, "c.html"), rtf = Path.Combine(_tmp, "c.rtf"), log = Path.Combine(_tmp, "c.log");
        Emulator e = new Emulator(40, 4, true);
        e.AddSink(new TextSink(log, false));
        e.AddSink(new HtmlSink(html, false, "t"));
        e.AddSink(new RtfSink(rtf, false, 40));
        e.FeedString("\x1b[31mred\x1b[0m plain \x1b[1;32mboldgreen\x1b[m\r\n");
        e.FeedString("\x1b[38;5;208morange\x1b[0m \x1b[38;2;1;2;3mtrue\x1b[0m \x1b[7mrev\x1b[0m \x1b[44mbluebg\x1b[0m\r\n");
        e.FeedString("\x1b[38:2::10:20:30mcolon\x1b[0m \x1b[4munder\x1b[24m <&>\r\n");
        e.Finish(); e.CloseSinks();
        string h = File.ReadAllText(html), r = File.ReadAllText(rtf), l = File.ReadAllText(log);
        Eq("red plain boldgreen\r\norange true rev bluebg\r\ncolon under <&>\r\n", l, "plain log text");
        Check(h.Contains("<span style=\"color:#C50F1F;\">red</span> plain <span style=\"color:#16C60C;\">boldgreen</span>"), "html red + bold->bright green", h);
        Check(h.Contains("color:#FF8700;\">orange"), "html 256-colour", h);
        Check(h.Contains("color:#010203;\">true"), "html truecolor", h);
        Check(h.Contains("style=\"color:#0C0C0C;background:#CCCCCC;\">rev"), "html reverse video", h);
        Check(h.Contains("background:#0037DA;\">bluebg"), "html blue background", h);
        Check(h.Contains("color:#0A141E;\">colon"), "html colon-form truecolor", h);
        Check(h.Contains("<span class=\"u\">under</span> &lt;&amp;&gt;"), "html underline + escaping", h);
        Check(h.TrimEnd().EndsWith("</pre></body></html>"), "html footer", null);
        Check(h.StartsWith("<!DOCTYPE html>"), "html header", null);
        Check(r.StartsWith("{\\rtf1") && r.TrimEnd().EndsWith("}"), "rtf braces", null);
        Check(r.Contains("\\cf2\\highlight1 red"), "rtf red (colour table index 2)", r);
        Check(r.Contains("\\cf11\\highlight1 boldgreen") || r.Contains("\\cf11\\highlight1\\b boldgreen"), "rtf bold green -> bright green", r);
        Check(r.Contains("\\cf1\\highlight8 rev"), "rtf reverse", r);
        Check(r.Contains("\\cf8\\highlight5 bluebg"), "rtf blue bg", r);
        Check(r.Contains("\\cf209\\highlight1 orange"), "rtf 256-colour index", r);
        Check(Regex.Matches(r, "\\\\red").Count == 256, "rtf colour table has 256 entries", null);
        Check(!r.Contains("\x1b") && !h.Contains("\x1b"), "no escape codes in html/rtf", null);
    }

    // 7. alternate screen
    static void TestAltScreen()
    {
        Console.WriteLine("AltScreen");
        MemSink s; Emulator e = Make(30, 4, true, out s);
        e.FeedString("main 1\r\nmain 2\r\n");
        e.FeedString("\x1b[?1049h\x1b[Halt screen text\x1b[2;1Hsecond alt\x1b[?1049l");
        e.FeedString("main 3\r\n");
        e.Finish();
        Eq("alt screen text\nsecond alt\nmain 1\nmain 2\nmain 3", Joined(s), "alt content logged, main intact");
    }

    // 8. cls: what was visible gets logged
    static void TestClearScreenLogsContent()
    {
        Console.WriteLine("ClearScreen");
        MemSink s; Emulator e = Make(30, 5, true, out s);
        e.FeedString("before 1\r\nbefore 2\r\n\x1b[2J\x1b[Hafter\r\n");
        e.Finish();
        Eq("before 1\nbefore 2\nafter", Joined(s), "content before cls kept");
    }

    // 9. scroll regions: lines leaving a region that does not start at the top are NOT logged
    static void TestScrollRegion()
    {
        Console.WriteLine("ScrollRegion");
        MemSink s; Emulator e = Make(30, 5, true, out s);
        e.FeedString("header\r\n");
        e.FeedString("\x1b[2;4r\x1b[2;1H");
        e.FeedString("a\r\nb\r\nc\r\nd\r\ne\r\n"); // region rows 2-4: a,b,c scroll out of the region (not logged); d,e,blank remain
        e.FeedString("\x1b[r\x1b[5;1Hfooter");
        e.Finish();
        Eq("header\nd\ne\n\nfooter", Joined(s), "region scrolling");
        // region at top: lines scrolling off the top row are logged
        Emulator e2 = Make(30, 5, true, out s);
        e2.FeedString("\x1b[1;3r1\r\n2\r\n3\r\n4\r\n5\r\n\x1b[r");
        e2.Finish();
        Eq("1\n2\n3\n4\n5", Joined(s), "top region logs scrolled lines");
    }

    // 10. ICH/DCH/IL/DL/ECH
    static void TestInsertDelete()
    {
        Console.WriteLine("InsertDelete");
        MemSink s; Emulator e = Make(30, 4, true, out s);
        e.FeedString("abcdef\x1b[3G\x1b[2@XY");             // insert 2 blanks at col 3, type XY -> abXYcdef
        e.FeedString("\x1b[7G\x1b[P");                        // delete 'e' (col 7) -> abXYcdf
        e.FeedString("\r\nrow2\r\nrow3\x1b[2;1H\x1b[L");    // insert blank line above row2 -> row2 moves to 3, row3 to 4
        e.FeedString("\x1b[3;1H\x1b[M");                      // delete row 3 (row2) -> row3 moves up
        e.FeedString("\x1b[3;3H\x1b[2X");                     // erase 2 chars in row3 at col 3 -> "ro"
        e.Finish();
        Eq("abXYcdf\n\nro", Joined(s), "insert/delete chars and lines");
    }

    // 11. tabs and backspace
    static void TestTabsBackspace()
    {
        Console.WriteLine("TabsBackspace");
        MemSink s; Emulator e = Make(40, 3, true, out s);
        e.FeedString("a\tb\tc\r\n");
        e.FeedString("abc\b\bXY\r\n");
        e.FeedString("12345678\tX\r\n");
        e.Finish();
        Eq("a       b       c\naXY\n12345678        X", Joined(s), "tab stops every 8, BS overwrites");
    }

    // 12. OSC (titles) and DCS dropped entirely
    static void TestOscDropped()
    {
        Console.WriteLine("OscDropped");
        MemSink s; Emulator e = Make(40, 3, true, out s);
        e.FeedString("\x1b]0;my window title\x07one\r\n\x1b]2;other\x1b\\two\r\n\x1bP+q544e\x1b\\three\r\n");
        e.Finish();
        Eq("one\ntwo\nthree", Joined(s), "OSC/DCS content not printed");
    }

    // 13. assorted cursor movement
    static void TestCursorMoves()
    {
        Console.WriteLine("CursorMoves");
        MemSink s; Emulator e = Make(20, 5, true, out s);
        e.FeedString("\x1b[3;5HX");          // CUP row3 col5
        e.FeedString("\x1b[2A\x1b[3DY");     // up 2, left 3 -> row1 col 3
        e.FeedString("\x1b[4dZ");            // VPA row 4 (col after Y = col 4)
        e.FeedString("\x1b[10GW");           // CHA col 10
        e.FeedString("\x1b[s\x1b[1;1HS\x1b[uV"); // save, home, restore
        e.FeedString("\x1b[5;1H\x1b[1Eend");  // CNL from last row: stays on last row
        e.Finish();
        Eq("S Y\n\n    X\n   Z     WV\nend", Joined(s), "CUP/CUU/CUB/VPA/CHA/save/restore");
    }

    // 14. shrinking the window: rows leaving the top are logged, no duplicates afterwards
    static void TestResizeShrink()
    {
        Console.WriteLine("ResizeShrink");
        MemSink s; Emulator e = Make(30, 6, true, out s);
        e.FeedString("r1\r\nr2\r\nr3\r\nr4\r\nr5"); // cursor on row 5 (index 4), row 6 blank
        e.Resize(30, 3);                             // 3 rows removed: 1 blank from bottom, 2 from the top
        Eq("r1\nr2", Joined(s), "rows scrolled off by shrink");
        e.FeedString("\r\nr6\r\n");
        e.Finish();
        Eq("r1\nr2\nr3\nr4\nr5\nr6", Joined(s), "continues without duplicates");
        Emulator e2 = Make(30, 3, true, out s);
        e2.FeedString("w1\r\n");
        e2.Resize(50, 10);
        e2.FeedString("w2\r\n");
        e2.Finish();
        Eq("w1\nw2", Joined(s), "grow keeps content");
    }

    // 15. -Append on html/rtf continues the existing document
    static void TestAppendHtmlRtf()
    {
        Console.WriteLine("AppendHtmlRtf");
        string html = Path.Combine(_tmp, "a.html"), rtf = Path.Combine(_tmp, "a.rtf"), log = Path.Combine(_tmp, "a.log");
        for (int run = 0; run < 2; run++)
        {
            Emulator e = new Emulator(20, 3, true);
            e.AddSink(new TextSink(log, run > 0));
            e.AddSink(new HtmlSink(html, run > 0, "t"));
            e.AddSink(new RtfSink(rtf, run > 0, 20));
            e.FeedString("run " + run + "\r\n");
            e.Finish(); e.CloseSinks();
        }
        string h = File.ReadAllText(html), r = File.ReadAllText(rtf), l = File.ReadAllText(log);
        Eq("run 0\r\nrun 1\r\n", l, "log appended");
        Check(Regex.Matches(h, "<!DOCTYPE").Count == 1 && Regex.Matches(h, "</html>").Count == 1 && h.Contains("run 0\n") && h.Contains("run 1\n"), "html single header/footer", h);
        Check(Regex.Matches(r, "\\{\\\\rtf1").Count == 1 && r.Contains("run 0") && r.Contains("run 1") && r.TrimEnd().EndsWith("}"), "rtf single header/footer", r);
        int opens = 0, closes = 0; bool esc = false;
        foreach (char c in r) { if (esc) { esc = false; continue; } if (c == '\\') esc = true; else if (c == '{') opens++; else if (c == '}') closes++; }
        Check(opens == closes, "rtf braces balanced (" + opens + "/" + closes + ")", null);
    }

    // 16. flush happens when lines were emitted
    static void TestFlushOnDirty()
    {
        Console.WriteLine("FlushOnDirty");
        MemSink s; Emulator e = Make(20, 2, true, out s);
        e.FeedString("x");
        Check(!e.FlushIfDirty(), "no flush without finalized lines", null);
        e.FeedString("\r\ny\r\n");
        Check(e.FlushIfDirty() && s.Flushes == 1, "flush after line scrolled off", null);
        Check(!e.FlushIfDirty(), "not dirty twice", null);
    }

    // 17. wide characters take two cells
    static void TestWideChars()
    {
        Console.WriteLine("WideChars");
        MemSink s; Emulator e = Make(10, 3, true, out s);
        e.FeedString("日本語テスト\r\n");           // 6 wide chars = 12 cells -> wraps after 5 (10 cells)
        e.FeedString("ab日\x1b[3GX\r\n");           // overwrite first half of the wide char
        e.Finish();
        Eq("日本語テスト\nabX", Joined(s), "wide char wrapping and overwrite");
    }

    // 18. big random-ish stream: output must never contain ESC or C0 controls
    static void TestNoEscapesEver()
    {
        Console.WriteLine("NoEscapesEver");
        MemSink s; Emulator e = Make(50, 8, true, out s);
        Random rnd = new Random(1234);
        string[] seqs = { "\x1b[1;31m", "\x1b[0m", "\x1b[K", "\x1b[2K", "\x1b[H", "\x1b[3;4H", "\x1b[?25l", "\x1b[?25h", "\x1b]0;t\x07", "\r", "\r\n", "\t", "\b", "\x1b[2J", "\x1b[s", "\x1b[u", "\x1b[38;2;10;20;30m", "\x1b[5A", "\x1b[3B", "\x1b[7C", "\x1b[2D", "\x1b[L", "\x1b[M", "\x1b[@", "\x1b[P", "\x1b[X", "\x1b[2;6r", "\x1b[r", "\x1b7", "\x1b8", "\x1bM", "\x1b[?1049h", "\x1b[?1049l", "\x1b(B", "\x1b[0;1;4;7;38;5;100;48;5;20m" };
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < 5000; i++)
        {
            if (rnd.Next(3) == 0) sb.Append(seqs[rnd.Next(seqs.Length)]);
            else sb.Append((char)('a' + rnd.Next(26)));
        }
        byte[] bytes = Encoding.UTF8.GetBytes(sb.ToString());
        int off = 0;
        while (off < bytes.Length) { int n = Math.Min(rnd.Next(1, 40), bytes.Length - off); e.Feed(bytes, off, n); off += n; }
        e.Finish();
        string all = Joined(s);
        bool clean = true;
        foreach (char c in all) if (c < 0x20 && c != '\n') clean = false;
        Check(clean && !all.Contains("\x1b"), "no control characters in output (" + s.Lines.Count + " lines)", null);
    }

    // 19. cursor-up redraw (multi-line progress such as PowerShell/npm style) collapses to final frame
    static void TestCursorUpOverwrite()
    {
        Console.WriteLine("CursorUpOverwrite");
        MemSink s; Emulator e = Make(30, 6, true, out s);
        e.FeedString("Task A: 10%\r\nTask B: 20%\r\n");
        e.FeedString("\x1b[2A\rTask A: 100%\x1b[K\r\n\rTask B: 100%\x1b[K\r\n");
        e.FeedString("finished\r\n");
        e.Finish();
        Eq("Task A: 100%\nTask B: 100%\nfinished", Joined(s), "redraw with CUU");
    }

    // 20. erase uses the current background colour (color 1F + cls style)
    static void TestEraseWithBackground()
    {
        Console.WriteLine("EraseWithBackground");
        string html = Path.Combine(_tmp, "bg.html");
        Emulator e = new Emulator(10, 2, true);
        e.AddSink(new HtmlSink(html, false, "t"));
        e.FeedString("\x1b[44m\x1b[2Jhi\r\n\r\n");
        e.Finish(); e.CloseSinks();
        string h = File.ReadAllText(html);
        Check(h.Contains("<span style=\"background:#0037DA;\">hi        </span>"), "erased cells keep background", h);
    }

    // 21. Finish writes screen rows up to the last non-blank one, nothing more
    static void TestFinishTrimsBlankRows()
    {
        Console.WriteLine("FinishTrimsBlankRows");
        MemSink s; Emulator e = Make(10, 10, true, out s);
        e.FeedString("a\r\n\r\nb\r\n\r\n\r\n");
        e.Finish();
        Check(s.Lines.Count == 3 && Joined(s) == "a\n\nb", "trailing blank rows dropped, inner blank kept", Joined(s));
    }

    static void TestWin32InputMode()
    {
        Console.WriteLine("Win32InputMode");
        MemSink s; Emulator e = Make(20, 3, true, out s);
        Check(!e.Win32InputMode, "win32-input-mode off by default", "");
        e.FeedString("\x1b[?9001h\x1b[?1004h");
        Check(e.Win32InputMode, "ESC[?9001h turns win32-input-mode on", "");
        e.FeedString("\x1b[?9001l");
        Check(!e.Win32InputMode, "ESC[?9001l turns it off again", "");
        Check(s.Lines.Count == 0, "mode sequences produce no output", s.Lines.Count.ToString());
        System.Text.StringBuilder sb = new System.Text.StringBuilder();
        PtySession.AppendWin32Key(sb, 0x4E, 49, 'N', true, 0x10, 1);
        PtySession.AppendWin32Key(sb, 0x4E, 49, 'N', false, 0x10, 0);
        Check(sb.ToString() == "\x1b[78;49;78;1;16;1_\x1b[78;49;78;0;16;1_", "win32 key record format", sb.ToString());
    }

    static string ReadShared(string path)
    {
        using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        using (StreamReader r = new StreamReader(fs, Encoding.UTF8)) return r.ReadToEnd();
    }

    static int RtfBraceBalance(string r)
    {
        int bal = 0; bool esc = false;
        foreach (char c in r) { if (esc) { esc = false; continue; } if (c == '\\') esc = true; else if (c == '{') bal++; else if (c == '}') bal--; }
        return bal;
    }

    // live writing: the files hold the screen and are valid documents while the child still runs
    static void TestLiveFilesDuringRun()
    {
        Console.WriteLine("LiveFilesDuringRun");
        string html = Path.Combine(_tmp, "l.html"), rtf = Path.Combine(_tmp, "l.rtf"), log = Path.Combine(_tmp, "l.log");
        Emulator e = new Emulator(40, 10, true);
        e.AddSink(new TextSink(log, false));
        e.AddSink(new HtmlSink(html, false, "t"));
        e.AddSink(new RtfSink(rtf, false, 40));
        e.FeedString("\x1b[31mline one\x1b[0m\r\nline two\r\nprogress 10%");
        Check(e.FlushLive(), "FlushLive wrote", null);
        string l = ReadShared(log), h = ReadShared(html), r = ReadShared(rtf);
        Eq("line one\r\nline two\r\nprogress 10%\r\n", l, "log holds on-screen rows mid-run");
        Check(h.TrimEnd().EndsWith("</pre></body></html>") && h.Contains("line two\n"), "html complete mid-run", h);
        Check(r.Contains("line two") && r.TrimEnd().EndsWith("}") && RtfBraceBalance(r) == 0, "rtf complete mid-run", r);
        Check(!e.FlushLive(), "no rewrite when nothing changed", null);
        e.FeedString("\rprogress 90%\r\nline four\r\n");
        e.FlushLive();
        Eq("line one\r\nline two\r\nprogress 90%\r\nline four\r\n", ReadShared(log), "provisional row rewritten, not duplicated");
        e.Finish(); e.CloseSinks();
        l = File.ReadAllText(log); h = File.ReadAllText(html); r = File.ReadAllText(rtf);
        Eq("line one\r\nline two\r\nprogress 90%\r\nline four\r\n", l, "final log");
        Check(Regex.Matches(h, "</html>").Count == 1 && Regex.Matches(h, "line four").Count == 1, "html single footer after close", h);
        Check(RtfBraceBalance(r) == 0 && Regex.Matches(r, "line four").Count == 1, "rtf balanced after close", r);
    }

    // a session with live flushes after every chunk gives the same files as one without
    static void TestLiveNoDuplicates()
    {
        Console.WriteLine("LiveNoDuplicates");
        string[] chunks = {
            "a1\r\na2\r\na3\r\n", "a4 partial", " rest\r\n\x1b[32mgreen\x1b[0m\r\n",
            "b1\r\nb2\r\nb3\r\nb4\r\nb5\r\n", "\x1b[2J\x1b[Hafter cls\r\n", "wrap-wrap-wrap-wrap-wrap-wrap\r\n",
            "\x1b[?1049halt screen\r\n", "\x1b[?1049lback\r\n", "c1\r\nc2"
        };
        string[] outs = new string[4];
        for (int mode = 0; mode < 2; mode++)
        {
            string log = Path.Combine(_tmp, "nd" + mode + ".log"), html = Path.Combine(_tmp, "nd" + mode + ".html"), rtf = Path.Combine(_tmp, "nd" + mode + ".rtf");
            Emulator e = new Emulator(12, 4, true);
            e.AddSink(new TextSink(log, false));
            e.AddSink(new HtmlSink(html, false, "t"));
            e.AddSink(new RtfSink(rtf, false, 12));
            foreach (string c in chunks) { e.FeedString(c); if (mode == 1) e.FlushLive(); }
            e.Finish(); e.CloseSinks();
            if (mode == 0) { outs[0] = File.ReadAllText(log); outs[1] = File.ReadAllText(html) + "\0" + File.ReadAllText(rtf); }
            else { outs[2] = File.ReadAllText(log); outs[3] = File.ReadAllText(html) + "\0" + File.ReadAllText(rtf); }
        }
        Eq(outs[0], outs[2], "log identical with and without live flushes");
        Check(outs[1] == outs[3], "html/rtf identical with and without live flushes", null);
    }

    // header line comes first and is not affected by provisional rewrites
    static void TestLiveHeaderLine()
    {
        Console.WriteLine("LiveHeaderLine");
        string log = Path.Combine(_tmp, "hd.log"), html = Path.Combine(_tmp, "hd.html");
        Emulator e = new Emulator(30, 5, true);
        e.AddSink(new TextSink(log, false));
        e.AddSink(new HtmlSink(html, false, "t"));
        e.WriteText("E:\\USER\\test>.\\logterminal.ps1 test_colors.bat <x> -html");
        e.FlushLive();
        Eq("E:\\USER\\test>.\\logterminal.ps1 test_colors.bat <x> -html\r\n", ReadShared(log), "header written before the child starts");
        e.FeedString("out1\r\nout2");
        e.FlushLive();
        e.FeedString("\r\nout3\r\n");
        e.Finish(); e.CloseSinks();
        Eq("E:\\USER\\test>.\\logterminal.ps1 test_colors.bat <x> -html\r\nout1\r\nout2\r\nout3\r\n", File.ReadAllText(log), "header then output");
        Check(File.ReadAllText(html).Contains("test_colors.bat &lt;x&gt; -html\nout1\n"), "html header escaped", null);
        Check(e.LineCount == 3, "header not counted in LineCount (" + e.LineCount + ")", null);
    }

    // -Append with live writing: earlier run kept, single html/rtf footer
    static void TestLiveAppend()
    {
        Console.WriteLine("LiveAppend");
        string html = Path.Combine(_tmp, "la.html"), rtf = Path.Combine(_tmp, "la.rtf"), log = Path.Combine(_tmp, "la.log");
        for (int run = 0; run < 2; run++)
        {
            Emulator e = new Emulator(20, 3, true);
            e.AddSink(new TextSink(log, run > 0));
            e.AddSink(new HtmlSink(html, run > 0, "t"));
            e.AddSink(new RtfSink(rtf, run > 0, 20));
            e.FeedString("run " + run + "\r\n");
            e.FlushLive();
            if (run == 1)
            {
                string mid = ReadShared(html);
                Check(mid.Contains("run 0\n") && mid.Contains("run 1\n") && Regex.Matches(mid, "</html>").Count == 1, "appended html valid mid-run", mid);
            }
            e.FeedString("more " + run + "\r\n");
            e.Finish(); e.CloseSinks();
        }
        string h = File.ReadAllText(html), r = File.ReadAllText(rtf), l = File.ReadAllText(log);
        Eq("run 0\r\nmore 0\r\nrun 1\r\nmore 1\r\n", l, "log appended");
        Check(Regex.Matches(h, "</html>").Count == 1 && Regex.Matches(h, "<!DOCTYPE").Count == 1, "html single header/footer", h);
        Check(RtfBraceBalance(r) == 0 && Regex.Matches(r, "\\{\\\\rtf1").Count == 1, "rtf single header, balanced", r);
    }

    // snapshot while in the alternate screen: alt content, then main content (as Finish would write)
    static void TestLiveAltScreen()
    {
        Console.WriteLine("LiveAltScreen");
        MemSink s; Emulator e = Make(20, 4, true, out s);
        e.FeedString("main1\r\n\x1b[?1049hALT\r\n");
        e.FlushLive();
        Eq("ALT\nmain1", string.Join("\n", s.LastProvisional.ToArray()), "alt snapshot");
        Eq("", Joined(s), "nothing committed yet");
    }

    static void TestLiveThrottleState()
    {
        Console.WriteLine("LiveThrottleState");
        MemSink s; Emulator e = Make(20, 4, true, out s);
        Check(!e.FlushLive(), "clean emulator: no flush", null);
        e.FeedString("x");
        Check(e.FlushLive() && s.Provisionals == 1 && s.Flushes == 1, "dirty after feed", null);
        Check(!e.FlushLive() && s.Provisionals == 1, "clean again", null);
    }

    // -NoLineBreaks: ConPTY (Win10) sends a soft-wrapped line as "80 chars + CRLF"; join rows filled to the last column
    static void TestNoLineBreaks()
    {
        Console.WriteLine("NoLineBreaks");
        string first = "E:\\USER\\temp_ytdl>gallery-dl.exe -X \"E:\\USER\\temp_ytdl\\gdl_patches\" \"https://www"; // 80 chars
        Check(first.Length == 80, "fixture is 80 cols (" + first.Length + ")", null);
        string rest = ".deviantart.com/thetinydude1/art/4th-Of-July-Cookout-1352128104\" --no-skip";
        string stream = first + "\r\n" + rest + "\r\nshort line\r\n\r\n" + first + "\r\n" + rest + "\r\n";
        // default: what the screen shows (two rows)
        MemSink s; Emulator e = Make(80, 5, true, out s);
        e.FeedString(stream); e.Finish();
        Eq(first + "\n" + rest + "\nshort line\n\n" + first + "\n" + rest, Joined(s), "default keeps the break (stream has no wrap info)");
        // -NoLineBreaks: joined, both via scroll-off and via Finish
        e = Make(80, 5, true, out s); e.JoinFullRows = true;
        e.FeedString(stream); e.Finish();
        Eq(first + rest + "\nshort line\n\n" + first + rest, Joined(s), "full rows joined with the next row");
        // live snapshot joins too
        e = Make(80, 10, true, out s); e.JoinFullRows = true;
        e.FeedString(first + "\r\n" + rest);
        e.FlushLive();
        Eq(first + rest, string.Join("\n", s.LastProvisional.ToArray()), "provisional snapshot joined");
        // a real auto-wrap (no CRLF) still joins; a 79-col line does not
        e = Make(80, 5, true, out s); e.JoinFullRows = true;
        e.FeedString(first + rest + "\r\n" + first.Substring(1) + "\r\nnext\r\n"); e.Finish();
        Eq(first + rest + "\n" + first.Substring(1) + "\nnext", Joined(s), "auto-wrap joined, 79-col line not");
        // documented side effect: a line exactly 80 wide is glued to the following line
        e = Make(80, 5, true, out s); e.JoinFullRows = true;
        e.FeedString(first + "\r\nnext\r\n"); e.Finish();
        Eq(first + "next", Joined(s), "exactly-full line is joined (documented)");
        // row filled with a wide char in the last two columns counts as full
        e = Make(10, 3, true, out s); e.JoinFullRows = true;
        e.FeedString("abcdefgh\u65e5\r\nij\r\n"); e.Finish();
        Eq("abcdefgh\u65e5ij", Joined(s), "wide char at the edge");
        // KeepWrap off => JoinFullRows irrelevant
        e = Make(80, 5, false, out s); e.JoinFullRows = true;
        e.FeedString(first + "\r\n" + rest + "\r\n"); e.Finish();
        Eq(first + "\n" + rest, Joined(s), "no join when wrapped rows are kept");
    }
}
