#!/usr/bin/env bash
# Run by the autostart entry after login: finish DonkeyBox, keep the window open if it stops.
sudo /usr/local/sbin/donkeybox
# Carried on in the all-in-one window: nothing more to show here.
[[ $? -eq 0 && -f /tmp/donkeybox-ui/active ]] && exit 0
echo
read -r -p "DonkeyBox stopped. Press Enter to close this window. "
