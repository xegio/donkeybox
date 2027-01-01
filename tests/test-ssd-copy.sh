#!/usr/bin/env bash
# shellcheck disable=SC2034  # rc is read inside the check strings
# "Copy from old drive" (scripts/ssd-copy): the launcher with lsblk/findmnt/sudo/mount stubbed (finds the old drive,
# reopens it read-only, passes the answers on), then ssd_copy.py with the REAL rsync on a made-up tree
# (copy, hard link kept, quick check passes, missing/shortened files caught, --check catches a changed byte). The rsync part is skipped where rsync is missing.
#   bash tests/test-ssd-copy.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
L=scripts/ssd-copy/ssd-copy
mkdir -p "$t/bin" "$t/home" "$t/old/Users/me/Downloads/claude_work/ssd_copy" "$t/mnt/Users/me/Downloads/claude_work/ssd_copy"
plan_rel=Users/me/Downloads/claude_work/ssd_copy/copy-plan.json
echo '{}' >"$t/old/$plan_rel"; echo '{}' >"$t/mnt/$plan_rel"
stub() { printf '#!/bin/bash\n%s\n' "$2" >"$t/bin/$1"; chmod +x "$t/bin/$1"; }
stub lsblk 'printf "/dev/sdz1 vfat \n/dev/sdz3 ntfs %s\n" "$LSBLK_MP"'
stub findmnt 'echo "$FINDMNT_OPTS"'
stub sudo 'echo "sudo $*" >>"$T/log"; [[ $1 == apt-get ]] && exit 1; exit 0'   # mount, umount, mkdir: only logged
stub udisksctl 'echo "udisksctl $*" >>"$T/log"'
stub python3 'echo "python3 $*" >>"$T/log"; exit "${PY_RC:-0}"'
stub rsync 'exit 0'
run() { local in=$1; shift; : >"$t/log"; PATH=$t/bin:$PATH T=$t HOME=$t/home DBX_OLD_MNT=$t/mnt bash "$L" "$@" 2>&1 <<<"$in"; }

# A: already mounted read-only (e.g. by hand): used as it is, defaults for every question.
out=$(LSBLK_MP=$t/old FINDMNT_OPTS=ro,relatime run $'\n\n\n'); rc=$?
check "read-only mount used as is" "grep -q -- '--src-root $t/old --plan $t/old/$plan_rel ' '$t/log'"
check "  default folder ~/claude_work, must-copy only, dashboard on this laptop only" \
  "grep -q -- '--dst-cw $t/home/claude_work --groups must --listen 127.0.0.1\$' '$t/log'"
check "  nothing mounted or unmounted" "! grep -q 'mount\|udisksctl' '$t/log'"
check "  ends cleanly, says done" '(( rc == 0 )) && [[ $out == *"Done: everything copied"* ]]'

# B: opened for writing by the file manager: closed, reopened read-only, answers passed on, unmounted at the end.
out=$(LSBLK_MP=$t/old FINDMNT_OPTS=rw,relatime run $'/data/cw\ny\ny\n'); rc=$?
check "writable mount closed first" "grep -q 'udisksctl unmount -b /dev/sdz3' '$t/log'"
check "  reopened read-only" "grep -q 'sudo mount -t ntfs3 -o ro,uid=[0-9]*,gid=[0-9]* /dev/sdz3 $t/mnt' '$t/log'"
check "  never mounted writable" "! grep 'mount' '$t/log' | grep -v -- '-o ro' | grep -q 'sudo mount'"
check "  answers passed on (folder, extras, phone)" \
  "grep -q -- '--src-root $t/mnt --plan $t/mnt/$plan_rel --dst-cw /data/cw --groups must,optional --listen 0.0.0.0' '$t/log'"
check "  unmounted at the end" "grep -q 'sudo umount $t/mnt' '$t/log'"

# C: the check found problems (exit 3) / stopped (130): said plainly.
out=$(LSBLK_MP=$t/old FINDMNT_OPTS=ro PY_RC=3 run $'\n\n\n'); rc=$?
check "check problems reported" '(( rc == 3 )) && [[ $out == *"the check found problems"* ]]'
out=$(LSBLK_MP=$t/old FINDMNT_OPTS=ro PY_RC=130 run $'\n\n\n'); rc=$?
check "stopped: click again to carry on" '(( rc == 130 )) && [[ $out == *"Click the icon again to carry on"* ]]'

# C2: practice runs: --rehearse passed on, rsync not needed, says so.
rm "$t/bin/rsync"; out=$(LSBLK_MP=$t/old FINDMNT_OPTS=ro run $'\n\n\n' --rehearse); rc=$?
check "rehearsal: --rehearse passed on" "grep -q 'ssd_copy.py --rehearse --src-root $t/old' '$t/log'"
check "  says nothing is written" '[[ $out == *"REHEARSAL: nothing is copied or written"* ]]'
check "  no rsync install attempted" "! grep -q apt-get '$t/log'"
stub rsync 'exit 0'

# D: no drive with a plan: no copy, a clear word.
rm "$t/old/$plan_rel" "$t/mnt/$plan_rel"
out=$(LSBLK_MP=$t/old FINDMNT_OPTS=ro run $'\n\n\n'); rc=$?
check "no plan found: stops, copies nothing" '(( rc == 1 )) && [[ $out == *"No old drive found"* ]] && ! grep -q python3 "$t/log"'

