<#
  CI driver for logterminal.ps1 on a Windows runner. Called by .github/workflows/windows-test.yml:
      pwsh -File ci\run-ci.ps1 -Shell pwsh        (PowerShell 7)
      pwsh -File ci\run-ci.ps1 -Shell powershell  (Windows PowerShell 5.1)
  Runs test_colors.bat through logterminal.ps1 in a real pseudo console (stdout redirected to a file,
  keys typed automatically), prints everything that was produced and then checks the results.

  NOTE: Start-Process -ArgumentList joins the elements with spaces and does NOT quote them, so every
  element below must be free of spaces (or carry its own embedded quotes). The -AutoKeysWhen regex is
  therefore written without spaces.
#>
param([string]$Shell = 'pwsh')
$ErrorActionPreference = 'Continue'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $repoRoot                                 # repo root, independent of the caller's cwd
New-Item -ItemType Directory -Force out | Out-Null
Remove-Item out\* -Force -ErrorAction SilentlyContinue

$exeCmd = Get-Command $Shell -ErrorAction SilentlyContinue
if (-not $exeCmd) { Write-Host "::error::shell '$Shell' not found on this runner"; exit 1 }
$exe = $exeCmd.Source
"runner: $([Environment]::OSVersion.VersionString)  shell: $exe"
"shell version: $(& $exe -NoProfile -Command '$PSVersionTable.PSVersion.ToString()')"

# --- run ------------------------------------------------------------------------------------
# The prompt printed by test_colors.bat is "  Did you see colours above [Y,N]?" (CMD "choice").
# '\[Y,N\]\?' has no spaces (see NOTE above) and survives line wrapping of the prompt text.
$promptRegex = '\[Y,N\]\?'
$argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', '.\logterminal.ps1',
             '.\test_colors.bat', '.\out\t.log', '-html', '-rtf', '-Verbose',
             '-RawDump', '.\out\raw_child.bin',
             '-AutoKeys', 'N', '-AutoKeysWhen', $promptRegex)
foreach ($a in $argList) { if ($a -match '\s') { Write-Host "::error::argument '$a' contains whitespace and would be split by Start-Process"; exit 1 } }
"command: $exe $($argList -join ' ')"

$exitCode = -1
try {
    $p = Start-Process -FilePath $exe -ArgumentList $argList -WorkingDirectory $repoRoot `
            -RedirectStandardOutput out\host_stdout.bin -RedirectStandardError out\stderr.txt `
            -PassThru -Wait -NoNewWindow
    $exitCode = $p.ExitCode
}
catch { Write-Host "::error::Start-Process failed: $($_.Exception.Message)" }
"logterminal exit code: $exitCode"
$exitCode | Set-Content out\exitcode.txt

# --- show -----------------------------------------------------------------------------------
Get-ChildItem out | Format-Table Name, Length | Out-String
function Esc([string]$s) { if ($null -eq $s) { return '' }; $s -replace "`e", '<ESC>' -replace "`r", '<CR>' -replace "`a", '<BEL>' }
function ReadText([string]$path) { if (Test-Path -LiteralPath $path) { [string](Get-Content -LiteralPath $path -Raw -Encoding UTF8) } else { $null } }
function ReadRaw([string]$path)  { if (Test-Path -LiteralPath $path) { [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $path))) } else { "(missing: $path)" } }

"--- stderr ---";  ReadRaw 'out\stderr.txt'
"--- t.log ---";   ReadRaw 'out\t.log'
"--- raw bytes from the pseudo console (escaped) ---";       Esc (ReadRaw 'out\raw_child.bin')
"--- what logterminal wrote to its own stdout (escaped) ---"; Esc (ReadRaw 'out\host_stdout.bin')

# --- assert ---------------------------------------------------------------------------------
$fail = @()
if ($exitCode -ne 7) { $fail += "exit code was $exitCode, expected 7 (test_colors.bat ends with 'exit /b 7')" }

$log = ReadText 'out\t.log'
if ($null -eq $log)   { $fail += 'out\t.log was not created' }
elseif (-not $log)    { $fail += 'out\t.log is empty' }
else {
    if ($log -match "`e") { $fail += 'ESC character found in .log' }
    $lines = $log -split "`r?`n"
    $progress = @($lines | Where-Object { $_ -match 'Progress:' })
    if ($progress.Count -ne 1) { $fail += "progress line appears $($progress.Count) times, expected exactly once" }
    if ($log -notmatch 'Progress: \[####################\] 100%') { $fail += 'progress bar final state (100%) missing' }
    $taskA = @($lines | Where-Object { $_ -match 'Task A:' })
    if ($taskA.Count -ne 1) { $fail += "'Task A' appears $($taskA.Count) times, expected exactly once" }
    if ($log -match 'logterminal title test') { $fail += 'OSC window title leaked into .log' }
    if ($log -notmatch "h$([char]0xE9)llo w$([char]0xF6)rld") { $fail += 'unicode text (héllo wörld) missing' }
    if ($log -notmatch 'you chose 2') {
        $hostOut = ReadRaw 'out\host_stdout.bin'
        if ($hostOut -notmatch 'AutoKeys sent') { $fail += "-AutoKeysWhen '$promptRegex' never matched the screen, so 'N' was never typed" }
        else { $fail += "auto-typed 'N' was sent ($(([regex]'AutoKeys sent[^\r\n]*').Match($hostOut).Value)) but did not reach the child (expected 'you chose 2')" }
    }
    if ($log -notmatch '=== done - exiting with code 7 ===') { $fail += 'final line of test_colors.bat missing from .log' }
}

$html = ReadText 'out\t.html'
if ($null -eq $html) { $fail += 'out\t.html was not created' }
else {
    # HtmlSink writes style="color:#RRGGBB;background:#RRGGBB;" using the Campbell palette (src/LogTerminal.cs, Palette)
    if ($html -notmatch 'color:#C50F1F')      { $fail += 'red ANSI colour (ESC[31m -> #C50F1F) missing from html' }
    if ($html -notmatch 'background:#0037DA') { $fail += 'blue ANSI background (ESC[44m -> #0037DA) missing from html' }
    if ($html -notmatch 'color:#FF69B4')      { $fail += 'truecolor pink (38;2;255;105;180) missing from html' }
    if ($html -notmatch 'color:#16C60C')      { $fail += 'Write-Host -ForegroundColor Green (bright green #16C60C) missing from html' }
    if ($html -notmatch '</html>')            { $fail += 'html footer missing (file not closed)' }
}

$rtf = ReadText 'out\t.rtf'
if ($null -eq $rtf) { $fail += 'out\t.rtf was not created' }
else {
    if ($rtf -notmatch '\\cf\d+')              { $fail += 'rtf has no colour codes' }
    if (-not $rtf.TrimEnd().EndsWith('}'))     { $fail += 'rtf not closed (missing final })' }
}

if ($fail.Count) {
    $fail | ForEach-Object { Write-Host "::error::$_" }
    exit 1
}
"all assertions passed"
exit 0
