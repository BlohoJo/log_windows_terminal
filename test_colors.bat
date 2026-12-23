@echo off
setlocal EnableDelayedExpansion
rem ---------------------------------------------------------------------------
rem test_colors.bat - exercises logterminal.ps1 on Windows:
rem   .\logterminal.ps1 .\test_colors.bat .\out\test_colors.log -html -rtf
rem Expected: colours visible live in Windows Terminal; the .log contains each
rem line once, the progress bar only as its final "100%" state, no escape codes.
rem The batch exits with code 7 so you can check "$LASTEXITCODE" afterwards.
rem ---------------------------------------------------------------------------

rem ESC character (0x1B) and CR character (0x0D)
for /f %%a in ('echo prompt $E^| cmd') do set "ESC=%%a"
for /f %%a in ('copy /Z "%~dpf0" nul') do set "CR=%%a"

echo === logterminal test_colors.bat ===
echo.
echo [1] ANSI escape colours
echo   !ESC![31mred!ESC![0m  !ESC![32mgreen!ESC![0m  !ESC![1;33mbold yellow!ESC![0m  !ESC![4munderline!ESC![0m  !ESC![7mreverse!ESC![0m
echo   !ESC![44;97m white on blue !ESC![0m  !ESC![38;5;208m256-colour orange!ESC![0m  !ESC![38;2;255;105;180mtruecolor pink!ESC![0m  !ESC![48;2;30;90;30;97m truecolor bg !ESC![0m
echo.

echo [2] Legacy console colours (SetConsoleTextAttribute via PowerShell Write-Host)
powershell -NoProfile -Command "Write-Host '  Write-Host Green' -ForegroundColor Green; Write-Host '  Write-Host Yellow on DarkBlue' -ForegroundColor Yellow -BackgroundColor DarkBlue; Write-Host '  Write-Host Red' -ForegroundColor Red; Write-Host '  Write-Host Cyan on DarkGray' -ForegroundColor Cyan -BackgroundColor DarkGray"
echo.

echo [3] Progress bar redrawn with carriage return (log must contain only the final state)
for /l %%i in (0,20,100) do (
    set "bar="
    for /l %%j in (20,20,%%i) do set "bar=!bar!####"
    set "pad=!bar!....................."
    <nul set /p ".=  Progress: [!pad:~0,20!] %%i%%!CR!"
    ping -n 2 127.0.0.1 >nul
)
echo.
echo.

echo [4] Two-line status redrawn with cursor-up (ESC[2A)
for /l %%i in (1,1,3) do (
    echo   Task A: step %%i of 3   !ESC![K
    echo   Task B: step %%i of 3   !ESC![K
    if %%i lss 3 <nul set /p ".=!ESC![2A"
    ping -n 2 127.0.0.1 >nul
)
echo.

echo [5] A long line that wraps in the terminal window
echo   0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-0123456789-END
echo.

echo [6] Unicode (via PowerShell, UTF-8 output)
powershell -NoProfile -Command "[Console]::OutputEncoding=[Text.Encoding]::UTF8; '  h' + [char]0xE9 + 'llo w' + [char]0xF6 + 'rld ' + [char]0x2713 + ' ' + [char]0x65E5 + [char]0x672C + [char]0x8A9E"
echo.

echo [7] Tabs:	col8	col16	col24
echo.

echo [8] Keyboard input is forwarded: press Y or N (defaults to Y after 15 seconds)
choice /c YN /t 15 /d Y /m "  Did you see colours above"
echo   you chose %errorlevel% (1 = Y, 2 = N)
echo.

echo [9] Window title set with ESC]0;...BEL (must not appear in the log)
<nul set /p ".=!ESC!]0;logterminal title test!ESC!\"
echo   title changed (check the tab title)
echo.

echo [10] Legacy "color" command in a child cmd - runs LAST on purpose:
echo      "color" changes the attribute of EVERY cell on the screen, so it
echo      recolours all text above it (bright green), and "color 07" then turns
echo      everything grey. That is normal console behaviour, not a logging bug.
cmd /c "color 0A & echo   this line was printed after 'color 0A' (bright green on black) & color 07"
echo   back to normal colours (everything above is now grey too)
echo.

echo === done - exiting with code 7 ===
exit /b 7
