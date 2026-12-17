#!/bin/bash
# DonkeyBox: install Claude Code and the Claude desktop app on this Mac. Double-click it in Finder
# (on the EXCHANGE disk) once Setup Assistant is done. Safe to run again: it only fixes what's missing.
set -uo pipefail
echo "DonkeyBox: installing Claude Code and the Claude desktop app"

# 1. Claude Code, official native installer (lands in ~/.local/bin, updates itself).
curl -fsSL https://claude.ai/install.sh | bash || echo "! Claude Code installer failed"

# 2. PATH for every new Terminal window (zsh is the macOS default; bash too if it's in use).
line='export PATH="$HOME/.local/bin:$PATH"'
for rc in "$HOME/.zprofile" "$HOME/.bash_profile"; do
  [[ $rc == *bash_profile && $SHELL != */bash ]] && continue
  grep -qsF '.local/bin' "$rc" || { printf '\n# Claude Code (DonkeyBox)\n%s\n' "$line" >>"$rc"; echo "Added ~/.local/bin to PATH in $rc"; }
done

# 3. Claude desktop app from Anthropic's download (skip with CLAUDE_DESKTOP=no).
if [[ ${CLAUDE_DESKTOP:-yes} == yes && ! -d /Applications/Claude.app ]]; then
  dmg=$(mktemp -d)/Claude.dmg
  if curl -fL --progress-bar -o "$dmg" 'https://claude.ai/claude-code/desktop-download?platform=mac'; then
    mnt=$(hdiutil attach -nobrowse -readonly "$dmg" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')
    if [[ -n $mnt && -d $mnt/Claude.app ]]; then
      ditto "$mnt/Claude.app" /Applications/Claude.app && echo "Claude.app copied to /Applications"
    else echo "! No Claude.app in the download"; fi
    [[ -n $mnt ]] && hdiutil detach -quiet "$mnt"
  else echo "! Claude desktop download failed"; fi
fi

# 4. Check step: a brand-new login shell must find claude.
ok=1
if v=$(env -i HOME="$HOME" USER="$USER" SHELL="${SHELL:-/bin/zsh}" "${SHELL:-/bin/zsh}" -lc 'claude --version' 2>/dev/null); then
  echo "✓ claude --version in a fresh shell: $v"
else echo "✗ claude not found in a fresh shell"; ok=0; fi
if [[ ${CLAUDE_DESKTOP:-yes} == yes ]]; then
  if [[ -d /Applications/Claude.app ]]; then echo "✓ Claude desktop app: /Applications/Claude.app"
  else echo "✗ Claude desktop app missing"; ok=0; fi
fi
(( ok )) && echo "All done. Open Claude from Applications and sign in." || echo "Something's missing: run this again."
read -r -p "Press Return to close."
