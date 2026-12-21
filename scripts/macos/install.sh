#!/bin/bash
# DonkeyBox, in macOS Recovery: install macOS onto "Macintosh HD" from the full installer next to this script (no network).
# Lives on the stick's DBXMACINST partition (the Mac VM reads it straight from the stick, read-only).
set -e
T="/Volumes/Macintosh HD"; [[ -d $T ]] || { echo "Erase the big disk as APFS \"Macintosh HD\" in Disk Utility first."; exit 1; }
# The package's postinstall writes to "<target>Applications" with no slash in between (seen in run 24:
# "/Volumes/Macintosh HDApplications", on the small Recovery disk, which filled up). Point that name at the real folder.
mkdir -p "$T/Applications"; rm -rf "${T}Applications"; ln -s "$T/Applications" "${T}Applications"
# Copy the package to the big disk first. Its postinstall copies all 17 GB by itself when it runs from another disk, and
# Apple's installer stops that script after 5 minutes ("error occurred while running scripts", seen Dec 21 at ~60 MB/s).
# On the same disk it only links the file, and our own copy has no time limit.
pkg=$(ls "$(dirname "$0")"/InstallAssistant*.pkg | head -1); big="$T/$(basename "$pkg")"
echo "Copying the installer onto Macintosh HD (17 GB, several minutes)..."
rm -rf "$T/Applications/Install macOS"*.app
cp "$pkg" "$big"
[[ $(stat -f %z "$pkg") == "$(stat -f %z "$big")" ]] || { echo "The copy is incomplete. Run this again."; exit 1; }
echo "Unpacking the installer..."
installer -pkg "$big" -target "$T"
rm -f "$big"
app=$(ls -d "$T/Applications/Install macOS"*.app | head -1)
echo "Starting $(basename "$app"): the VM restarts by itself when it's ready."
"$app/Contents/Resources/startosinstall" --agreetolicense --volume "$T"
