# shellcheck shell=bash
# Live run view: one line per step, updated in place while the step runs in
# the background. Keys: c cancels the running step, e edits the steps still
# queued, p stops after the current step, l shows the step's output. Ctrl+C
# cancels the running step; twice within two seconds aborts the run.
#
# Used whenever the run has a terminal. Without one, run_step in setup.sh
# keeps the plain scrolling output.

# --- step durations, remembered between runs ---------------------------------

DUR_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/linux-setup/durations"
declare -A LAST_SECS=()

load_durations() {
  local n s
  [[ -r $DUR_FILE ]] || return 0
  while read -r n s; do
    [[ -n $n && $s =~ ^[0-9]+$ ]] && LAST_SECS[$n]=$s
  done <"$DUR_FILE"
  return 0
}

save_duration() {
  ((DRY_RUN)) && return 0
  LAST_SECS[$1]=$2
  mkdir -p "${DUR_FILE%/*}" 2>/dev/null || return 0
  local n
  for n in "${!LAST_SECS[@]}"; do printf '%s %s\n' "$n" "${LAST_SECS[$n]}"; done >"$DUR_FILE" 2>/dev/null || true
}

# "~40s" / "~3m"
fmt_est() {
  local s=$1
  if ((s < 60)); then printf '~%ds' "$s"; else printf '~%dm' $(((s + 30) / 60)); fi
}

# --- steps that are already set up -------------------------------------------

# Run every step's check once, before the picker, so steps that are already
# done start unticked and say so. --force skips this: everything stays as the
# defaults say.
mark_done_steps() {
  ((FORCE)) && return 0
  local name
  [[ -t 2 ]] && printf '  %sChecking what is already set up...%s' "$C_DIM" "$C_RESET" >&2
  for name in "${MOD_ORDER[@]}"; do
    declare -F "check_$name" >/dev/null || continue
    if "check_$name" >/dev/null 2>&1; then
      MOD_DONE[$name]=1
      SELECTED[$name]=0
      MOD_DEFAULT[$name]=0
    fi
  done
  [[ -t 2 ]] && printf '\r\e[K' >&2
  return 0
}

# --- the live runner -----------------------------------------------------------

declare -A LV_STATE=() LV_WHY=()   # queued running ok dry already failed cancelled skipped
declare -a LV_QUEUE=()
LV_PREV=0 LV_FRAME=0 LV_SHOWLOG=0 LV_STOP=0 LV_CANCEL=0 LV_LAST_INT=-10 LV_FINAL=0
LV_PID="" LV_LOG="" LV_NAME="" LV_STARTED=0

if [[ $S_HR == "─" ]]; then
  LV_SPIN=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
