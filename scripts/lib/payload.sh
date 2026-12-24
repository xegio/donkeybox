# shellcheck shell=bash
# Ready-to-go stick: every download lives on the stick's big exFAT partition (label DBXPAYLOAD, built by
# tools/payload.py from Windows or Linux), so the install needs no network at all.
#   live session:     payload_find -> payload_check (before ANY wipe) -> payload_apt -> ... -> payload_stage (onto staging)
#   installed Ubuntu: payload_find staged uses the copy on staging (the stick may be gone after the reboot)
PAYLOAD=""            # where the payload is (read-only mount of the stick, or the copy on staging)
OFFLINE=no            # yes: everything comes from the payload, nothing is downloaded
PAYLOAD_MNT=/mnt/donkeybox-payload

payload_find() { # payload_find [staged]: staged = installed Ubuntu, where the finished copy on staging comes first
  [[ ${PAYLOAD_MODE:-auto} == off ]] && return 0
  local dev; dev=$(blkid -L DBXPAYLOAD 2>/dev/null || true)
  # Installed Ubuntu: a stick left in after the reboot must not win over the staged copy, or pulling it out later
  # breaks the next apt step (review M7). The macOS step finds the stick's DBXMACINST partition by itself.
  [[ ${1:-} == staged && -f ${STAGING:-/nonexistent}/payload/.staged ]] && dev=""
  if [[ -n $dev ]]; then
    mkdir -p "$PAYLOAD_MNT"
    mountpoint -q "$PAYLOAD_MNT" || mount -o ro "$dev" "$PAYLOAD_MNT" 2>>"$LOG_FILE" || { warn "Couldn't mount the payload partition ($dev)."; return 0; }
    PAYLOAD=$PAYLOAD_MNT
  elif [[ -f ${STAGING:-/nonexistent}/payload/SHA256SUMS ]]; then
    PAYLOAD=$STAGING/payload
  fi
  if [[ -n $PAYLOAD ]]; then OFFLINE=yes; ok "Payload found ($PAYLOAD): installing offline, nothing gets downloaded"; fi
  return 0
}
pl() { echo "$PAYLOAD/$1"; }   # path inside the payload
pl_glob() { local f; for f in "$PAYLOAD"/$1; do [[ -f $f ]] && { echo "$f"; return 0; }; done; return 1; }

