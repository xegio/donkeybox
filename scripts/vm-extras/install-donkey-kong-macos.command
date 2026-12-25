#!/bin/bash
# DonkeyBox: Donkey Kong in one click on this Mac. Double-click it on the DonkeyBox Extras disc (DBXEXTRAS).
# Apple Silicon: installs MAME with Homebrew (installs Homebrew first if needed: it asks for your Mac password).
# Intel (the DonkeyBox macOS VM is one): Homebrew's installer refuses Intel Macs now and has no Intel builds of
# most of MAME's parts, so it uses the Intel build from sdlmame.lngn.net (the macOS MAME builds that
# mamedev.org points to) plus SDL3 from libsdl.org, which goes in /Library/Frameworks (asks for your password).
# Then copies your dkong.zip from the disc and puts a "Donkey Kong" app on the Desktop and in Applications.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
sup="$HOME/Library/Application Support/DonkeyBox"
roms="$sup/roms"
fail() { echo "✗ $*"; read -r -p "Press Return to close."; exit 1; }
sha_is() { [[ $(shasum -a 256 "$1" | cut -d' ' -f1) == "$2" ]]; }   # macOS has shasum, not sha256sum
[[ -f $here/roms/dkong.zip ]] || fail "No dkong.zip on the disc."

if [[ $(uname -m) == x86_64 ]]; then
  mame="$sup/MAME/mame"
  if [[ ! -x $mame ]]; then
    # Pinned builds with their SHA256 (review M6). The MAME zip's MD5 matches the one sdlmame.lngn.net lists.
    tmp=$(mktemp -d)
    echo "Downloading MAME 0.286 for Intel Macs (about 125 MB)..."
    curl -fL --progress-bar -o "$tmp/mame.zip" https://sdlmame.lngn.net/stable/mame0286-x86.zip || fail "MAME download failed."
    sha_is "$tmp/mame.zip" 2da21818c9102de6420de227367d523ee66708f7116169ac20b60961ddcade20 || fail "MAME download is cut off or not the pinned file (SHA256)."
    ditto -xk "$tmp/mame.zip" "$tmp/x" || fail "MAME didn't unpack."
    mkdir -p "$sup" && rm -rf "$sup/MAME" && mv "$tmp"/x/mame*/ "$sup/MAME" || fail "Couldn't put MAME in $sup."
    rm -rf "$tmp"
  fi
  # MAME looks for SDL3 at /Library/Frameworks/SDL3.xcframework/macos-arm64_x86_64/SDL3.framework.
  if [[ ! -d /Library/Frameworks/SDL3.xcframework ]]; then
    dmg=https://github.com/libsdl-org/SDL/releases/download/release-3.4.22/SDL3-3.4.22.dmg
    tmp=$(mktemp -d)
    echo "Downloading ${dmg##*/} (about 30 MB)..."
    curl -fL --progress-bar -o "$tmp/sdl.dmg" "$dmg" || fail "SDL3 download failed."
    sha_is "$tmp/sdl.dmg" 9f5e89a9280b25ed82fc74f647d56fc75e5aac10da3e79851db43c9725365231 || fail "SDL3 download is cut off or not the pinned file (SHA256)."
    mnt=$(hdiutil attach -nobrowse -readonly "$tmp/sdl.dmg" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')
    [[ -n $mnt && -d $mnt/SDL3.xcframework ]] || { [[ -n $mnt ]] && hdiutil detach -quiet "$mnt"; fail "No SDL3.xcframework in ${dmg##*/}."; }
    echo "Putting SDL3 in /Library/Frameworks (your Mac password, if asked):"
    sudo mkdir -p /Library/Frameworks && sudo ditto "$mnt/SDL3.xcframework" /Library/Frameworks/SDL3.xcframework
    hdiutil detach -quiet "$mnt"; rm -rf "$tmp"
    [[ -d /Library/Frameworks/SDL3.xcframework ]] || fail "SDL3 wasn't installed."
  fi
else
  brew=$(command -v brew || ls /opt/homebrew/bin/brew /usr/local/bin/brew 2>/dev/null | head -1)
  if [[ -z $brew ]]; then
    echo "Installing Homebrew (official installer; it asks for your password)..."
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    brew=$(ls /opt/homebrew/bin/brew /usr/local/bin/brew 2>/dev/null | head -1)
  fi
  [[ -n $brew ]] || fail "No Homebrew."
  "$brew" list mame >/dev/null 2>&1 || "$brew" install mame
  mame="$("$brew" --prefix)/bin/mame"
fi

mkdir -p "$roms" && cp -f "$here/roms/dkong.zip" "$roms/"
app="/Applications/Donkey Kong.app"
# Start MAME in the DonkeyBox folder: it keeps its settings and high scores (cfg, nvram) next to where it starts,
# and an app's shell starts in /, where it can't write.
osacompile -o "$app" -e "do shell script \"cd \" & quoted form of \"$sup\" & \" && \" & quoted form of \"$mame\" & \" dkong -skip_gameinfo -rompath \" & quoted form of \"$roms\" & \" > /dev/null 2>&1 &\""
ln -sfn "$app" "$HOME/Desktop/Donkey Kong"
# Check step: MAME must start and accept the ROM.
if (cd "$sup" && "$mame" -rompath "$roms" -verifyroms dkong >/dev/null 2>&1) && [[ -d $app ]]; then
  echo "✓ Donkey Kong is on the Desktop and in Applications."
else echo "✗ MAME doesn't start or doesn't accept the ROM, or the app wasn't made: run this again."; fi
read -r -p "Press Return to close."
