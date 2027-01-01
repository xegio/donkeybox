#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # variables read by the functions under test; stubs are called indirectly
# The rehearsal (gap analysis item 1): onto a USB drive only, never an internal disk; the firmware's boot list put
# back as found (scripts/boot/donkeybox-bootlist, with a stand-in efibootmgr); Secure Boot's service never puts
# itself first during a rehearsal. No disk, no root.
#   bash tests/test-rehearsal.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fn() { sed -n "/^$1() {/,/^}/p" scripts/donkeybox.sh; }

# A stand-in efibootmgr: the boot list lives in $T/nvram (BootOrder line + one line per entry)
mkdir -p "$T/bin"
cat >"$T/bin/efibootmgr" <<'STUB'
#!/usr/bin/env bash
f=$EFI_STATE; q=""; b=""
while (($#)); do
  case $1 in
    -q) ;; -v) ;;
    -b) b=$2; shift ;;
    -B) sed -i "/^Boot$b[* ]/d" "$f"; o=$(sed -n 's/^BootOrder: //p' "$f" | tr ',' '\n' | grep -vix "$b" | paste -sd,); sed -i "s/^BootOrder: .*/BootOrder: $o/" "$f" ;;
    -o) sed -i "s/^BootOrder: .*/BootOrder: $2/" "$f"; shift ;;
    -N) sed -i '/^BootNext/d' "$f" ;;
  esac; shift
done
cat "$f"
STUB
chmod +x "$T/bin/efibootmgr"; export PATH=$T/bin:$PATH EFI_STATE=$T/nvram
printf 'BootCurrent: 0001\nBootOrder: 0001,0000,2001\nBoot0000* Windows Boot Manager\nBoot0001* Lenovo NVMe\nBoot2001* EFI USB Device\n' >"$T/nvram"
bash scripts/boot/donkeybox-bootlist save "$T/before"
# what a rehearsal install does: Ubuntu's and DonkeyBox's entries, put first, and a one-time BootNext
printf 'Boot0003* ubuntu\nBoot0004* DonkeyBox\nBootNext: 0004\n' >>"$T/nvram"; sed -i 's/^BootOrder: .*/BootOrder: 0004,0003,0001,0000,2001/' "$T/nvram"
out=$(bash scripts/boot/donkeybox-bootlist restore "$T/before")
check "restore: the order as found first, new entries at the end" 'grep -qx "BootOrder: 0001,0000,2001,0003,0004" "$T/nvram"'
check "  new entries kept (F12 can still start the USB drive)" 'grep -q "^Boot0004\* DonkeyBox" "$T/nvram"'
check "  BootNext cleared" '! grep -q BootNext "$T/nvram"'
out=$(bash scripts/boot/donkeybox-bootlist restore "$T/before" --drop-new)
check "restore --drop-new: exactly the list as found" \
  '[[ $(grep -c "^Boot[0-9]" "$T/nvram") == 3 ]] && grep -qx "BootOrder: 0001,0000,2001" "$T/nvram" && [[ $out == *"deleted Boot0003"* ]]'
check "  entries from before are never deleted" 'grep -q "Windows Boot Manager" "$T/nvram" && grep -q "Lenovo NVMe" "$T/nvram"'
sed -i '/^Boot2001/d' "$T/nvram"; bash scripts/boot/donkeybox-bootlist restore "$T/before" >/dev/null
check "  an entry the firmware dropped is left out of the order" 'grep -qx "BootOrder: 0001,0000" "$T/nvram"'

# pick_disk: a rehearsal never takes an internal disk
eval "$(fn rehearsal; fn usb_guess; fn pick_disk)"
die() { echo "DIE: $*"; exit 1; }; info() { :; }; warn() { echo "WARN: $*"; }; ok() { :; }; tm() { return 1; }
_waiting() { :; }; _resumed() { :; }; human() { echo "$1"; }; plan_sizes() { :; }; boot_dev() { echo sdz; }
disk_guess() { echo /dev/nvme0n1; }
lsblk() { # a laptop: internal NVMe, the stick (sdz) and a USB enclosure (sda)
  case "$*" in
    "-dnbpo NAME,SIZE,TYPE,TRAN") printf '/dev/nvme0n1 4000787030016 disk nvme\n/dev/sdz 256000000000 disk usb\n/dev/sda 4000787030016 disk usb\n' ;;
    "-dno TRAN /dev/sda") echo usb ;; "-dno TRAN /dev/nvme0n1") echo nvme ;;
    "-bdno SIZE "*) echo 4000787030016 ;; *) : ;;
  esac
}
MIN_DISK_GIB=400 TARGET_SERIAL="" SIZE_SCREEN=no
mkdisk() { :; }
blk() { [[ $1 == /dev/sda || $1 == /dev/nvme0n1 ]]; }
pick() { ( REHEARSAL=$1; eval "$(fn pick_disk | sed 's/\[\[ -b \$d \]\]/blk "$d"/')"; pick_disk <<<"$2"; echo "TARGET=$TARGET" ) 2>&1; }
out=$(pick yes ""); check "rehearsal: the USB drive is the guess, not the internal NVMe" '[[ $out == *"TARGET=/dev/sda"* ]]'
out=$(pick yes /dev/nvme0n1); check "rehearsal: the internal NVMe typed in is refused, nothing changed" '[[ $out == *"not a USB drive"*"Nothing was changed"* && $out != *TARGET=* ]]'
out=$(pick no ""); check "real install: the internal NVMe is the guess" '[[ $out == *"TARGET=/dev/nvme0n1"* ]]'
lsblk() { case "$*" in "-dnbpo NAME,SIZE,TYPE,TRAN") printf '/dev/nvme0n1 4000787030016 disk nvme\n/dev/sdz 256000000000 disk usb\n' ;; *) : ;; esac; }
out=$(pick yes ""); check "rehearsal with no USB drive besides the stick: stops" '[[ $out == *"no USB drive found"* ]]'

check "--rehearsal is a command-line switch, remembered across reboots" 'grep -q -- "--rehearsal) REHEARSAL=yes; CLI_CONF+=" scripts/donkeybox.sh'
check "the boot list is saved before partitioning" 'grep -q "rehearsal && bootlist_save /tmp/donkeybox-bootlist.before" scripts/donkeybox.sh'
check "the boot list is put back before the last step" 'fn installed_main | grep -q "rehearsal && phase bootlist"'
check "Secure Boot service: no reordering during a rehearsal" 'grep -q "Rehearsal: boot entry" scripts/boot/donkeybox-secureboot'
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