else
  LV_SPIN=('|' '/' '-' '\')
fi

# Ctrl+C: cancel the running step; a second one within two seconds aborts.
_live_int() {
  if ((SECONDS - LV_LAST_INT <= 2)); then LV_CANCEL=2; else LV_CANCEL=1; fi
  LV_LAST_INT=$SECONDS
}

_live_begin() {
  _cursor_hide
  LV_STTY=$(stty -g 2>/dev/null </dev/tty) || LV_STTY=""
  stty -echo 2>/dev/null </dev/tty || true
  trap _live_int INT
}

_live_end() {
  [[ -n ${LV_STTY:-} ]] && stty "$LV_STTY" 2>/dev/null </dev/tty
  _cursor_show
  trap - INT
}

# Wipe the live block so a prompt can use the screen, then draw it fresh
# underneath afterwards.
_live_clear() {
  ((LV_PREV > 0)) && printf '\e[%dA\e[J' "$LV_PREV" >&2
  LV_PREV=0
}

# Stop a step and everything it started. Children first, so nothing respawns;
# a sudo in the tree passes the signal on to the root command it runs.
_kill_tree() {
  local p=$1 c
  for c in $(pgrep -P "$p" 2>/dev/null); do _kill_tree "$c"; done
  kill -TERM "$p" 2>/dev/null || true
}

# TERM the tree, give it five seconds to exit, then KILL what is left.
_stop_step() {
  local pid=$1 i
  _kill_tree "$pid"
  for ((i = 0; i < 50; i++)); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  local c
  for c in $(pgrep -P "$pid" 2>/dev/null) "$pid"; do kill -KILL "$c" 2>/dev/null || true; done
}

_live_line() {
  local name=$1 cols=$2 w=$3 icon right colour=""
  local desc=${MOD_DESC[$name]}
  case ${LV_STATE[$name]} in
    queued)    icon="$C_GREY$S_OFF$C_RESET"; colour=$C_DIM
               right=${LAST_SECS[$name]:+$(fmt_est "${LAST_SECS[$name]}")} ;;
    running)   icon="$C_CYAN${LV_SPIN[$((LV_FRAME % ${#LV_SPIN[@]}))]}$C_RESET"; colour=$C_BOLD
               right="$(_fmt_secs $((SECONDS - LV_STARTED)))"
               [[ -n ${LAST_SECS[$name]:-} ]] && right+=" / $(fmt_est "${LAST_SECS[$name]}")" ;;
    ok)        icon="$C_GREEN$S_OK$C_RESET";  right=${LV_WHY[$name]} ;;
    dry)       icon="$C_BLUE$S_DOT$C_RESET";  right="dry run" ;;
    already)   icon="$C_GREY$S_OK$C_RESET";   colour=$C_DIM; right="already set up" ;;
    failed)    icon="$C_RED$S_BAD$C_RESET";   right="${C_RED}failed$C_RESET" ;;
    cancelled) icon="$C_YELLOW$S_SKIP$C_RESET"; right="${C_YELLOW}cancelled$C_RESET" ;;
    skipped)   icon="$C_GREY$S_SKIP$C_RESET"; colour=$C_DIM; right=${LV_WHY[$name]} ;;
  esac
  printf '  %s %s%-*s%s  %s%s%s\n' "$icon" "$colour" "$w" "$desc" "$C_RESET" "$C_GREY" "$right" "$C_RESET"

  # Under the running step: its latest output line, or the last few with l.
  if [[ ${LV_STATE[$name]} == running && -s $LV_LOG ]]; then
    local n=1 line esc=$'\e' re
    ((LV_SHOWLOG)) && n=8
    re="${esc}\\[[0-9;?]*[a-zA-Z]"
    while IFS= read -r line; do
      line=${line//$'\r'/}
      while [[ $line =~ $re ]]; do line=${line/"${BASH_REMATCH[0]}"/}; done
      line=${line#"${line%%[![:space:]]*}"}
      [[ -n $line ]] || continue
      ((${#line} > cols - 8)) && line="${line:0:$((cols - 9))}…"
      printf '      %s%s%s\n' "$C_GREY" "$line" "$C_RESET"
    done < <(tail -n "$n" "$LV_LOG" 2>/dev/null)
  fi
}

_live_draw() {
  local cols w=0 name d text done_n=0 total=${#LV_QUEUE[@]} COLUMNS
  cols=$(_term_cols); COLUMNS=$cols
  for name in "${LV_QUEUE[@]}"; do
    d=${MOD_DESC[$name]}; ((${#d} > w)) && w=${#d}
    case ${LV_STATE[$name]} in queued|running) ;; *) done_n=$((done_n + 1)) ;; esac
  done
  text=$(
    printf '\n'
    for name in "${LV_QUEUE[@]}"; do _live_line "$name" "$cols" "$w"; done
    printf '\n  %s%d of %d done%s' "$C_BOLD" "$done_n" "$total" "$C_RESET"
    ((LV_STOP)) && printf '   %sstopping after this step%s' "$C_YELLOW" "$C_RESET"
    ((LV_FINAL)) && exit 0
    printf '\n  %sc cancel step, e edit queue, p %s after this step, l %s output, ctrl+c twice abort%s' \
      "$C_GREY" "$( ((LV_STOP)) && echo "don't stop" || echo stop)" \
      "$( ((LV_SHOWLOG)) && echo hide || echo show)" "$C_RESET"
  )
  _redraw "$LV_PREV" "$text"
  LV_PREV=$(_screen_rows "$text")
  LV_FRAME=$((LV_FRAME + 1))
}

# e: untick queued steps to drop them. Reuses the picker on just those steps.
_live_edit_queue() {
  local name
  local -a MOD_ORDER=()
  for name in "${LV_QUEUE[@]}"; do
    [[ ${LV_STATE[$name]} == queued ]] && MOD_ORDER+=("$name")
  done
  if ((${#MOD_ORDER[@]} == 0)); then return 0; fi
  for name in "${MOD_ORDER[@]}"; do SELECTED[$name]=1; done
  _live_end
  if ! picker "Keep" ""; then
    for name in "${MOD_ORDER[@]}"; do SELECTED[$name]=1; done   # q: leave the queue alone
  fi
  _live_begin
  for name in "${MOD_ORDER[@]}"; do
    if [[ ${SELECTED[$name]} -eq 0 ]]; then
      LV_STATE[$name]=skipped; LV_WHY[$name]="removed from the queue"
      set_status "$name" SKIPPED "${MOD_DESC[$name]} - removed from the queue"
    fi
  done
}

# Run one step in the background and watch it. Returns 1 to abort the run.
_live_step() {
  local name=$1 desc=${MOD_DESC[$1]} started=$SECONDS rc attempt=0 key

  if ((FORCE == 0)) && declare -F "check_$name" >/dev/null && "check_$name" >/dev/null 2>&1; then
    LV_STATE[$name]=already
    ELAPSED_OF[$name]=0
    set_status "$name" ALREADY "$desc"
    return 0
  fi

  while true; do
    attempt=$((attempt + 1))
    LV_LOG=$(mktemp)
    LV_NAME=$name LV_STARTED=$SECONDS LV_CANCEL=0
    LV_STATE[$name]=running
    # Background jobs of a script ignore SIGINT, so Ctrl+C reaches only us.
    ( "run_$name" ) >"$LV_LOG" 2>&1 </dev/null &
    LV_PID=$!

    while kill -0 "$LV_PID" 2>/dev/null; do
      _live_draw
      key=$(_read_key 0.12)
      ((LV_CANCEL)) && key=c
      case $key in
        c) ((LV_CANCEL)) || LV_CANCEL=1; _stop_step "$LV_PID"; break ;;
        e) _live_clear; _live_edit_queue ;;
        p) LV_STOP=$((1 - LV_STOP)) ;;
        l) LV_SHOWLOG=$((1 - LV_SHOWLOG)) ;;
      esac
    done

    rc=0
    wait "$LV_PID" 2>/dev/null || rc=$?
    { printf '\n=== %s (attempt %d) ===\n' "$name" "$attempt"; cat "$LV_LOG"; } >>"$LOG"
    ELAPSED_OF[$name]=$((SECONDS - started))

    if ((LV_CANCEL)); then
      rm -f "$LV_LOG"
      LV_STATE[$name]=cancelled
      set_status "$name" CANCELLED "$desc - cancelled"
      local fix=""
      case $DISTRO in ubuntu|pop) fix=" If it was installing packages, finish them with: sudo dpkg --configure -a" ;; esac
      todo "Step '$name' was cancelled. Run it again with: ./setup.sh --only $name.$fix"
      if ((LV_CANCEL == 2)); then ABORTED=1; return 1; fi
      return 0
    fi

    # Same rule as run_step: success must also pass the step's own check.
    if ((rc == 0 && DRY_RUN == 0)) && declare -F "verify_$name" >/dev/null; then
      "verify_$name" >/dev/null 2>&1 || { rc=90; printf '%s reported success but its verification check failed\n' "$name" >>"$LOG"; }
    fi

    if ((rc == 0)); then
      rm -f "$LV_LOG"
      if ((DRY_RUN)); then
        LV_STATE[$name]=dry
        set_status "$name" DRY "$desc"
      else
        LV_STATE[$name]=ok; LV_WHY[$name]=$(_fmt_secs "${ELAPSED_OF[$name]}")
        set_status "$name" OK "$desc"
        save_duration "$name" "${ELAPSED_OF[$name]}"
      fi
      return 0
    fi

    LV_STATE[$name]=failed
    if ((ASSUME_YES)); then
      rm -f "$LV_LOG"
      if ((attempt <= 2)); then sleep $((attempt * 3)); continue; fi
      set_status "$name" FAILED "$desc - failed after $attempt attempts"
      return 0
    fi

    # Interactive: show the end of its output under the checklist and ask what
    # to do. Once answered, the panel goes away and the checklist carries on.
    _live_draw
    local panel choice COLUMNS; COLUMNS=$(_term_cols)
    panel=$(
      printf '\n  %s%s %s failed (exit %d)%s\n' "$C_RED" "$S_BAD" "$desc" "$rc" "$C_RESET"
      tail -n 12 "$LV_LOG" | sed "s/^/    ${C_GREY}/;s/\$/${C_RESET}/"
      printf '  %sfull log: %s%s\n' "$C_DIM" "$LOG" "$C_RESET"
    )
    printf '%s\n' "$panel" >&2
    rm -f "$LV_LOG"
    _live_end
    choice=$(ask_choice "What now?" retry "retry|Run it again" "skip|Leave it and go on" \
      "shell|Fix it by hand in a shell, then check again" "abort|Stop the run here")
    if [[ $choice == shell ]]; then
      LV_PREV=0
    else
      # checklist + panel + the one answered line ask_choice left behind
      LV_PREV=$((LV_PREV + $(_screen_rows "$panel") + 1))
      _live_clear
    fi
    _live_begin
    case $choice in
      retry) continue ;;
      shell)
        _live_end; _rescue_shell "$name"; _live_begin
        if declare -F "verify_$name" >/dev/null && "verify_$name" >/dev/null 2>&1; then
          LV_STATE[$name]=ok; LV_WHY[$name]="fixed by hand"
          set_status "$name" OK "$desc - fixed by hand"
          return 0
        fi
        continue ;;
      skip)
        LV_STATE[$name]=skipped; LV_WHY[$name]="skipped after failing"
        set_status "$name" SKIPPED "$desc - skipped after a failure"
        todo "Step '$name' was skipped after failing. Retry with: ./setup.sh --only $name"
        return 0 ;;
      abort)
        set_status "$name" FAILED "$desc - run aborted here"
        ABORTED=1
        return 1 ;;
    esac
  done
}

