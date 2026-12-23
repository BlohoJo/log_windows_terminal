#!/usr/bin/env bash
# Extracts the C# embedded in logterminal.ps1, compiles it with C# 5 language rules (mono mcs)
# together with the unit tests, and runs them.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="${TMPDIR:-/tmp}/logterminal-build"; mkdir -p "$tmp"
tr -d '\r' < logterminal.ps1 | awk '/^\$LogTerminalSource = @'"'"'$/{f=1;next} /^'"'"'@$/{f=0} f' > "$tmp/Embedded.cs"
if [ -f src/LogTerminal.cs ] && ! diff -q <(tr -d "\r" < src/LogTerminal.cs | grep -v "__BUILD_ID__\|BuildInfo.Id\|public const string Id") <(grep -v "public const string Id" "$tmp/Embedded.cs") >/dev/null; then
  echo "WARNING: src/LogTerminal.cs differs from the C# embedded in logterminal.ps1 (run src/build.py)"; fi
mcs -langversion:5 -warnaserror- -out:"$tmp/tests.exe" "$tmp/Embedded.cs" tests/EmulatorTests.cs
echo "compiled with -langversion:5"
mono "$tmp/tests.exe"
