# shellcheck shell=bash
# shellcheck disable=SC2034  # colors/DASH_PID are used by donkeybox.sh
# DonkeyBox UI helpers: colors, logging, prompts, live progress meters, phone dashboard.
# Every long step goes through run_metered so nothing ever runs silently.

if [[ -t 1 ]]; then
  C_R=$'\e[31m' C_G=$'\e[32m' C_Y=$'\e[33m' C_B=$'\e[34m' C_C=$'\e[36m' C_BOLD=$'\e[1m' C_DIM=$'\e[2m' C_0=$'\e[0m'
else
  C_R='' C_G='' C_Y='' C_B='' C_C='' C_BOLD='' C_DIM='' C_0=''
fi

LOG_FILE=${LOG_FILE:-/tmp/donkeybox.log}
DASH_DIR=${DASH_DIR:-}

# Log times in the installed laptop's time zone from the start: the live stick runs on UTC, so the log jumped from
# 08:33 to 01:33 at the first boot of the installed system (practice run 28).
_ts() { TZ=${TIMEZONE:-America/Phoenix} date '+%H:%M:%S'; }
_logfile() { printf '%s %s\n' "$(_ts)" "$*" >>"$LOG_FILE"
  # Practice runs: the same line on the VM's serial port, so the host keeps a log across every reboot.
  [[ -n ${DBX_SERIAL:-} ]] && printf 'DBX %s %s\n' "$(_ts)" "$*" >"$DBX_SERIAL" 2>/dev/null || true
local m=${*#* }; _ship "${1%% *}" "${m#"${m%%[! ]*}"}"; }

# ---- Structured logs, ready for an aggregator ----
# Every log line also goes, as one JSON object, to:
#   - <log>.jsonl next to the plain log (any collector can tail it: Grafana Alloy, Vector, Fluent Bit),
#   - the systemd journal (tag "donkeybox"),
#   - and, with LOG_SINK=http://host:3100 (or --log URL), straight to a Grafana Loki server.
# Labels: app=donkeybox, host, stage (live|installed), level, run. Fields: phase, msg, pct.
# Secrets never get here: secret() and password prompts don't log.
export DONKEYBOX_RUN=${DONKEYBOX_RUN:-$(date +%Y%m%d-%H%M%S)}
LOG_STAGE=${LOG_STAGE:-live} LOG_PHASE=${LOG_PHASE:-start}
_jesc() { local t=${1//\\/\\\\}; t=${t//\"/\\\"}; printf '%s' "$t" | tr -d '\000-\037'; }
_ship() { # _ship LEVEL MESSAGE [PCT]
  local lvl=${1:-INFO} msg pct=${3:-} host j ns
  msg=$(_jesc "${2:-}"); host=$(hostname 2>/dev/null || echo unknown)
  j="{\"ts\":\"$(date -Is)\",\"level\":\"$lvl\",\"stage\":\"$LOG_STAGE\",\"phase\":\"$(_jesc "$LOG_PHASE")\",\"run\":\"$DONKEYBOX_RUN\",\"msg\":\"$msg\"${pct:+,\"pct\":$pct}}"
  printf '%s\n' "$j" >>"${LOG_FILE%.log}.jsonl" 2>/dev/null || true
  command -v logger >/dev/null && logger -t donkeybox -- "$j" 2>/dev/null || true
  [[ -n ${LOG_SINK:-} ]] || return 0
  ns=$(date +%s%N)
  local body; body="{\"streams\":[{\"stream\":{\"app\":\"donkeybox\",\"host\":\"$host\",\"stage\":\"$LOG_STAGE\",\"level\":\"$lvl\",\"run\":\"$DONKEYBOX_RUN\"},\"values\":[[\"$ns\",\"$(_jesc "$j")\"]]}]}"
  if command -v curl >/dev/null; then
    ( curl -fsS -m 3 -H 'Content-Type: application/json' --data-binary "$body" "${LOG_SINK%/}/loki/api/v1/push" >/dev/null 2>&1 & )
  else
    ( wget -q -T 3 -O /dev/null --header='Content-Type: application/json' --post-data="$body" "${LOG_SINK%/}/loki/api/v1/push" 2>/dev/null & )
  fi
  return 0
}
_ship_last=0 _ship_pct=-1
_ship_progress() { # throttled: at most every 5 s, and only when the whole percent changed
  local now pct=${2%.*}; now=$(date +%s)
  [[ $pct =~ ^-?[0-9]+$ ]] || return 0
  (( pct != _ship_pct && now - _ship_last >= 5 )) || return 0
  _ship_last=$now _ship_pct=$pct; _ship PROG "$1" "$pct"
}
info() { printf '%s[%s]%s %s\n' "$C_C" "$(_ts)" "$C_0" "$*"; _logfile "INFO $*"; dash_status "$*"; }
ok()   { printf '%s[%s] ✓%s %s\n' "$C_G" "$(_ts)" "$C_0" "$*"; _logfile "OK   $*"; dash_status "✓ $*"; }
warn() { printf '%s[%s] !%s %s\n' "$C_Y" "$(_ts)" "$C_0" "$*" >&2; _logfile "WARN $*"; }
die()  { play fail; printf '%s[%s] ✗ %s%s\n' "$C_R" "$(_ts)" "$*" "$C_0" >&2; _logfile "FAIL $*"; dash_status "✗ FAILED: $*"; exit 1; }
# secret(): shown on the terminal only, never written to the log or dashboard.
secret() { printf '%s%s%s\n' "$C_BOLD$C_Y" "$*" "$C_0"; }

# ---------- theme: Donkey Kong, or Pac-Man with the bigsad switch (donkeybox bigsad) ----------
dbx_theme() { [[ ${BIGSAD:-no} == yes ]] && echo pacman || echo dkong; }

banner() {
  local t="$*" lib; lib=$(dirname "${BASH_SOURCE[0]}")
  if [[ $(dbx_theme) == pacman ]]; then   # a maze, a chomper, a ghost: original art
    local art=$lib/pacman.txt
    [[ -f ${DONKEYBOX_PAC_ART:-} ]] && art=$DONKEYBOX_PAC_ART   # your own Pac-Man art from the stick wins
    printf '\n%s' "$C_Y"; cat "$art"; printf '%s' "$C_0"
    printf '%sᗧ%s%s %sᗣ%s  %sWAKA WAKA:%s %s%s%s\n' "$C_Y$C_BOLD" "$C_0" "$(printf ' •%.0s' $(seq 1 13))" "$C_R$C_BOLD" "$C_0" \
      "$C_Y$C_BOLD" "$C_0" "$C_BOLD" "$t" "$C_0"
  else
    local art=$lib/ape.txt
    [[ -f ${DONKEYBOX_ART:-} ]] && art=$DONKEYBOX_ART      # your own art from the stick wins
    printf '\n%s' "$C_Y"; cat "$art"; printf '%s' "$C_0"
    printf '%s%s%s  %sBARRELS INCOMING:%s %s%s%s\n' "$C_R" "$(printf '▀▄%.0s' $(seq 1 15))" "$C_0" "$C_R$C_BOLD" "$C_0" "$C_BOLD" "$t" "$C_0"
  fi
  _logfile "==== $t"; dash_status "Phase: $t"; play phase
}

# splash: the big start-up art (scripts/lib/splash-dkong.ans or splash-pacman.ans, drawn by tools/make-splash.py), once
# per stage. It is 132 x 40, wider than a normal terminal: in DonkeyBox's window, ui/splash asks the window to make the
# terminal tall and its font small enough to fit, and to put both back when the file goes. A plain terminal shows it only
# when it is already big enough. SPLASH=no in donkeybox.conf skips it; test mode shows it without the pause.
SPLASH_COLS=132 SPLASH_ROWS=40
splash() {
  [[ ${SPLASH:-yes} == no ]] && return 0
  local art secs=${SPLASH_SECONDS:-4} ui=${DONKEYBOX_UI_DIR:-}
  art=$(dirname "${BASH_SOURCE[0]}")/splash-$(dbx_theme).ans
  [[ -f $art ]] || return 0
  [[ ${TEST_MODE:-no} == yes ]] && secs=0
  if [[ -n $ui && -f $ui/active ]]; then
    printf '%s %s\n' "$SPLASH_COLS" "$SPLASH_ROWS" >"$ui/splash"
    sleep 1     # the window takes about half a second to grow the terminal and shrink the font
  elif (( $(tput cols 2>/dev/null || echo 80) < SPLASH_COLS || $(tput lines 2>/dev/null || echo 24) < SPLASH_ROWS )); then
    return 0    # too small for it: the normal banner follows anyway
  fi
  local cols lines pad top
  cols=$(tput cols 2>/dev/null || echo "$SPLASH_COLS"); lines=$(tput lines 2>/dev/null || echo "$SPLASH_ROWS")
  pad=$(( cols > SPLASH_COLS ? (cols - SPLASH_COLS) / 2 : 0 )); top=$(( lines > SPLASH_ROWS ? (lines - SPLASH_ROWS) / 2 : 0 ))
  printf '\033[?25l\033[2J\033[H'; printf '%*s' "$top" '' | tr ' ' '\n'    # cursor off, centred on the screen
  sed "s/@VERSION@/${VERSION:-}/; s/^/$(printf '%*s' "$pad" '')/" "$art"
  sleep "$secs"
  printf '\033[2J\033[3J\033[H\033[?25h'   # wipe it before the font grows back, or the wide lines would wrap into a mess
  [[ -n $ui ]] && rm -f "$ui/splash"
  return 0
}

ask_yes() { # ask_yes "Question" [default y|n]
  local q=$1 d=${2:-n} a hint='[y/N]'
  [[ $d == y ]] && hint='[Y/n]'
  _waiting; read -r -p "$C_BOLD$q $hint $C_0" a || true; _resumed
  a=${a:-$d}; [[ $a =~ ^[Yy] ]]
}

ask_exact() { # ask_exact "Prompt" "WORD"  -> must type WORD exactly
  local a; _waiting; read -r -p "$C_BOLD$C_R$1 Type ${2} to continue: $C_0" a || true; _resumed
  [[ $a == "$2" ]]
}

# --debug traces every command to /var/log/donkeybox.trace (review N4): nothing secret may reach it. Lines that hold a
# password or passphrase sit between trace_pause and trace_resume (never nested); ask_secret pauses by itself.
trace_pause() { _TRACE_WAS=${-//[^x]/}; set +x; }
trace_resume() { [[ -z ${_TRACE_WAS:-} ]] || set -x; _TRACE_WAS=""; }

ask_secret() { # ask_secret VAR "Prompt" (asks twice)
  local -; set +x   # no trace of what is typed (review N4); "local -" turns it back on when this returns
  local __v=$1 a b
  _waiting
  while :; do
    read -r -s -p "$2: " a; echo
    read -r -s -p "Again: " b; echo
    [[ -n $a && $a == "$b" ]] && break
    warn "Empty or did not match, try again."
  done
  _resumed
  printf -v "$__v" '%s' "$a"
}

human() { # bytes -> "1.23 GiB"
  awk -v b="${1:-0}" 'BEGIN{s="B KiB MiB GiB TiB";split(s,u," ");i=1;while(b>=1024&&i<5){b/=1024;i++}printf (i==1?"%d %s":"%.2f %s"),b,u[i]}'
}

fmt_t() { local s=${1:-0}; ((s<0)) && s=0; printf '%d:%02d:%02d' $((s/3600)) $((s%3600/60)) $((s%60)); }

# run_metered LABEL TOTAL_BYTES SIZE_CMD -- command args...
#   Runs the command in the background and draws a colored bar with percent,
#   GiB done/total, rate and an ETA smoothed by an exponential moving average.
#   SIZE_CMD is evaluated each second and must print bytes done so far.
#   TOTAL_BYTES=0 means unknown: shows size, rate and elapsed instead.
# Run a meter's size command with no error trap: "file not there yet" is normal, not a failure.
_measure() { ( trap - ERR; set +eE +o pipefail; eval "$1" ) 2>/dev/null | tail -n 1; return 0; }
run_metered() {
  local label=$1 total=$2 sizecmd=$3; shift 3; [[ $1 == -- ]] && shift
  local start now prev=0 cur ema=0 alpha=0.15 pct bar w=30 fill eta rate elapsed line rc
  "$@" >>"$LOG_FILE" 2>&1 &
  local pid=$!
  start=$(date +%s); local tprev=$start
  prev=$(_measure "$sizecmd"); prev=${prev//[^0-9]/}; prev=${prev:-0}
  _logfile "RUN  $label: $*"
  while kill -0 "$pid" 2>/dev/null; do
    sleep 1
    local cols; cols=$(tput cols 2>/dev/null || echo 100); w=$(( cols - 70 )); ((w > 30)) && w=30; ((w < 8)) && w=8
    now=$(date +%s); cur=$(_measure "$sizecmd"); cur=${cur//[^0-9]/}; cur=${cur:-0}
    local dt=$((now - tprev)); ((dt < 1)) && dt=1
    local inst=$(( (cur - prev) / dt )); ((inst < 0)) && inst=0
    ema=$(awk -v e="$ema" -v i="$inst" -v a="$alpha" 'BEGIN{printf "%d", (e==0? i : a*i+(1-a)*e)}')
    prev=$cur; tprev=$now; elapsed=$((now - start))
    rate="$(human "$ema")/s"
    local act; act=$(tail -n 1 "$LOG_FILE" 2>/dev/null | tr -cd '[:print:]' | cut -c1-60)
    if [[ ${METER_MODE:-} == pct ]]; then   # sizecmd prints a percentage (apt): no bytes, show what it's doing
      pct=${cur:-0}; ((pct > 100)) && pct=100
      fill=$(( pct * w / 100 ))
      if ((pct > 0)); then eta=$(fmt_t $(( elapsed * (100 - pct) / pct ))); else eta='--:--:--'; fi
      line=$(printf '%s %s %3d%%  ETA %s  %s' "$label" "$(girder "$fill" "$w" "$elapsed")" "$pct" "$eta" "$act")
      dash_progress "$label" "$pct" "ETA $eta  $act"
    elif ((total > 0)); then
      pct=$(( cur * 100 / total )); ((pct > 100)) && pct=100
      fill=$(( pct * w / 100 ))
      bar=$(girder "$fill" "$w" "$elapsed")
      if ((ema > 0)); then eta=$(fmt_t $(( (total - cur) / ema ))); else eta='--:--:--'; fi
      line=$(printf '%s %s %3d%%  %s / %s  %s  ETA %s' "$label" "$bar" "$pct" "$(human "$cur")" "$(human "$total")" "$rate" "$eta")
      dash_progress "$label" "$pct" "$(human "$cur") / $(human "$total")  $rate  ETA $eta"
    else
      local pos=$(( elapsed % (2 * (w - 1)) )); ((pos >= w)) && pos=$(( 2 * (w - 1) - pos ))
      local what; what="$(human "$cur")  $rate"; ((cur == 0)) && what=$act   # nothing to count: show the latest activity
      line=$(printf '%s %s  elapsed %s  %s' "$label" "$(girder_bounce "$pos" "$w" "$elapsed")" "$(fmt_t "$elapsed")" "$what")
      dash_progress "$label" -1 "elapsed $(fmt_t "$elapsed")  $what"
    fi
    # Never wider than the terminal: autowrap off while drawing (a too-long line is cut at the edge instead of
    # wrapping and scrolling the barrels down the screen), and the girder shrinks on narrow windows.
    printf '\e[?7l\r\e[K%s\e[?7h' "$line"
  done
  rc=0; wait "$pid" || rc=$?
  printf '\r\e[K'
  if ((rc == 0)); then ok "$label done in $(fmt_t $(( $(date +%s) - start )))"; dash_progress "" 0 ""
  elif [[ -n ${METER_NODIE:-} ]]; then warn "$label failed (exit $rc)"; dash_progress "" 0 ""; return "$rc"
  else die "$label failed (exit $rc). See $LOG_FILE"; fi
}
# Same meter, but a failure returns its exit code instead of stopping DonkeyBox (the caller decides).
run_metered_ok() { METER_NODIE=1 run_metered "$@"; }

# ---------- sound: your own WAVs from the stick's donkeybox/sounds/ win, else our original chiptunes ----------
# Pac-Man theme (bigsad): its own original jingles; your own WAVs for it go in donkeybox/sounds/pacman/.
SOUND_DIR="" SOUND_THEME="" SOUND_OWN=""
sound_init() { # sound_init USER_SOUNDS_DIR
  local own=$1 theme gen; theme=$(dbx_theme); gen=/tmp/donkeybox-sounds-$theme
  SOUND_OWN=$own SOUND_THEME=$theme
  [[ $theme == pacman ]] && own=$own/pacman
  python3 -I "$(dirname "${BASH_SOURCE[0]}")/chiptune.py" "$gen" "$theme" 2>/dev/null || return 0
  SOUND_DIR=$gen
  local f; for f in phase "done" fail; do [[ -f $own/$f.wav ]] && cp -f "$own/$f.wav" "$gen/$f.wav"; done
  return 0   # without this, a missing fail.wav made the function return 1 and set -e quit silently
}
play() { # play phase|done|fail   (never blocks, never fails)
  [[ -n $SOUND_THEME && $SOUND_THEME != "$(dbx_theme)" ]] && sound_init "$SOUND_OWN"   # bigsad came on after the start
  [[ -n $SOUND_DIR && -f $SOUND_DIR/$1.wav ]] || return 0
  local u=${SUDO_USER:-}; local uid; uid=$(id -u "${u:-root}")
  if [[ -n $u ]]; then sudo -u "$u" env XDG_RUNTIME_DIR=/run/user/$uid paplay "$SOUND_DIR/$1.wav" >/dev/null 2>&1 &
  else paplay "$SOUND_DIR/$1.wav" >/dev/null 2>&1 & fi
  return 0
}

# ---------- Donkey Kong-flavored meters (original art: girders, barrels, one ape) ----------
_BARREL=(◐ ◓ ◑ ◒)
# girder FILL WIDTH TICK: the ape throws barrels down a red girder; the rolling barrel marks progress.
# Pac-Man theme: a ghost chases the chomper along a row of dots to the cherry.
girder() {
  [[ $(dbx_theme) == pacman ]] && { pac_meter "$@"; return; }
  local fill=$1 w=$2 t=$3 done='' todo='' b
  b=${_BARREL[$(( t % 4 ))]}
  ((fill > 0)) && done=$(printf '═%.0s' $(seq 1 "$fill"))
  ((w - fill - 1 > 0)) && todo=$(printf '─%.0s' $(seq 1 $((w - fill - 1))))
  if ((fill >= w)); then printf '🦍%s%s%s🏁' "$C_R" "$done" "$C_0"
  else printf '🦍%s%s%s%s%s%s%s🏁' "$C_R" "$done" "$C_Y$C_BOLD" "$b" "$C_0$C_DIM" "$todo" "$C_0"; fi
}
# Unknown size: a barrel rolls back and forth on the girder.
girder_bounce() {
  [[ $(dbx_theme) == pacman ]] && { pac_bounce "$@"; return; }
  local pos=$1 w=$2 t=$3 l='' r='' b
  b=${_BARREL[$(( t % 4 ))]}
  ((pos > 0)) && l=$(printf '─%.0s' $(seq 1 "$pos"))
  ((w - pos - 1 > 0)) && r=$(printf '─%.0s' $(seq 1 $((w - pos - 1))))
  printf '🦍%s%s%s%s%s%s%s' "$C_R" "$l" "$C_Y$C_BOLD" "$b" "$C_0$C_R" "$r" "$C_0"
}

# ---------- Pac-Man-flavored meters (bigsad; original art: dots, a chomper, a ghost, a cherry) ----------
_dots() { local n=$1 i out=''; for ((i = 0; i < n; i++)); do ((i % 2)) && out+=' ' || out+='•'; done; printf '%s' "$out"; }
# pac_meter FILL WIDTH TICK: the eaten part is empty maze, the chomper opens and shuts every second.
pac_meter() {
  local fill=$1 w=$2 t=$3 eaten='' todo=0 p
  p=$( ((t % 2)) && echo '●' || echo 'ᗧ')
  ((fill > 0)) && eaten=$(printf ' %.0s' $(seq 1 "$fill"))
  ((w - fill - 1 > 0)) && todo=$((w - fill - 1))
  if ((fill >= w)); then printf '👻%s%s%sᗧ%s🍒' "$C_B" "${eaten:1}" "$C_Y$C_BOLD" "$C_0"   # at the cherry: same width
  else printf '👻%s%s%s%s%s%s%s🍒' "$C_B" "$eaten" "$C_Y$C_BOLD" "$p" "$C_0" "$(_dots "$todo")" "$C_0"; fi
}
# Unknown size: the chomper runs back and forth through the dots, facing the way it goes.
pac_bounce() {
  local pos=$1 w=$2 t=$3 p
  if (( w > 1 && t % (2 * (w - 1)) >= w - 1 )); then p='ᗤ'; else p='ᗧ'; fi   # on the way back it faces left
  ((t % 2)) && p='●'
  printf '👻%s%s%s%s%s%s%s' "$C_DIM" "$(_dots "$pos")" "$C_Y$C_BOLD" "$p" "$C_0$C_DIM" "$(_dots $((w - pos - 1)))" "$C_0"
}

# Elevator: overall progress through the phases. The car climbs one floor per phase.
#   elevator CURRENT_INDEX "Title 1" "Title 2" ...   (index from 0; floors drawn top-down)
elevator() {
  local cur=$1; shift; local n=$# i t mark word=FLOOR car='▣▣▣'
  local titles=("$@")
  [[ $(dbx_theme) == pacman ]] && word=LEVEL car='ᗧ••'   # Pac-Man theme: levels, the chomper rides the car
  printf '%s   ╔═══╗  %s %d OF %d%s\n' "$C_B" "$word" $((cur + 1)) "$n" "$C_0"
  for ((i = n - 1; i >= 0; i--)); do
    t=${titles[$i]}
    if ((i == cur)); then mark="$C_Y$C_BOLD║$car║$C_0 $C_BOLD$t  ◀ you are here$C_0"
    elif ((i < cur)); then mark="$C_B║ ┃ ║$C_0 $C_DIM✓ $t$C_0"
    else mark="$C_B║ ┃ ║$C_0 $t"; fi
    printf '   %s\n' "$mark"
  done
  printf '%s   ╚═══╝%s\n' "$C_B" "$C_0"
  [[ -n $DASH_DIR ]] && printf '%d/%d\n' $((cur + 1)) "$n" >"$DASH_DIR/floor.txt" || true
}

# apt with a real percentage (download half + install half) via apt's status channel.
#   run_apt "Label" install -y pkg...    |   run_apt "Label" update
run_apt() {
  local label=$1; shift; local sf=/tmp/donkeybox-apt.status; : >"$sf"
  METER_MODE=pct run_metered "$label" 100 \
    "awk -F: '/^dlstatus/{p=\$3/2} /^pmstatus/{p=50+\$3/2} END{printf \"%d\", p}' $sf" -- \
    env DEBIAN_FRONTEND=noninteractive apt-get -o APT::Status-Fd=3 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@" 3>>"$sf"
}

download() { # download URL FILE LABEL
  local url=$1 out=$2 label=$3 total
  total=$(curl -fsIL "$url" | awk 'tolower($1)=="content-length:"{v=$2} END{gsub(/\r/,"",v); print v+0}')
  if [[ -f $out ]] && (( $(stat -c %s "$out") == total && total > 0 )); then ok "$label already downloaded"; return; fi
  local c=${CACHE_DIR:+$CACHE_DIR/$(basename "$out")}   # test runs keep a copy of every download
  if [[ -n $c && -f $c ]] && (( $(stat -c %s "$c") == total )); then
    run_metered "$label (from the test cache)" "$total" "stat -c %s '$out' 2>/dev/null || echo 0" -- cp "$c" "$out"; return
  fi
  run_metered "$label" "$total" "stat -c %s '$out' 2>/dev/null || echo 0" -- curl -fsSL -C - -o "$out" "$url"
  if declare -F cache_put >/dev/null; then cache_put "$out"; fi
}

sha256_is() { [[ $(sha256sum "$1" | cut -d' ' -f1) == "$2" ]]; }   # sha256_is FILE HEX

# Bytes written to a block device since boot (for metering dd/mkfs/VM installs).
dev_written() { local d; d=$(basename "$(readlink -f "$1")"); awk '{print $7*512}' "/sys/class/block/$d/stat"; }

# ---------- phone dashboard ----------
dash_start() { # dash_start DIR PORT
  DASH_DIR=$1; local port=${2:-8080}
  mkdir -p "$DASH_DIR"
  ln -sfn "$DASH_DIR/status.txt" /tmp/donkeybox-status.txt   # the cabinet panel reads this path (Donkey Kong may start before the dashboard)
  cat >"$DASH_DIR/index.html" <<'HTML'
<!doctype html><meta name=viewport content="width=device-width,initial-scale=1">
<title>DonkeyBox 🦍</title>
<style>body{font:15px system-ui;background:#111;color:#ddd;margin:16px}h1{font-size:18px}
#wrap{display:flex;align-items:center;gap:6px;font-size:26px}
#bar{position:relative;flex:1;height:14px;background:repeating-linear-gradient(90deg,#b22 0 10px,#811 10px 12px);border-radius:3px}
#fill{height:100%;background:repeating-linear-gradient(90deg,#f44 0 10px,#c22 10px 12px);width:0;transition:width 1s}
#barrel{position:absolute;top:-14px;left:0;font-size:24px;transition:left 1s;animation:roll .8s linear infinite}
@keyframes roll{to{transform:rotate(360deg)}}
pre{white-space:pre-wrap;font-size:12px;color:#9a9}</style>
<h1>🦍 DonkeyBox</h1><p>🛗 Floor <b id=f>-</b></p><div id=s></div><p id=l></p><div id=wrap><span>🦍</span><div id=bar><div id=fill></div><span id=barrel>🛢️</span></div><span>🏁</span></div><p id=d></p><pre id=log></pre>
<script>
async function t(){try{
 const s=await (await fetch('status.json?'+Date.now())).json();
 document.getElementById('s').textContent=s.status;document.getElementById('l').textContent=s.label;
 document.getElementById('d').textContent=s.detail;
 const p=s.pct<0?((Date.now()/40)%200>100?200-(Date.now()/40)%200:(Date.now()/40)%200):s.pct;
 document.getElementById('fill').style.width=(s.pct<0?0:p)+'%';
 document.getElementById('barrel').style.left='calc('+p+'% - 12px)';
 try{document.getElementById('f').textContent=(await (await fetch('floor.txt?'+Date.now())).text()).trim()}catch(e){}
 document.getElementById('log').textContent=await (await fetch('log.txt?'+Date.now())).text();
}catch(e){} setTimeout(t,2000)} t();
</script>
HTML
  if [[ $(dbx_theme) == pacman ]]; then   # bigsad: the same page in Pac-Man colors (dots on a navy maze, a chomper, a ghost)
    sed -i -e 's/DonkeyBox 🦍/DonkeyBox ᗧ/; s/<h1>🦍 DonkeyBox/<h1>ᗧ DonkeyBox/; s/🛗 Floor/🍒 Level/' \
      -e 's|<span>🦍</span>|<span>👻</span>|; s|<span>🏁</span>|<span>🍒</span>|; s|<span id=barrel>🛢️</span>|<span id=barrel>ᗧ</span>|' \
      -e 's|^#bar{.*|#bar{position:relative;flex:1;height:14px;background:radial-gradient(circle,#ffb8ae 2px,transparent 3px) 0 0/14px 14px,#000033;border:2px solid #2121ff;border-radius:3px}|' \
      -e 's|^#fill{.*|#fill{height:100%;background:#000033;width:0;transition:width 1s}|' \
      -e 's|animation:roll .8s linear infinite|color:#ffd800;top:-12px;animation:chomp .4s steps(1) infinite|' \
      -e 's|@keyframes roll{to{transform:rotate(360deg)}}|@keyframes chomp{50%{transform:scaleX(.6)}}|' "$DASH_DIR/index.html"
  fi
  : >"$DASH_DIR/status.json"; dash_status "starting"
  # 8>&-: the server outlives a failed run, and must not keep DonkeyBox's run lock (fd 8) held, or a rerun says "already running".
  ( cd "$DASH_DIR" && exec python3 -m http.server "$port" >/dev/null 2>&1 8>&- ) &
  DASH_PID=$!
  # The address on the route out (Wi-Fi or Ethernet), not hostname -I's first one, which can be Docker's or libvirt's bridge (172.17.0.1, 192.168.122.1) that a phone can't reach
  local ip; ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") { print $(i+1); exit }}' || true)   # no network: "ip" fails, and that's fine (run 27)
  if [[ -n $ip ]]; then info "Live dashboard for your phone: http://$ip:$port/"
  else info "Live dashboard: http://localhost:$port/ (no network yet; once connected, open http://<this-computer's-address>:$port/ on your phone)"; fi
}
_dash_status_txt=""
# Log lines as a person reads them: no color/cursor codes, and of a line redrawn with \r only its last state.
_plain() { sed -E $'s/\x1b\\[[0-9;?]*[ -\\/]*[@-~]//g; s/\x1b[()][A-Za-z0-9]//g; s/.*\r([^\r])/\\1/; s/\r//g'; }
dash_status() { [[ -n $DASH_DIR ]] || return 0; _dash_status_txt=${1//\"/\'}; _dash_write "" 0 ""; }
dash_progress() { _ship_progress "$1" "${2:-0}"; [[ -n $DASH_DIR ]] || return 0; _dash_write "$1" "$2" "$3"; }
_dash_write() {
  # Each writer its own temp file ($BASHPID): a progress meter in the background and the main script write at the same
  # moment, and with one shared name one mv took the other's file and DonkeyBox stopped ("mv: cannot stat
  # status.txt.tmp", practice run 29, right as the Ubuntu install started). A lost update is harmless: never fatal.
  local t=$BASHPID
  { printf '{"status":"%s","label":"%s","pct":%s,"detail":"%s"}\n' "$_dash_status_txt" "${1//\"/\'}" "${2:-0}" "${3//\"/\'}" >"$DASH_DIR/status.json.$t.tmp" &&
    mv -f "$DASH_DIR/status.json.$t.tmp" "$DASH_DIR/status.json"; } 2>/dev/null || true
  tail -n 60 "$LOG_FILE" 2>/dev/null | _plain >"$DASH_DIR/log.txt" || true
  # Plain ASCII copy for the Donkey Kong cabinet panel (MAME's font has no emoji).
  { printf '%s\n%s\n%s\n%s\n' "$_dash_status_txt" "$1" "${2:-0}" "$3"
    cat "$DASH_DIR/floor.txt" 2>/dev/null || echo "-"
    tail -n 12 "$LOG_FILE" 2>/dev/null | _plain | cut -c1-400; } | tr -cd '\11\12\40-\176' >"$DASH_DIR/status.txt.$t.tmp" &&
    mv -f "$DASH_DIR/status.txt.$t.tmp" "$DASH_DIR/status.txt" 2>/dev/null || true
}
# While a prompt waits for typing, tell the phone dashboard and the arcade panel.
_ui_state() { [[ -n ${DONKEYBOX_UI_DIR:-} && -d $DONKEYBOX_UI_DIR ]] && echo "$1" >"$DONKEYBOX_UI_DIR/state"; return 0; }   # all-in-one window
_waiting() { _ui_state waiting; [[ -n $DASH_DIR ]] || return 0
  [[ $_dash_status_txt == *WAITING\ FOR\ YOU* ]] || _dash_prev=$_dash_status_txt
  dash_status ">>> WAITING FOR YOU IN THE TERMINAL <<<"; }
_resumed() { _ui_state working; [[ -n $DASH_DIR ]] || return 0; dash_status "${_dash_prev:-working}"; }
