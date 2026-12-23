#!/usr/bin/env python3
"""Embed src/LogTerminal.cs into src/logterminal.template.ps1 -> logterminal.ps1 (CRLF)."""
import hashlib, os, re, sys
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
cs = open(os.path.join(root, 'src', 'LogTerminal.cs'), encoding='utf-8').read().replace('\r\n', '\n')
if re.search(r"^'@", cs, re.M):
    sys.exit("LogTerminal.cs must not contain a line starting with '@ (here-string terminator)")
tpl = open(os.path.join(root, 'src', 'logterminal.template.ps1'), encoding='utf-8').read().replace('\r\n', '\n')
build_id = hashlib.sha1(cs.encode('utf-8')).hexdigest()[:12]
cs = cs.replace('__BUILD_ID__', build_id)
tpl = tpl.replace('__BUILD_ID__', build_id)
out = tpl.replace('__CSHARP__', cs.rstrip('\n'))
with open(os.path.join(root, 'logterminal.ps1'), 'w', encoding='utf-8', newline='\r\n') as f:
    f.write(out)
print('logterminal.ps1 written (%d lines)' % len(out.splitlines()))
