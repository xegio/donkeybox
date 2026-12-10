#!/usr/bin/env bash
# Runs from Ubuntu's installer (autoinstall late-commands) just before the first reboot.
#   late-install.sh TARGET USER
# Keeps the first login quiet (no Welcome window, no Software Updater) and on X11 while DonkeyBox works,
# because the all-in-one window holds Donkey Kong with X11 tools. p_cleanup puts Wayland back.
set -Eeuo pipefail
t=$1 user=$2
h=$t/home/$user
mkdir -p "$h/.config/autostart"
echo yes >"$h/.config/gnome-initial-setup-done"
printf '[Desktop Entry]\nType=Application\nName=Software Updater\nExec=update-notifier\nHidden=true\n' \
  >"$h/.config/autostart/update-notifier.desktop"
chroot "$t" chown -R "$user:" "/home/$user/.config"
c=$t/etc/gdm3/custom.conf
mkdir -p "${c%/*}"; touch "$c"
grep -q '^\[daemon\]' "$c" || echo '[daemon]' >>"$c"
grep -q '^# DonkeyBox: X11 while installing' "$c" \
  || sed -i '/^\[daemon\]/a # DonkeyBox: X11 while installing (removed at the end)\nWaylandEnable=false' "$c"