# run_live <step>...: run the steps with the live view.
run_live() {
  local name i
  LV_QUEUE=("$@") LV_PREV=0 LV_STOP=0 LV_FINAL=0
  for name in "${LV_QUEUE[@]}"; do LV_STATE[$name]=queued; LV_WHY[$name]=""; done

  _live_begin
  for ((i = 0; i < ${#LV_QUEUE[@]}; i++)); do
    name=${LV_QUEUE[$i]}
    [[ ${LV_STATE[$name]} == queued ]] || continue
    if ((LV_STOP)); then
      LV_STATE[$name]=skipped; LV_WHY[$name]="not run: stopped early"
      set_status "$name" SKIPPED "${MOD_DESC[$name]} - not run, the run was stopped early"
      continue
    fi
    _live_step "$name" || break
  done
  if ((ABORTED)); then
    for name in "${LV_QUEUE[@]}"; do
      [[ ${LV_STATE[$name]} == queued ]] || continue
      LV_STATE[$name]=skipped; LV_WHY[$name]="not run: aborted"
      set_status "$name" SKIPPED "${MOD_DESC[$name]} - not run, the run was aborted"
    done
  fi
  LV_FINAL=1
  _live_draw
  _live_end
  LV_PREV=0
  printf '\n' >&2
}
