# shellcheck shell=bash
# shellcheck disable=SC2034  # colors/DASH_PID are used by genesis.sh
# Genesis UI helpers: colors, logging, prompts, live progress meters, phone dashboard.
# Every long step goes through run_metered so nothing ever runs silently.

if [[ -t 1 ]]; then
  C_R=$'\e[31m' C_G=$'\e[32m' C_Y=$'\e[33m' C_B=$'\e[34m' C_C=$'\e[36m' C_BOLD=$'\e[1m' C_DIM=$'\e[2m' C_0=$'\e[0m'
else
  C_R='' C_G='' C_Y='' C_B='' C_C='' C_BOLD='' C_DIM='' C_0=''
fi

LOG_FILE=${LOG_FILE:-/tmp/genesis.log}
DASH_DIR=${DASH_DIR:-}

_ts() { date '+%H:%M:%S'; }
_logfile() { printf '%s %s\n' "$(_ts)" "$*" >>"$LOG_FILE"; }
info() { printf '%s[%s]%s %s\n' "$C_C" "$(_ts)" "$C_0" "$*"; _logfile "INFO $*"; dash_status "$*"; }
ok()   { printf '%s[%s] ✓%s %s\n' "$C_G" "$(_ts)" "$C_0" "$*"; _logfile "OK   $*"; dash_status "✓ $*"; }
warn() { printf '%s[%s] !%s %s\n' "$C_Y" "$(_ts)" "$C_0" "$*" >&2; _logfile "WARN $*"; }
die()  { printf '%s[%s] ✗ %s%s\n' "$C_R" "$(_ts)" "$*" "$C_0" >&2; _logfile "FAIL $*"; dash_status "✗ FAILED: $*"; exit 1; }
# secret(): shown on the terminal only, never written to the log or dashboard.
secret() { printf '%s%s%s\n' "$C_BOLD$C_Y" "$*" "$C_0"; }

banner() {
  local t="$*"
  printf '\n%s━━━ %s %s%s\n' "$C_BOLD$C_B" "$t" "$(printf '━%.0s' $(seq 1 $((60 - ${#t}))))" "$C_0"
  _logfile "==== $t"; dash_status "Phase: $t"
}

ask_yes() { # ask_yes "Question" [default y|n]
  local q=$1 d=${2:-n} a hint='[y/N]'
  [[ $d == y ]] && hint='[Y/n]'
  read -r -p "$C_BOLD$q $hint $C_0" a || true
  a=${a:-$d}; [[ $a =~ ^[Yy] ]]
}

ask_exact() { # ask_exact "Prompt" "WORD"  -> must type WORD exactly
  local a; read -r -p "$C_BOLD$C_R$1 Type ${2} to continue: $C_0" a || true
  [[ $a == "$2" ]]
}

