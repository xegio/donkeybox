#!/bin/bash
# DonkeyBox, in macOS Recovery: install macOS onto "Macintosh HD" from the full installer next to this script (no network).
# Lives on the stick's DBXMACINST partition (the Mac VM reads it straight from the stick, read-only).
set -e
T="/Volumes/Macintosh HD"; [[ -d $T ]] || { echo "Erase the big disk as APFS \"Macintosh HD\" in Disk Utility first."; exit 1; }
# The package's postinstall writes to "<target>Applications" with no slash in between (seen in run 24:
# "/Volumes/Macintosh HDApplications", on the small Recovery disk, which filled up). Point that name at the real folder.
mkdir -p "$T/Applications"; rm -rf "${T}Applications"; ln -s "$T/Applications" "${T}Applications"
echo "Unpacking the installer onto Macintosh HD (several minutes)..."
pkg=$(ls "$(dirname "$0")"/InstallAssistant*.pkg | head -1)
installer -pkg "$pkg" -target "$T"
app=$(ls -d "$T/Applications/Install macOS"*.app | head -1)
echo "Starting $(basename "$app"): the VM restarts by itself when it's ready."
"$app/Contents/Resources/startosinstall" --agreetolicense --volume "$T"
