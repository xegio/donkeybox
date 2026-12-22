# shellcheck shell=bash
# DonkeyBox setup menu: a girder stage where a little climber walks to each choice and hops to flip it.
# Arrow keys (or w/s) move, Space/Enter flips the choice, Enter on START begins. q quits.
# The menu only writes settings (donkeybox.conf syntax); the install logic reads them like any other conf.
#
#   setup_menu OUT_FILE      -> writes the choices to OUT_FILE and sources them
#
# Skipped (returns 0, writes nothing) in test mode, with MENU=no, or without a terminal.
# Original art: stick-figure climber, ASCII barrels; no Nintendo sprites (the repo is public).

_MENU_KEYS=(ENABLE_WINDOWS ENABLE_MACOS MACOS_VERSION ENABLE_AI AI_MODELS CABINET_PANEL)
_MENU_LABELS=("Windows 11 VM" "macOS VM" "macOS version" "AI workbench" "AI models" "Donkey Kong side panel")
_menu_opts() { # choices per key
  case $1 in
    MACOS_VERSION) echo "tahoe sequoia" ;;
    AI_MODELS) echo "load-it-up medium small${_MENU_CUSTOM:+ custom}" ;;
    *) echo "yes no" ;;
  esac
}
_menu_hint() {
  case $1:$2 in
    ENABLE_WINDOWS:yes) echo "unattended, your firmware key if the PC has one" ;;
    ENABLE_MACOS:yes) echo "no GPU acceleration; see Apple's license" ;;
    MACOS_VERSION:tahoe) echo "macOS 26, the last Intel release" ;;
    MACOS_VERSION:sequoia) echo "macOS 15" ;;
    ENABLE_AI:yes) echo "Ollama + Open WebUI (+ Lemonade on AMD)" ;;
    AI_MODELS:load-it-up) echo "6 models, about 80 GB" ;;
    AI_MODELS:medium) echo "3 models, about 20 GB" ;;
    AI_MODELS:small) echo "2 small models, about 3 GB" ;;
    AI_MODELS:custom) echo "your list from donkeybox.conf: ${_MENU_CUSTOM:0:40}" ;;
    CABINET_PANEL:yes) echo "install progress next to the game" ;;
    *:no) echo "skipped" ;;
  esac
}
_menu_models() { # preset -> OLLAMA_MODELS
  case $1 in
    small) echo "llama3.2:3b nomic-embed-text" ;;
    custom) echo "$_MENU_CUSTOM" ;;
    medium) echo "gpt-oss:20b llama3.1:8b nomic-embed-text" ;;
    *) echo "gpt-oss:20b qwen3:30b qwen3-coder:30b gemma3:27b llama3.1:8b nomic-embed-text" ;;
  esac
}

