#!/bin/bash
# DonkeyBox, in macOS Recovery: install macOS onto "Macintosh HD" from the full installer next to this script (no network).
# Lives on the stick's DBXMACINST partition (the Mac VM reads it straight from the stick, read-only).
# Recovery's bash is 3.2: no ${x,,}, no mapfile, no associative arrays here.
set -e
T="${DONKEYBOX_MAC_TARGET:-/Volumes/Macintosh HD}"; [[ -d $T ]] || { echo "Erase the big disk as APFS \"Macintosh HD\" in Disk Utility first."; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)
pkgs=("$here"/InstallAssistant*.pkg)
[[ -f ${pkgs[0]} ]] || { echo "No InstallAssistant*.pkg next to this script ($here): rebuild the stick's payload."; exit 1; }
pkg=${pkgs[0]}
# The package's postinstall writes to "<target>Applications" with no slash in between (seen in run 24:
# "/Volumes/Macintosh HDApplications", on the small Recovery disk, which filled up). Point that name at the real folder.
mkdir -p "$T/Applications"; rm -rf "${T}Applications"; ln -s "$T/Applications" "${T}Applications"
# Copy the package to the big disk first. Its postinstall copies all 17 GB by itself when it runs from another disk, and
# Apple's installer stops that script after 5 minutes ("error occurred while running scripts", seen Dec 21 at ~60 MB/s).
# On the same disk it only links the file, and our own copy has no time limit.
big="$T/$(basename "$pkg")"; size=$(stat -f %z "$pkg")
echo "Copying the installer onto Macintosh HD ($(( size / 1073741824 )) GB, several minutes)..."
rm -rf "$T/Applications/Install macOS"*.app
cp "$pkg" "$big" & cpid=$!
while kill -0 "$cpid" 2>/dev/null; do   # girder meter: [=======O--------]  42%  7.1 / 17.0 GB
  have=$(stat -f %z "$big" 2>/dev/null || echo 0); pct=$(( size > 0 ? have * 100 / size : 0 )); f=$(( pct * 30 / 100 ))
  bar=$(printf '%*s' "$f" '' | tr ' ' '='); [[ $f -gt 0 ]] && bar="${bar%?}O"; bar="$bar$(printf '%*s' $(( 30 - f )) '' | tr ' ' '-')"
  printf '\r  [%s] %3d%%  %d.%d / %d.%d GB ' "$bar" "$pct" $(( have / 1073741824 )) $(( have % 1073741824 * 10 / 1073741824 )) \
    $(( size / 1073741824 )) $(( size % 1073741824 * 10 / 1073741824 ))
  sleep 2
done
wait "$cpid" || { echo; echo "The copy failed. Run this again."; exit 1; }
echo
[[ $(stat -f %z "$big") == "$size" ]] || { echo "The copy is incomplete. Run this again."; exit 1; }
echo "Unpacking the installer..."
installer -pkg "$big" -target "$T"
rm -f "$big"
apps=("$T/Applications/Install macOS"*.app)
[[ -d ${apps[0]} ]] || { echo "The installer didn't unpack an \"Install macOS\" app. Run this again."; exit 1; }
app=${apps[0]}
echo "Starting $(basename "$app"): the VM restarts by itself when it's ready."
"$app/Contents/Resources/startosinstall" --agreetolicense --volume "$T"
