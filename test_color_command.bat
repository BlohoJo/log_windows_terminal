@echo off
rem test_color_command.bat - demonstrates what the legacy CMD "color" command does.
rem   .\logterminal.ps1 .\test_color_command.bat .\out\color.log -html
rem "color" does not set the colour for NEW text only: it rewrites the colour attribute of EVERY
rem cell currently on the screen. ConPTY then repaints the whole window in the new colour, so
rem everything still visible turns bright green, and "color 07" afterwards turns it all grey.
rem logterminal records what the screen shows, so lines that are still on screen at that moment
rem are logged in the new colour; lines that had already scrolled off keep their own colours.
rem This is normal console behaviour (a plain cmd window does exactly the same), not a logging bug.
for /f %%a in ('echo prompt $E^| cmd') do set "ESC=%%a"
echo === test_color_command.bat ===
echo   %ESC%[31mthis line is red%ESC%[0m  %ESC%[36mthis line is cyan%ESC%[0m  (watch them change in 3 seconds)
ping -n 4 127.0.0.1 >nul
cmd /c "color 0A & echo   after 'color 0A' - everything on screen is bright green now & ping -n 4 127.0.0.1 >nul"
cmd /c "color 07 & echo   after 'color 07' - everything on screen is grey now"
echo   %ESC%[33mnew text after the reset is coloured normally again%ESC%[0m
echo === done ===
