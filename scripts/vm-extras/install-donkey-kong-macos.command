#!/bin/bash
# DonkeyBox: Donkey Kong in one click on this Mac. Double-click it on the DonkeyBox Extras disc (DBXEXTRAS).
# Installs MAME with Homebrew (installs Homebrew first if needed: it asks for your Mac password),
# copies your dkong.zip from the disc, and puts a "Donkey Kong" app on the Desktop and in Applications.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
roms="$HOME/Library/Application Support/DonkeyBox/roms"
[[ -f $here/roms/dkong.zip ]] || { echo "No dkong.zip on the disc."; read -r -p "Press Return to close."; exit 1; }
brew=$(command -v brew || ls /usr/local/bin/brew /opt/homebrew/bin/brew 2>/dev/null | head -1)
if [[ -z $brew ]]; then
  echo "Installing Homebrew (official installer; it asks for your password)..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  brew=$(ls /usr/local/bin/brew /opt/homebrew/bin/brew 2>/dev/null | head -1)
fi
[[ -n $brew ]] || { echo "✗ No Homebrew."; read -r -p "Press Return to close."; exit 1; }
"$brew" list mame >/dev/null 2>&1 || "$brew" install mame
mame="$("$brew" --prefix)/bin/mame"
mkdir -p "$roms" && cp -f "$here/roms/dkong.zip" "$roms/"
app="/Applications/Donkey Kong.app"
osacompile -o "$app" -e "do shell script quoted form of \"$mame\" & \" dkong -skip_gameinfo -rompath \" & quoted form of \"$roms\" & \" > /dev/null 2>&1 &\""
ln -sfn "$app" "$HOME/Desktop/Donkey Kong"
# Check step: MAME must accept the ROM.
if "$mame" -rompath "$roms" -verifyroms dkong >/dev/null 2>&1 && [[ -d $app ]]; then
  echo "✓ Donkey Kong is on the Desktop and in Applications."
else echo "✗ MAME doesn't accept the ROM, or the app wasn't made: run this again."; fi
read -r -p "Press Return to close."
