#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # the checks are eval'd strings, read after each run
# Runs scripts/macos/install.sh on Linux against a temp folder, with macOS's stat/installer/startosinstall stubbed.
# Checks: missing package, the copy + meter, a short copy, and the hand-off to startosinstall.  bash tests/test-macos-install.sh
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd); fails=0
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/stick" "$t/Macintosh HD"
cp "$repo/scripts/macos/install.sh" "$t/stick/install.sh"
cat >"$t/bin/stat" <<'S'
#!/usr/bin/env bash
# macOS: stat -f %z FILE  -> size in bytes
[[ $1 == -f && $2 == %z ]] || exit 2; exec /usr/bin/stat -c %s "$3"
S
cat >"$t/bin/installer" <<'S'
#!/usr/bin/env bash
# installer -pkg PKG -target T: unpack a stand-in app, remember what it was given
echo "$2" >"$4/.installer-pkg"; mkdir -p "$4/Applications/Install macOS Tahoe.app/Contents/Resources"
printf '#!/usr/bin/env bash\necho "startosinstall $*" >"%s/.started"\n' "$4" >"$4/Applications/Install macOS Tahoe.app/Contents/Resources/startosinstall"
chmod +x "$4/Applications/Install macOS Tahoe.app/Contents/Resources/startosinstall"
S
chmod +x "$t/bin/"*
run() { PATH="$t/bin:$PATH" DONKEYBOX_MAC_TARGET="$t/Macintosh HD" bash "$t/stick/install.sh" 2>&1; }
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }

out=$(run || true)
check "no package: says so and stops" '[[ $out == *"No InstallAssistant"* && ! -e "$t/Macintosh HD/.started" ]]'

head -c 3000000 /dev/urandom >"$t/stick/InstallAssistant-26.7.4-25H.pkg"
out=$(run)
check "copies, unpacks the copy on Macintosh HD, starts the install" \
  '[[ $(cat "$t/Macintosh HD/.installer-pkg") == "$t/Macintosh HD/InstallAssistant-26.7.4-25H.pkg" && -f "$t/Macintosh HD/.started" ]]'
check "meter reaches 100%" '[[ $out == *"100%"* ]]'
check "the 17 GB copy is removed after unpacking" '[[ ! -e "$t/Macintosh HD/InstallAssistant-26.7.4-25H.pkg" ]]'
check "the Applications name trick is in place" '[[ -L "$t/Macintosh HDApplications" ]]'
rm -f "$t/Macintosh HDApplications"

printf '#!/usr/bin/env bash\nhead -c 100 "$1" >"$2"\n' >"$t/bin/cp"; chmod +x "$t/bin/cp"; rm -f "$t/Macintosh HD/.started"
out=$(run || true)
check "a short copy stops before unpacking" '[[ $out == *"incomplete"* && ! -e "$t/Macintosh HD/.started" ]]'
rm -f "$t/Macintosh HDApplications"
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
