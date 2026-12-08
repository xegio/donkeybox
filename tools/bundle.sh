#!/usr/bin/env bash
# Builds dist/genesis.ps1: the Windows Stage 0 script with the whole kit embedded (base64 zip).
# Put dist/genesis.ps1 and your dkong.zip in the root of a blank stick. That's all Windows needs.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
git ls-files -z | grep -zv '^dist/' | xargs -0 zip -q -X "$tmp/kit.zip"
b64=$(base64 -w0 "$tmp/kit.zip")
mkdir -p dist
python3 -I - "$b64" <<'PY'
import sys
s = open('windows/genesis.ps1', encoding='utf-8').read()
assert s.count("'@@GENESIS_KIT@@'") == 1
open('dist/genesis.ps1', 'w', encoding='utf-8-sig', newline='\r\n').write(s.replace("'@@GENESIS_KIT@@'", "'" + sys.argv[1] + "'"))
PY
echo "dist/genesis.ps1 $(stat -c %s dist/genesis.ps1) bytes, kit $(stat -c %s "$tmp/kit.zip") bytes"
