#!/usr/bin/env bash
# Builds dist/donkeybox.ps1: the Windows Stage 0 script with the whole kit embedded (base64 zip).
# Put dist/donkeybox.ps1 and your dkong.zip in the root of a blank stick. That's all Windows needs.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
git ls-files -z -co --exclude-standard | grep -zvE '^(dist|docs/media)/' | xargs -0 zip -q -X "$tmp/kit.zip"
base64 -w0 "$tmp/kit.zip" >"$tmp/kit.b64"   # a file, not an argument: the kit outgrew the argument limit
mkdir -p dist
python3 -I - "$tmp/kit.b64" <<'PY'
import sys
b64 = open(sys.argv[1]).read().strip()
s = open('windows/donkeybox.ps1', encoding='utf-8').read()
assert s.count("'@@DONKEYBOX_KIT@@'") == 1
open('dist/donkeybox.ps1', 'w', encoding='ascii', newline='\r\n').write(s.replace("'@@DONKEYBOX_KIT@@'", "'" + b64 + "'"))
PY
echo "dist/donkeybox.ps1 $(stat -c %s dist/donkeybox.ps1) bytes, kit $(stat -c %s "$tmp/kit.zip") bytes"