# Everything checked BEFORE the target disk is touched: a missing or damaged file stops here, nothing is wiped.
payload_check() {
  [[ $OFFLINE == yes ]] || return 0
  [[ -f $(pl SHA256SUMS) ]] || die "The payload has no SHA256SUMS. Rebuild it (donkeybox.ps1 -Refresh). Nothing was changed."
  if tm; then   # test runs boot a fake stick: an image file on the host PC, nothing a real USB stick could mangle
    info "Test run (fake stick image): payload checksums skipped"
  else          # a real USB stick can mangle big files: check once, and ask before carrying on with a bad one
    local total; total=$(awk '{print substr($0, 67)}' "$(pl SHA256SUMS)" | (cd "$PAYLOAD" && xargs -d '\n' stat -c %s 2>/dev/null || true) | awk '{s+=$1} END{print s+0}')
    info "Checking every payload file against SHA256SUMS ($(human "$total")) before anything is wiped"
    : >/tmp/donkeybox-payload-check.txt
    run_metered_ok "Payload checksums" "$total" "awk '/^rchar/{print \$2}' /proc/\$(pgrep -n -x sha256sum)/io" -- \
      bash -c "cd '$PAYLOAD' && sha256sum --quiet --strict -c SHA256SUMS >/tmp/donkeybox-payload-check.txt 2>&1" \
      || payload_recheck \
      || { sed 's/^/    /' /tmp/donkeybox-payload-check.txt | head -20
           ask_yes "Payload checksum FAILED (list above). Nothing is wiped yet. Continue anyway?" n ||
             die "Payload checksum FAILED (list above). Nothing was wiped. Rebuild or refresh the payload (donkeybox.ps1 -Refresh)."
           warn "Checksum mismatch above kept: carrying on (your call)"
           local bad=1; }
    [[ -n ${bad:-} ]] || ok "Payload checksums: all $(wc -l <"$(pl SHA256SUMS)") files MATCH"
  fi
  payload_check_macinst
  # The offline apt repo must trace back to Ubuntu's and Anthropic's signatures.
  # Goes by the checker's exit code only (review N1): 0 good, 3 only a signature doesn't verify, anything else stops.
  local vrc=0
  python3 -I "$REPO/scripts/payload-verify.py" "$PAYLOAD" "$CLAUDE_FPR" >/tmp/donkeybox-apt-check.txt 2>&1 || vrc=$?
  cat /tmp/donkeybox-apt-check.txt >>"$LOG_FILE"
  if ((vrc == 0)); then
    ok "$(tail -n 1 /tmp/donkeybox-apt-check.txt | cut -d' ' -f2-)"
  else
    # grep -m stops by itself (no pipe closed under it), and || true: showing the lines never decides anything.
    { grep -m 10 '^FAIL' /tmp/donkeybox-apt-check.txt || tail -n 5 /tmp/donkeybox-apt-check.txt; } >/tmp/donkeybox-apt-shown.txt || true
    sed 's/^/    /' /tmp/donkeybox-apt-shown.txt
    # Only a signature that doesn't verify may be waved through (review M12): a key that expired or was replaced while
    # the stick sat in a drawer, or a wrong clock, fails here although nothing was changed. A hash that doesn't match never is.
    if ((vrc == 3)); then
      warn "This machine's clock says $(date -u '+%Y-%m-%d %H:%M UTC'). A wrong clock or a key that expired since the stick was built gives exactly this."
      ask_yes "The apt repo's signature doesn't verify (above). Nothing is wiped yet. Continue anyway?" n ||
        die "The payload's apt repo signature doesn't verify (above). Nothing was wiped. Fix the clock, or rebuild the stick (donkeybox.ps1 -Refresh)."
      warn "apt repo signature failure kept: carrying on (your call)"
    else
      die "The payload's apt repo doesn't trace back to Ubuntu's/Anthropic's signatures (above). Nothing was wiped."
    fi
  fi
  # Required pieces for what this run will build.
  local miss=()
  [[ -f $(pl apt/Packages) ]] || miss+=("apt/ (offline packages)")
  [[ ${BIGSAD:-no} == yes || -f $(pl roms/dkong.zip) || -f $ROMS/dkong.zip ]] || miss+=("roms/dkong.zip")   # bigsad: no game
  if [[ $ENABLE_WINDOWS == yes ]] && ! fake; then
    pl_glob 'windows/*.[iI][sS][oO]' >/dev/null || miss+=("windows/Win11*.iso")
    [[ -f $(pl virtio/virtio-win.iso) ]] || miss+=("virtio/virtio-win.iso")
  fi
  # A missing recovery image used to fall back to the network after the wipe (review M13): now it stops here.
  if [[ $ENABLE_MACOS == yes ]] && ! fake && [[ ! -f $(pl macos/BaseSystem.dmg) ]]; then miss+=("macos/BaseSystem.dmg (macOS recovery image)"); fi
  if ((${#miss[@]})); then
    printf '    missing: %s\n' "${miss[@]}"
    die "The payload is missing what this run needs (above). Nothing was wiped. Refresh it: donkeybox.ps1 -Refresh"
  fi
  ok "Payload complete for this run (offline install)"
}

# The stick's DBXMACINST partition (macOS full installer + install.sh, read by the Mac VM straight from the stick):
# checked like the payload, before anything is wiped. Older sticks don't have it (the installer is in the payload).
payload_check_macinst() {
  [[ $ENABLE_MACOS == yes ]] && ! fake || return 0
  local dev m=/mnt/donkeybox-macinst-check; dev=$(blkid -L DBXMACINST 2>/dev/null) || return 0
  mkdir -p "$m"; mount -o ro "$dev" "$m" 2>>"$LOG_FILE" || die "Couldn't mount the stick's DBXMACINST partition ($dev). Nothing was wiped."
  if [[ ! -f $m/SHA256SUMS ]] || ! compgen -G "$m/InstallAssistant*.pkg" >/dev/null; then
    umount "$m"; die "The stick's DBXMACINST partition has no macOS installer. Refresh the stick (donkeybox.ps1 -Refresh). Nothing was wiped."
  fi
  if tm; then umount "$m"; info "Test run: macOS installer checksums skipped"; return 0; fi
  local total; total=$(du -sb "$m" | cut -f1)
  info "Checking the macOS installer partition against its SHA256SUMS ($(human "$total"))"
  if ! run_metered_ok "macOS installer checksums" "$total" "awk '/^rchar/{print \$2}' /proc/\$(pgrep -n -x sha256sum)/io" -- \
      bash -c "cd '$m' && sha256sum --quiet --strict -c SHA256SUMS >/tmp/donkeybox-macinst-check.txt 2>&1"; then
    sed 's/^/    /' /tmp/donkeybox-macinst-check.txt | head -10
    if ! ask_yes "macOS installer checksum FAILED (above). Nothing is wiped yet. Continue anyway?" n; then
      umount "$m"; die "macOS installer checksum FAILED. Nothing was wiped. Refresh the stick (donkeybox.ps1 -Refresh)."
    fi
    warn "macOS installer checksum mismatch kept: carrying on (your call)"
  else ok "macOS installer partition: all $(wc -l <"$m/SHA256SUMS") files MATCH"; fi
  umount "$m"
}

# A long read can come back wrong once (seen in the practice VM, from the stick and from staging: fine on re-read).
# Re-check only the files that failed, read fresh from disk; a damaged file still fails here.
payload_recheck() {
  local bad; bad=$(sed -n 's/: FAILED.*$//p' /tmp/donkeybox-payload-check.txt)
  [[ -n $bad ]] || return 1
  warn "Re-reading $(wc -l <<<"$bad") file(s) that failed, fresh from disk"
  sync; echo 3 >/proc/sys/vm/drop_caches
  (cd "$PAYLOAD" && awk 'NR==FNR{w[$0]=1; next} (substr($0,67) in w)' <(printf '%s\n' "$bad") SHA256SUMS |
    sha256sum --quiet --strict -c - >/tmp/donkeybox-payload-check.txt 2>&1)
}

# apt reads only the payload's repo (checked above): no network, no other sources.
payload_apt() {
  [[ $OFFLINE == yes ]] || return 0
  local repo; repo=$(pl apt)
  mkdir -p /etc/donkeybox
  printf 'deb [trusted=yes] file:%s ./\n' "$repo" >/etc/donkeybox/payload.list
  cat >/etc/donkeybox/apt-offline.conf <<EOF
Dir::Etc::sourcelist "/etc/donkeybox/payload.list";
Dir::Etc::sourceparts "-";
APT::Get::List-Cleanup "0";
APT::Install-Recommends "false";
Acquire::Languages "none";
EOF
  export APT_CONFIG=/etc/donkeybox/apt-offline.conf
  run_apt "Package lists (payload)" update
}

# Live session, after partitioning: what the installed Ubuntu needs goes onto staging (the stick may be removed
# at the reboot). The stick was checked before the wipe, so the copy is not checked again (owner's call).
payload_stage() {
  [[ $OFFLINE == yes && $PAYLOAD == "$PAYLOAD_MNT" ]] || return 0
  local dst=$STAGING/payload sel=(apt claude ai)
  # Only what this install uses: the Windows answer file and VirtIO drivers, and the macOS recovery files (~1 GB)
  [[ ${ENABLE_WINDOWS:-yes} == yes ]] && sel+=(windows/autounattend.xml virtio)
  [[ ${ENABLE_MACOS:-yes} == yes ]] && sel+=(macos)
  [[ -f $dst/.staged ]] && { ok "Payload already on staging"; return 0; }
  mkdir -p "$dst"
  local total=0 p; for p in "${sel[@]}"; do [[ -e $(pl "$p") ]] && total=$(( total + $(du -sb "$(pl "$p")" | cut -f1) )); done
  run_metered "Copy the payload onto staging" "$total" "du -sb '$dst' | cut -f1" -- \
    bash -c "cd '$PAYLOAD' && for p in ${sel[*]}; do if [[ -e \$p ]]; then cp -r --parents \"\$p\" '$dst/' || exit 1; fi; done; cp SHA256SUMS '$dst/'"
  # No checksum pass on this copy: the stick was checked before the wipe, and a plain copy just runs (owner's call).
  # But flushed and size-checked before it's marked done: after a hard reset a ".staged" marker could otherwise
  # outlive the tail of a file it vouches for (review H4). Sizes take seconds; a short copy is copied again.
  sync
  local want got
  want=$(cd "$PAYLOAD" && for p in "${sel[@]}"; do [[ -e $p ]] && find "$p" -type f -printf '%s\n'; done | awk '{s+=$1} END{printf "%d", s}')
  got=$(cd "$dst" && for p in "${sel[@]}"; do [[ -e $p ]] && find "$p" -type f -printf '%s\n'; done | awk '{s+=$1} END{printf "%d", s}')
  [[ $want == "$got" ]] || die "The payload copy on staging is short ($(human "$got") of $(human "$want")). Run DonkeyBox again: it copies it again."
  touch "$dst/.staged"; sync
  ok "Payload copied to staging ($(human "$total"))"
}

# ---------- a step that needs a person: PAUSE, never skip ----------
# Prints a banner (terminal, log, dashboard). Practice runs also say it on the VM's serial port, where the host
# (test-vm.ps1 / run-e2e-c) shows it and answers "continue" on the second serial port when the owner is done.
pause_for_owner() { # pause_for_owner "what to do (one line per step, | separated)"
  local what=$1 l
  printf '\n%s======================================================================%s\n' "$C_BOLD$C_Y" "$C_0"
  printf '%s  WAITING FOR YOU%s\n' "$C_BOLD$C_Y" "$C_0"
  IFS='|' read -ra _steps <<<"$what"; for l in "${_steps[@]}"; do printf '   %s\n' "$l"; done
  printf '%s  Then press Enter here%s.%s\n' "$C_BOLD$C_Y" "$(tm && echo ' (or the host answers "continue")')" "$C_0"
  printf '%s======================================================================%s\n' "$C_BOLD$C_Y" "$C_0"
  _logfile "PAUSE $what"; play phase
  [[ -n ${DBX_SERIAL:-} ]] && printf 'DBX-PAUSE %s\n' "$what" >"$DBX_SERIAL" 2>/dev/null || true
  _waiting
  rm -f /tmp/donkeybox-continue
  local sp=""
  if [[ -c /dev/ttyS1 ]] && tm; then   # host side answers on COM2
    ( stty -F /dev/ttyS1 -echo icrnl 2>/dev/null; while read -r l </dev/ttyS1; do [[ $l == continue* ]] && { touch /tmp/donkeybox-continue; break; }; done ) & sp=$!
  fi
  local rp=""   # a background job's stdin is /dev/null unless given explicitly: hand it the terminal on fd 3
  if [[ -t 0 ]]; then exec 3<&0; ( read -r _ <&3 && touch /tmp/donkeybox-continue ) & rp=$!; fi
  until [[ -f /tmp/donkeybox-continue ]]; do sleep 2; done
  # The reader that got the answer has already exited: its kill fails, which must not trip the ERR trap.
  [[ -n $rp ]] && { kill "$rp" 2>/dev/null || true; }; [[ -n $sp ]] && { kill "$sp" 2>/dev/null || true; }; rm -f /tmp/donkeybox-continue
  _resumed; _logfile "RESUMED after: ${_steps[0]}"
  [[ -n ${DBX_SERIAL:-} ]] && printf 'DBX-RESUMED\n' >"$DBX_SERIAL" 2>/dev/null || true; return 0
}

# Practice runs: one line per finished guest, read by run-e2e-c on the host (serial log).
e2e_result() { # e2e_result linux|windows|macos PASS|FAIL "first error line"
  _logfile "RESULT $1 $2 ${3:-}"
  # shellcheck disable=SC2034  # read by the EXIT trap in donkeybox.sh
  [[ $2 == FAIL ]] && E2E_SENT=1
  [[ -n ${DBX_SERIAL:-} ]] && printf 'DBX-RESULT %s %s %s\n' "$1" "$2" "${3:-}" >"$DBX_SERIAL" 2>/dev/null || true; return 0
}