ask_secret() { # ask_secret VAR "Prompt" (asks twice)
  local __v=$1 a b
  while :; do
    read -r -s -p "$2: " a; echo
    read -r -s -p "Again: " b; echo
    [[ -n $a && $a == "$b" ]] && break
    warn "Empty or did not match, try again."
  done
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
run_metered() {
  local label=$1 total=$2 sizecmd=$3; shift 3; [[ $1 == -- ]] && shift
  local start now prev=0 cur ema=0 alpha=0.15 pct bar w=30 fill eta rate elapsed line rc
  "$@" >>"$LOG_FILE" 2>&1 &
  local pid=$!
  start=$(date +%s); local tprev=$start
  prev=$(eval "$sizecmd" 2>/dev/null | tail -1 || true); prev=${prev//[^0-9]/}; prev=${prev:-0}
  _logfile "RUN  $label: $*"
  while kill -0 "$pid" 2>/dev/null; do
    sleep 1
    now=$(date +%s); cur=$(eval "$sizecmd" 2>/dev/null | tail -1 || true); cur=${cur//[^0-9]/}; cur=${cur:-0}
    local dt=$((now - tprev)); ((dt < 1)) && dt=1
    local inst=$(( (cur - prev) / dt )); ((inst < 0)) && inst=0
    ema=$(awk -v e="$ema" -v i="$inst" -v a="$alpha" 'BEGIN{printf "%d", (e==0? i : a*i+(1-a)*e)}')
    prev=$cur; tprev=$now; elapsed=$((now - start))
    rate="$(human "$ema")/s"
    if ((total > 0)); then
      pct=$(( cur * 100 / total )); ((pct > 100)) && pct=100
      fill=$(( pct * w / 100 ))
      bar="$(printf '█%.0s' $(seq 1 $fill) 2>/dev/null)$(printf '░%.0s' $(seq 1 $((w - fill))) 2>/dev/null)"
      ((fill == 0)) && bar=$(printf '░%.0s' $(seq 1 $w))
      if ((ema > 0)); then eta=$(fmt_t $(( (total - cur) / ema ))); else eta='--:--:--'; fi
      line=$(printf '%s %s%s%s %3d%%  %s / %s  %s  ETA %s' "$label" "$C_G" "$bar" "$C_0" "$pct" "$(human "$cur")" "$(human "$total")" "$rate" "$eta")
      dash_progress "$label" "$pct" "$(human "$cur") / $(human "$total")  $rate  ETA $eta"
    else
      line=$(printf '%s %s%s%s  %s  %s  elapsed %s' "$label" "$C_C" "⟳" "$C_0" "$(human "$cur")" "$rate" "$(fmt_t "$elapsed")")
      dash_progress "$label" -1 "$(human "$cur")  $rate  elapsed $(fmt_t "$elapsed")"
    fi
    printf '\r\e[K%s' "$line"
  done
  rc=0; wait "$pid" || rc=$?
  printf '\r\e[K'
  if ((rc == 0)); then ok "$label done in $(fmt_t $(( $(date +%s) - start )))"; dash_progress "" 0 ""
  else die "$label failed (exit $rc). See $LOG_FILE"; fi
}

# Bytes written to a block device since boot (for metering dd/mkfs/VM installs).
dev_written() { local d; d=$(basename "$(readlink -f "$1")"); awk '{print $7*512}' "/sys/class/block/$d/stat"; }

# ---------- phone dashboard ----------
dash_start() { # dash_start DIR PORT
  DASH_DIR=$1; local port=${2:-8080}
  mkdir -p "$DASH_DIR"
  cat >"$DASH_DIR/index.html" <<'HTML'
<!doctype html><meta name=viewport content="width=device-width,initial-scale=1">
<title>Genesis</title>
<style>body{font:15px system-ui;background:#111;color:#ddd;margin:16px}h1{font-size:18px}
#bar{height:18px;background:#333;border-radius:9px;overflow:hidden}#fill{height:100%;background:#3c3;width:0}
pre{white-space:pre-wrap;font-size:12px;color:#9a9}</style>
<h1>Genesis</h1><div id=s></div><p id=l></p><div id=bar><div id=fill></div></div><p id=d></p><pre id=log></pre>
<script>
async function t(){try{
 const s=await (await fetch('status.json?'+Date.now())).json();
 document.getElementById('s').textContent=s.status;document.getElementById('l').textContent=s.label;
 document.getElementById('d').textContent=s.detail;
 document.getElementById('fill').style.width=(s.pct<0?100:s.pct)+'%';
 document.getElementById('log').textContent=await (await fetch('log.txt?'+Date.now())).text();
}catch(e){} setTimeout(t,2000)} t();
</script>
HTML
  : >"$DASH_DIR/status.json"; dash_status "starting"
  ( cd "$DASH_DIR" && exec python3 -m http.server "$port" >/dev/null 2>&1 ) &
  DASH_PID=$!
  local ip; ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  info "Live dashboard for your phone: http://${ip:-<this-ip>}:$port/"
}
_dash_status_txt=""
dash_status() { [[ -n $DASH_DIR ]] || return 0; _dash_status_txt=${1//\"/\'}; _dash_write "" 0 ""; }
dash_progress() { [[ -n $DASH_DIR ]] || return 0; _dash_write "$1" "$2" "$3"; }
_dash_write() {
  printf '{"status":"%s","label":"%s","pct":%s,"detail":"%s"}\n' "$_dash_status_txt" "${1//\"/\'}" "${2:-0}" "${3//\"/\'}" >"$DASH_DIR/status.json.tmp" &&
    mv "$DASH_DIR/status.json.tmp" "$DASH_DIR/status.json"
  tail -n 60 "$LOG_FILE" >"$DASH_DIR/log.txt" 2>/dev/null || true
}
