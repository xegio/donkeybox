#!/usr/bin/env bash
# Genesis one-liner for Linux: builds a Genesis stick from any Ubuntu/Debian machine.
#   curl -fsSL https://raw.githubusercontent.com/xegio/genesis/main/install.sh | bash
set -euo pipefail
dir=$(mktemp -d)
echo "Fetching the Genesis kit..."
curl -fsSL https://github.com/xegio/genesis/archive/refs/heads/main.tar.gz | tar -xz -C "$dir" --strip-components=1
# Prompts must come from the keyboard, not from this pipe.
exec sudo -E bash "$dir/scripts/make-stick.sh" "$@" </dev/tty
