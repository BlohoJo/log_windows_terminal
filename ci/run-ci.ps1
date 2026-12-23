<#
  CI driver for logterminal.ps1 on a Windows runner. Called by .github/workflows/windows-test.yml:
      pwsh -File ci\run-ci.ps1 -Shell pwsh        (PowerShell 7)
      pwsh -File ci\run-ci.ps1 -Shell powershell  (Windows PowerShell 5.1)
  Runs test_colors.bat through logterminal.ps1 in a real pseudo console (stdout redirected to a file,
  keys typed automatically), prints everything that was produced and then checks the results.
#>
param([string]$Shell = 'pwsh')
$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force out | Out-Null
$exe = (Get-Command $Shell).Source
"runner: $([Environment]::OSVersion.VersionString)  shell: $exe"

# --- run ------------------------------------------------------------------------------------
$p = Start-Process -FilePath $exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', '.\logterminal.ps1',
        '.\test_colors.bat', '.\out\t.log', '-html', '-rtf', '-RawDump', '.\out\raw_child.bin', '-AutoKeys', 'N', '-AutoKeysWhen', 'Did you see colours above') `
        -RedirectStandardOutput out\host_stdout.bin -RedirectStandardError out\stderr.txt -PassThru -Wait -NoNewWindow
"logterminal exit code: $($p.ExitCode)"
$p.ExitCode | Set-Content out\exitcode.txt

# --- show -----------------------------------------------------------------------------------
Get-ChildItem out | Format-Table Name, Length | Out-String
function Esc([string]$s) { $s -replace "`e", '<ESC>' -replace "`r", '<CR>' -replace "`a", '<BEL>' }
"--- stderr ---"; Get-Content out\stderr.txt -Raw
"--- t.log ---"; Get-Content out\t.log -Raw
"--- raw bytes from the pseudo console (escaped) ---"
Esc ([Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes('out\raw_child.bin')))
"--- what logterminal wrote to its own stdout (escaped) ---"
Esc ([Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes('out\host_stdout.bin')))

# --- assert ---------------------------------------------------------------------------------
$fail = @()
if ($p.ExitCode -ne 7) { $fail += "exit code was $($p.ExitCode), expected 7" }
$log = Get-Content out\t.log -Raw
if (-not $log) { $fail += '.log is empty' } else {
  if ($log -match "`e") { $fail += 'ESC found in .log' }
  $lines = $log -split "`r?`n"
  if (($lines | Where-Object { $_ -match 'Progress:' }).Count -ne 1) { $fail += 'progress line not exactly once' }
  if ($log -notmatch 'Progress: \[####################\] 100%') { $fail += 'progress final state missing' }
  if (($lines | Where-Object { $_ -match 'Task A:' }).Count -ne 1) { $fail += 'Task A not exactly once' }
  if ($log -match 'logterminal title test') { $fail += 'OSC title leaked into .log' }
  if ($log -notmatch 'h\u00e9llo w\u00f6rld') { $fail += 'unicode text missing' }
  if ($log -notmatch 'you chose 2') { $fail += "auto-typed 'N' did not reach the child (expected 'you chose 2')" }
}
$html = Get-Content out\t.html -Raw
if ($html -notmatch 'color:#C50F1F') { $fail += 'red ANSI colour missing from html' }
if ($html -notmatch 'background:#0037DA') { $fail += 'blue ANSI background missing from html' }
if ($html -notmatch 'color:#FF69B4') { $fail += 'truecolor pink missing from html' }
if ($html -notmatch 'color:#16C60C') { $fail += 'Write-Host Green (legacy attribute, bright green) missing from html' }
if ($html -notmatch '</html>') { $fail += 'html footer missing' }
$rtf = Get-Content out\t.rtf -Raw
if ($rtf -notmatch '\\cf\d+') { $fail += 'rtf has no colour codes' }
if (-not $rtf.TrimEnd().EndsWith('}')) { $fail += 'rtf not closed' }
if ($fail.Count) { $fail | ForEach-Object { Write-Host "::error::$_" }; exit 1 }
"all assertions passed"
exit 0