# E: the real thing: ssd_copy.py + real rsync on a made-up tree.
if ! command -v rsync >/dev/null || ! command -v python3 >/dev/null || [[ $(command -v rsync) == "$t/bin/"* ]]; then
  echo "SKIP real rsync copy (no rsync here)"
else
  s=$t/src; d=$t/dst
  mkdir -p "$s/Users/me/Downloads/claude_work/"{lib/ab,books,vector/_crash_backup_1} "$s/Users/me/.ssh"
  for i in $(seq 1 30); do head -c $((i * 1000)) /dev/urandom >"$s/Users/me/Downloads/claude_work/lib/ab/f$i.pdf"; done
  head -c 20000000 /dev/urandom >"$s/Users/me/Downloads/claude_work/vector/big.bin"
  echo old >"$s/Users/me/Downloads/claude_work/vector/_crash_backup_1/x"
  ln "$s/Users/me/Downloads/claude_work/lib/ab/f3.pdf" "$s/Users/me/Downloads/claude_work/books/Book.pdf"
  echo key >"$s/Users/me/.ssh/id"
  cat >"$t/plan.json" <<'JSON'
{"vars": {"SRC_HOME": "${SRC_ROOT}/Users/me", "SRC_CW": "${SRC_HOME}/Downloads/claude_work", "DST_CW": "~/cw", "DST_OLD": "~/old"},
 "log_dir": "${DST_CW}/_ssd_copy_logs",
 "jobs": [{"id": "cw", "title": "claude_work", "group": "must", "src": "${SRC_CW}", "dst": "${DST_CW}",
           "exclude": ["vector/_crash_backup_*"], "parts": [["lib", "Library"], ["vector", "Vector"]]},
          {"id": "ssh", "title": "ssh", "group": "must", "private": true, "src": "${SRC_HOME}/.ssh", "dst": "${DST_OLD}/.ssh"}]}
JSON
  py() { python3 -I scripts/ssd-copy/ssd_copy.py --plan "$t/plan.json" --src-root "$s" --dst-cw "$d/cw" --dst-old "$d/old" \
           --allow-rw-source --yes --no-window --exit-when-done --port 0 "$@" >"$t/py.log" 2>&1; }
  cw=Users/me/Downloads/claude_work
  py; rc=$?
  check "rsync copy: exit 0" '(( rc == 0 ))'
  check "  every file the same" 'diff -r "$s/$cw/lib" "$d/cw/lib" && cmp -s "$s/$cw/vector/big.bin" "$d/cw/vector/big.bin" && cmp -s "$s/Users/me/.ssh/id" "$d/old/.ssh/id"'
  check "  hard link kept" '[[ $(stat -c %i "$d/cw/lib/ab/f3.pdf") == $(stat -c %i "$d/cw/books/Book.pdf") ]]'
  check "  excluded backup left out" '[[ ! -e $d/cw/vector/_crash_backup_1 ]]'
  check "  private folder is private" '[[ $(stat -c %a "$d/old/.ssh/id") == 600 ]]'
  check "  check found 0 problems" 'grep -q " 0 problems" "$d"/cw/_ssd_copy_logs/check-*.txt'
  check "  source untouched" '[[ $(stat -c %h "$s/$cw/books/Book.pdf") == 2 ]] && [[ -e $s/$cw/vector/_crash_backup_1/x ]]'
  printf 'X' | dd of="$d/cw/vector/big.bin" bs=1 seek=5000000 conv=notrunc 2>/dev/null; rm "$d/cw/lib/ab/f7.pdf"
  check "  quick check by default: no SHA256SUMS" '! ls "$d"/cw/_ssd_copy_logs/SHA256SUMS-* 2>/dev/null'
  py --check-only; rc=$?
  check "quick check: missing file caught (exit 3)" '(( rc == 3 )) && grep -q "missing.*lib/ab/f7.pdf" "$(ls -t "$d"/cw/_ssd_copy_logs/check-*.txt | head -1)"'
  truncate -s -1 "$d/cw/lib/ab/f9.pdf"
  sleep 1; py --check-only; rc=$?
  check "  shortened file caught" 'grep -q "DIFFERENT size.*lib/ab/f9.pdf" "$(ls -t "$d"/cw/_ssd_copy_logs/check-*.txt | head -1)"'
  sleep 1; py --check-only --check; rc=$?
  check "full check (--check): changed byte caught too, SHA256SUMS written" '(( rc == 3 )) && grep -q "DIFFERENT content.*vector/big.bin" "$(ls -t "$d"/cw/_ssd_copy_logs/check-*.txt | head -1)" && ls "$d"/cw/_ssd_copy_logs/SHA256SUMS-* >/dev/null'
  sleep 1; py --checksum --check; rc=$?
  check "rerun with --checksum repairs all three" '(( rc == 0 )) && cmp -s "$s/$cw/vector/big.bin" "$d/cw/vector/big.bin" && [[ -f $d/cw/lib/ab/f7.pdf ]] && cmp -s "$s/$cw/lib/ab/f9.pdf" "$d/cw/lib/ab/f9.pdf"'
  (( fails )) && cat "$t/py.log"
fi
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
