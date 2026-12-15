#!/usr/bin/env bash
# Live session: started by the autostart entry the stick's cloud-init seed writes (stick/nocloud/user-data).
# Ubuntu's installer may already sit at its language page: leave it, DonkeyBox drives it later.
# A copy of DonkeyBox that is already running (lock in donkeybox.sh) makes this one quit quietly.
echo "DonkeyBox is starting (live session, from the stick)..."
sudo bash /cdrom/donkeybox/scripts/donkeybox.sh
rc=$?
# Carried on in the all-in-one window: nothing more to show here.
[[ $rc -eq 0 && -f /tmp/donkeybox-ui/active ]] && exit 0
echo
read -r -p "DonkeyBox stopped (exit $rc). Press Enter to close this window. "