_menu_draw() { # _menu_draw CURSOR HOP
  local cur=$1 hop=$2 i n=${#_MENU_KEYS[@]} key val who row lines compact=0
  # The full menu needs 2 lines a row. In a short terminal (the DonkeyBox window's terminal panel is about 15 lines)
  # its top was cut off (practice run 28): there it draws one line a row, with Jumpman on the row itself.
  lines=$(tput lines 2>/dev/null) || lines=${LINES:-40}
  ((lines < 2 * (n + 1) + 8)) && compact=1
  printf '\e[H\e[2J'
  if ((compact)); then
    printf '   %sD O N K E Y B O X%s   %spick what goes on this laptop%s   %s🦍 (@) (@)%s\n' "$C_Y$C_BOLD" "$C_0" "$C_DIM" "$C_0" "$C_Y" "$C_0"
  else
    printf '%s   ╔══════════════════════════════════════════════════════════╗%s\n' "$C_R" "$C_0"
    printf '%s   ║%s   %sD O N K E Y B O X%s   pick what goes on this laptop      %s║%s\n' "$C_R" "$C_0" "$C_Y$C_BOLD" "$C_0" "$C_R" "$C_0"
    printf '%s   ╚══════════════════════════════════════════════════════════╝%s\n\n' "$C_R" "$C_0"
    printf '        %s🦍  (@) (@) (@)%s\n' "$C_Y" "$C_0"
  fi
  for ((i = 0; i <= n; i++)); do
    if ((i == cur)); then
      if ((hop)); then who="${C_C}${C_BOLD} \\o/ ${C_0}"; row="     "; else who="     "; row="${C_C}${C_BOLD}  o  ${C_0}"; fi
      ((compact && hop)) && row=$who
    else who="     "; row="     "; fi
    ((compact)) || printf '   %s\n' "$who"
    if ((i < n)); then
      key=${_MENU_KEYS[$i]}; val=${!key}
      [[ $key == AI_MODELS && $ENABLE_AI != yes ]] && val="-"
      [[ $key == MACOS_VERSION && $ENABLE_MACOS != yes ]] && val="-"
      printf '   %s %s╪═╪═╪═%s %-24s %s[ %-10s ]%s  %s%s%s\n' "$row" "$C_R" "$C_0" "${_MENU_LABELS[$i]}" \
        "$([[ $val == no || $val == - ]] && echo "$C_DIM" || echo "$C_G$C_BOLD")" "$val" "$C_0" "$C_DIM" "$(_menu_hint "$key" "$val")" "$C_0"
    else
      printf '   %s %s╪═╪═╪═%s %s▶ START THE INSTALL%s\n' "$row" "$C_R" "$C_0" "$C_Y$C_BOLD" "$C_0"
    fi
  done
  ((compact)) || printf '\n'
  printf '   %s↑/↓ climb   Space or Enter: hop to flip   Enter on START: go   q: quit%s\n' "$C_DIM" "$C_0"
}

_menu_flip() { # cycle KEY to its next option
  local key=$1 opts o first="" next="" found=0
  read -ra opts <<<"$(_menu_opts "$key")"
  for o in "${opts[@]}"; do
    [[ -z $first ]] && first=$o
    if ((found)); then next=$o; break; fi
    [[ $o == "${!key}" ]] && found=1
  done
  printf -v "$key" '%s' "${next:-$first}"
}

_menu_barrel_run() { local i
  for ((i = 0; i < 40; i += 2)); do printf '\r   %*s%s(@)%s ' "$i" '' "$C_Y$C_BOLD" "$C_0"; sleep 0.03; done; printf '\n'
}

setup_menu() { # setup_menu OUT_FILE
  local out=$1 cur=0 n=${#_MENU_KEYS[@]} k k2 k3
  [[ ${TEST_MODE:-no} == yes || ${MENU:-yes} == no || ! -t 0 || ! -t 1 ]] && return 0
  # The models already chosen in donkeybox.conf: one of the presets, or a list of their own ("custom"), which the
  # menu must keep. (It used to show any other list as load-it-up and replace it with 6 models, 80 GB, at START.)
  _MENU_CUSTOM=""; AI_MODELS=load-it-up
  case ${OLLAMA_MODELS:-} in
    "$(_menu_models small)") AI_MODELS=small ;;
    "$(_menu_models medium)") AI_MODELS=medium ;;
    "$(_menu_models load-it-up)"|"") ;;
    *) _MENU_CUSTOM=$OLLAMA_MODELS; AI_MODELS=custom ;;
  esac
  _waiting 2>/dev/null || true
  printf '\e[?25l'
  while true; do
    _menu_draw "$cur" 0
    IFS= read -rsn1 k || k=q
    if [[ $k == $'\e' ]]; then IFS= read -rsn1 -t 0.05 k2 || k2=""; IFS= read -rsn1 -t 0.05 k3 || k3=""; k="$k$k2$k3"; fi
    case $k in
      $'\e[A'|w|k) ((cur > 0)) && cur=$((cur - 1)) ;;
      $'\e[B'|s|j) ((cur < n)) && cur=$((cur + 1)) ;;
      q|Q) printf '\e[?25h\n'; die "Setup cancelled from the menu." ;;
      ' '|'')
        if ((cur == n)); then
          [[ -z $k ]] || continue          # START needs Enter
          break
        fi
        local key=${_MENU_KEYS[$cur]}
        [[ $key == AI_MODELS && $ENABLE_AI != yes ]] && continue
        [[ $key == MACOS_VERSION && $ENABLE_MACOS != yes ]] && continue
        _menu_draw "$cur" 1; play phase; sleep 0.15
        _menu_flip "$key" ;;
    esac
  done
  printf '\e[?25h'
  _menu_barrel_run
  OLLAMA_MODELS=$(_menu_models "$AI_MODELS")
  {
    echo "# Written by the DonkeyBox setup menu $(date '+%Y-%m-%d %H:%M')"
    for k in ENABLE_WINDOWS ENABLE_MACOS MACOS_VERSION ENABLE_AI CABINET_PANEL; do printf '%s=%s\n' "$k" "${!k}"; done
    printf 'OLLAMA_MODELS="%s"\n' "$OLLAMA_MODELS"
  } >"$out"
  _resumed 2>/dev/null || true
  local mac=$ENABLE_MACOS ai=$ENABLE_AI
  [[ $mac == yes ]] && mac="yes ($MACOS_VERSION)"; [[ $ai == yes ]] && ai="yes ($AI_MODELS)"
  ok "Setup: Windows $ENABLE_WINDOWS, macOS $mac, AI $ai, side panel $CABINET_PANEL"
}
