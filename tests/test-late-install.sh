#!/usr/bin/env bash
# shellcheck disable=SC2034  # rc is read inside the check strings
# First-login setup written by Ubuntu's installer (scripts/late-install.sh) and its undo at the end of DonkeyBox
# (p_cleanup puts Wayland back), on a made-up /target: X11 on, once only, and the login settings come back as they were.
#   bash tests/test-late-install.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/target/etc/gdm3" "$t/target/home/beast"
printf '#!/bin/sh\necho "chroot $*" >>"%s/chroot.log"\n' "$t" >"$t/bin/chroot"; chmod +x "$t/bin/chroot"   # no real chroot
late() { PATH=$t/bin:$PATH bash scripts/late-install.sh "$t/target" beast; }
undo() { eval "$(sed -n 's|^ *\(\[\[ -f /etc/gdm3/custom.conf \]\] && sed -i .*\)$|\1|p' scripts/donkeybox.sh | head -1 | sed "s|/etc/gdm3|$t/target/etc/gdm3|g")"; }
c=$t/target/etc/gdm3/custom.conf
# what the autoinstall's earlier late-command writes (donkeybox.sh: automatic login)
printf '[daemon]\nAutomaticLoginEnable=true\nAutomaticLogin=beast\n' >"$c"; cp "$c" "$t/before"
late; rc=$?
check "runs cleanly" '(( rc == 0 ))'
check "Welcome window marked done" '[[ $(cat "$t/target/home/beast/.config/gnome-initial-setup-done") == yes ]]'
check "Software Updater hidden at first login" 'grep -qx Hidden=true "$t/target/home/beast/.config/autostart/update-notifier.desktop"'
check "the user owns their .config" 'grep -q "chroot $t/target chown -R beast: /home/beast/.config" "$t/chroot.log"'
check "X11 while installing" '[[ $(grep -c "^WaylandEnable=false" "$c") == 1 ]]'
check "  automatic login kept" 'grep -qx AutomaticLogin=beast "$c"'
late; check "a second run adds nothing" '[[ $(grep -c "^WaylandEnable=false" "$c") == 1 && $(grep -c "^\[daemon\]" "$c") == 1 ]]'
undo; check "end of DonkeyBox: Wayland back, file as it was" 'cmp -s "$c" "$t/before"'
rm "$c"; late
check "no login settings file yet: made, with a [daemon] section" 'grep -qx "\[daemon\]" "$c" && grep -qx WaylandEnable=false "$c"'
undo; check "  undo leaves just the section" '[[ $(cat "$c") == "[daemon]" ]]'
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
