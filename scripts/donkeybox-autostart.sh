#!/usr/bin/env bash
# Run by the autostart entry after login: finish DonkeyBox, keep the window open if it stops.
sudo /usr/local/sbin/donkeybox
echo
read -r -p "DonkeyBox stopped. Press Enter to close this window. "
