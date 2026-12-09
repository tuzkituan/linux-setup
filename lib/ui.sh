# shellcheck shell=bash
# Presentation layer: colours, message helpers, prompts and the step picker.

if [[ -t 1 && -z ${NO_COLOR:-} && ${TERM:-dumb} != "dumb" ]]; then
  C_RESET=$'\033[0m'; C_BOLD=$'\033[1m';   C_DIM=$'\033[2m'
  C_RED=$'\033[31m';  C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
  C_BLUE=$'\033[34m'; C_CYAN=$'\033[36m';  C_GREY=$'\033[90m'
else
  C_RESET=''; C_BOLD=''; C_DIM=''; C_RED=''; C_GREEN=''
  C_YELLOW=''; C_BLUE=''; C_CYAN=''; C_GREY=''
fi

if [[ ${LANG:-} == *UTF-8* || ${LC_ALL:-} == *UTF-8* ]]; then
  S_OK="✔"; S_BAD="✘"; S_SKIP="–"; S_DOT="•"; S_ARROW="➜"
  S_PTR="❯"; S_ON="◉"; S_OFF="○"; S_HR="─"; S_UPDOWN="↑↓"
else
  S_OK="[ok]"; S_BAD="[!!]"; S_SKIP="[--]"; S_DOT="*"; S_ARROW="->"
  S_PTR=">"; S_ON="[x]"; S_OFF="[ ]"; S_HR="-"; S_UPDOWN="up/down"
fi

# Every message also lands in the log file once logging is initialised.
_tolog() {
  [[ -n ${LOG:-} && -e ${LOG:-} ]] || return 0
  printf '%s %s\n' "$(date +%H:%M:%S)" "$1" >>"$LOG"
}

say()   { printf '%s\n' "$*"; _tolog "$*"; }
info()  { printf '%s%s%s %s\n' "$C_BLUE" "$S_DOT" "$C_RESET" "$*"; _tolog "INFO  $*"; }
ok()    { printf '%s%s%s %s\n' "$C_GREEN" "$S_OK" "$C_RESET" "$*"; _tolog "OK    $*"; }
warn()  { printf '%s%s%s %s\n' "$C_YELLOW" "!" "$C_RESET" "$*" >&2; _tolog "WARN  $*"; }
err()   { printf '%s%s%s %s\n' "$C_RED" "$S_BAD" "$C_RESET" "$*" >&2; _tolog "ERROR $*"; }
dim()   { printf '%s%s%s\n' "$C_DIM" "$*" "$C_RESET"; _tolog "      $*"; }

die() { err "$*"; exit 1; }

# Terminal width, capped at 100. Asks the terminal itself, so it is right even
# inside $(...), where stdout is a pipe.
_term_cols() {
  local w=${COLUMNS:-0}
  ((w > 0)) || w=$(stty size 2>/dev/null </dev/tty | awk '{print $2}')
  ((w > 0)) 2>/dev/null || w=$(tput cols 2>/dev/null || echo 72)
  ((w > 100)) && w=100
  echo "$w"
}

_rule() {
  local n=$1 line
  ((n > 0)) || return 0
  printf -v line '%*s' "$n" ''
  printf '%s' "${line// /$S_HR}"
}

hr() {
  printf '%s%s%s\n' "$C_GREY" "$(_rule "$(_term_cols)")" "$C_RESET"
}

# "── Title ─────────" on one line.
section() {
  local title="$*" w; w=$(_term_cols)
  printf '\n%s%s%s %s%s%s %s%s\n' "$C_GREY" "$(_rule 2)" "$C_RESET" \
    "$C_BOLD$C_CYAN" "$title" "$C_RESET" "$C_GREY$(_rule $((w - ${#title} - 4)))" "$C_RESET"
}

# The first thing an interactive run shows.
banner() {
  local extra=""
  ((${DRY_RUN:-0})) && extra=" ${C_GREY}·${C_RESET} ${C_YELLOW}dry run${C_RESET}"
  printf '\n  %slinux-setup%s %s·%s %s%s%s%s\n' "$C_BOLD" "$C_RESET" "$C_GREY" "$C_RESET" \
    "$C_DIM" "$DISTRO_PRETTY" "$C_RESET" "$extra" >&2
}

# --- interactive widgets ----------------------------------------------------
# Everything here draws on stderr: answers come back through $(...), where
# stdout is a pipe, and stderr is still the terminal.

_cursor_hide() { [[ -t 2 ]] && printf '\e[?25l' >&2; return 0; }
_cursor_show() { [[ -t 2 ]] && printf '\e[?25h' >&2; return 0; }

# Ctrl+C while a widget has the cursor hidden must not leave it hidden.
_tui_begin() { _cursor_hide; trap '_cursor_show; printf "\n" >&2; exit 130' INT; }
_tui_end()   { _cursor_show; trap - INT; }

# One key press: up, down, space, enter, esc, other (a key sequence we do not
# use), or the character itself. With a timeout in seconds, prints "none" when
# no key came in time.
#
# Arrow keys arrive as ESC [ A. Over a slow link the bytes after ESC can come
# late, so the rest of a sequence is read up to its final letter with a
# generous wait; a lone ESC is reported as esc and nothing treats that as quit.
_read_key() {
  local k c seq="" t=${1:-}
  if [[ -n $t ]]; then
    IFS= read -rsn1 -t "$t" k </dev/tty || { echo none; return; }
  else
    # A failed read (interrupted, no terminal) is not a key press.
    IFS= read -rsn1 k </dev/tty || { sleep 0.05; echo none; return; }
  fi
  case $k in
    $'\e')
      IFS= read -rsn1 -t 0.3 c </dev/tty || { echo esc; return; }
      if [[ $c == '[' || $c == O ]]; then
        while IFS= read -rsn1 -t 0.3 c </dev/tty; do
          seq+=$c
          [[ $c == [a-zA-Z~] ]] && break
        done
      fi
      case $seq in
        A|*\;*A) echo up ;;
        B|*\;*B) echo down ;;
        *)       echo other ;;
      esac ;;
    '')  echo enter ;;
    ' ') echo space ;;
    k)   echo up ;;
    j)   echo down ;;
    *)   printf '%s\n' "$k" ;;
  esac
}

# Replace the block drawn last time (prev rows) with new text, without
# flicker: go back up and overwrite line by line (clearing only each line's
# tail), clear whatever is left below, and send it all in one write. The
# ?2026 codes ask terminals that support synchronized output to show the frame
# at once; others ignore them.
_redraw() {
  local prev=$1 text=$2 out="" line
  if [[ ! -t 2 ]]; then printf '%s\n' "$text" >&2; return 0; fi
  out=$'\e[?2026h'
  ((prev > 0)) && out+=$'\e['"${prev}A"$'\r'
  while IFS= read -r line; do
    out+="$line"$'\e[K\n'
  done <<<"$text"
  out+=$'\e[J\e[?2026l'
  printf '%s' "$out" >&2
}

# The one-line record a widget leaves behind once answered.
_answered() {
  printf '%s%s%s %s  %s%s%s\n' "$C_GREEN" "$S_OK" "$C_RESET" "$1" "$C_CYAN" "$2" "$C_RESET" >&2
}

# Arrow-key single choice. Each option is "value|description". Prints the
# chosen value on stdout.
ask_choice() {
  local label=$1 default=$2; shift 2
  local -a opts=("$@")
  local i cur=0 key text prev=0 COLUMNS
  COLUMNS=$(_term_cols)
  for i in "${!opts[@]}"; do [[ ${opts[$i]%%|*} == "$default" ]] && cur=$i; done

  _tui_begin
  while true; do
    text="${C_YELLOW}?${C_RESET} ${C_BOLD}${label}${C_RESET}"
    for i in "${!opts[@]}"; do
      local v=${opts[$i]%%|*} d=${opts[$i]#*|}
      if ((i == cur)); then
        text+=$'\n'"  ${C_CYAN}${S_PTR} ${C_BOLD}${v}${C_RESET}"
      else
        text+=$'\n'"    ${v}"
      fi
      [[ -n $d ]] && text+="  ${C_GREY}${d}${C_RESET}"
    done
    _redraw "$prev" "$text"
    prev=$(_screen_rows "$text")
    case $(_read_key) in
      up)    ((cur > 0)) && cur=$((cur - 1)) ;;
      down)  ((cur < ${#opts[@]} - 1)) && cur=$((cur + 1)) ;;
      enter) break ;;
    esac
  done
  ((prev > 0)) && [[ -t 2 ]] && printf '\e[%dA\e[J' "$prev" >&2
  _tui_end
  _answered "$label" "${opts[$cur]%%|*}"
  printf '%s' "${opts[$cur]%%|*}"
}

# Free-text prompt; Enter keeps the default. Asks again until it gets
# something, then collapses to one answered line.
ask_value() {
  local label=$1 default=${2:-} reply line COLUMNS
  COLUMNS=$(_term_cols)
  while true; do
    line="${C_YELLOW}?${C_RESET} ${C_BOLD}${label}${C_RESET}"
    [[ -n $default ]] && line+=" ${C_GREY}(${default})${C_RESET}"
    line+=" "
    printf '%s' "$line" >&2
    IFS= read -r reply </dev/tty || reply=""
    reply=${reply:-$default}
    [[ -t 2 ]] && printf '\e[%dA\e[J' "$(_screen_rows "$line$reply")" >&2
    [[ -n $reply ]] && break
  done
  _answered "$label" "$reply"
  printf '%s' "$reply"
}

# Yes/no prompt. Honours --yes by returning the default without asking.
confirm() {
  local prompt=$1 default=${2:-y} reply
  if [[ ${ASSUME_YES:-0} -eq 1 ]]; then
    [[ $default == y ]]
    return
  fi
  local hint="[Y/n]"; [[ $default == y ]] || hint="[y/N]"
  read -r -p "$(printf '%s?%s %s %s ' "$C_YELLOW" "$C_RESET" "$prompt" "$hint")" reply </dev/tty || reply=""
  reply=${reply:-$default}
  [[ ${reply,,} == y* ]]
}

# Shown when a step fails interactively. Echoes one of: retry skip shell abort
#
# The caller reads the answer with $(...), so the menu itself must go to stderr.
# Printing it on stdout would make the captured value "menu text + choice",
# which matches no case and spins the retry loop forever.
ask_failure_action() {
  local desc=$1 reply
  {
    printf '\n'
    printf '  %s%s%s  %s\n' "$C_RED$C_BOLD" "$S_ARROW What now?" "$C_RESET" "$desc"
    printf '     %s[r]%s retry   %s[s]%s skip   %s[e]%s shell (fix by hand, then re-verify)   %s[a]%s abort\n' \
      "$C_BOLD" "$C_RESET" "$C_BOLD" "$C_RESET" "$C_BOLD" "$C_RESET" "$C_BOLD" "$C_RESET"
  } >&2

  # No terminal to ask on (piped, cron, CI): skip rather than spin.
  if [[ ! -r /dev/tty ]]; then
    printf '     %sno terminal available - skipping%s\n' "$C_DIM" "$C_RESET" >&2
    echo skip; return
  fi

  while true; do
    printf '     choice [r/s/e/a]: ' >&2
    read -r reply </dev/tty || { echo skip; return; }
    case ${reply,,} in
      r|retry) echo retry; return ;;
      s|skip|"") echo skip; return ;;
      e|shell) echo shell; return ;;
      a|abort) echo abort; return ;;
      *) printf '     %sPick r, s, e or a.%s\n' "$C_DIM" "$C_RESET" >&2 ;;
    esac
  done
}

# Interactive step picker: arrow keys move, Space or Enter ticks a step, and
# the buttons under the list finish it. Reads MOD_ORDER / MOD_DESC /
# MOD_GROUP / SELECTED from the caller's scope and toggles SELECTED in place.
# picker [button word] [summary label]: the summary line left behind after the
# button is pressed; empty leaves nothing. Returns 1 when the user quits.
picker() {
  local btn=${1:-Run} summary=${2-Steps}
  local cur=0 prev=0 menu msg="" name COLUMNS
  local n=${#MOD_ORDER[@]}            # cursor n is Run, n + 1 is Quit
  _tui_begin
  while true; do
    COLUMNS=$(_term_cols)
    menu=$(_picker_menu "$cur" "$msg")
    _redraw "$prev" "$menu"
    prev=$(_screen_rows "$menu")
    msg=""
    case $(_read_key) in
      up)    ((cur > 0)) && cur=$((cur - 1)) ;;
      down)  ((cur < n + 1)) && cur=$((cur + 1)) ;;
      space|enter)
        if ((cur < n)); then
          _toggle $((cur + 1))
        elif ((cur == n)); then
          if (($(_selected_count) > 0)); then
            # Leave one line behind instead of the whole menu.
            [[ -t 2 ]] && printf '\e[%dA\e[J' "$prev" >&2
            _tui_end
            [[ -n $summary ]] && _answered "$summary" "$(_selected_names)"
            return 0
          fi
          msg="Nothing selected: tick at least one step first."
        else
          [[ -t 2 ]] && printf '\e[%dA\e[J' "$prev" >&2
          _tui_end; return 1
        fi ;;
      a) for name in "${MOD_ORDER[@]}"; do SELECTED[$name]=1; done ;;
      n) for name in "${MOD_ORDER[@]}"; do SELECTED[$name]=0; done ;;
      d) for name in "${MOD_ORDER[@]}"; do SELECTED[$name]=${MOD_DEFAULT[$name]}; done ;;
      b) for name in "${MOD_ORDER[@]}"; do
           [[ ${MOD_REQUIRED[$name]:-no} == yes ]] && SELECTED[$name]=1 || SELECTED[$name]=0
         done ;;
      r) cur=$n ;;                    # jump to the Run button
      q) [[ -t 2 ]] && printf '\e[%dA\e[J' "$prev" >&2; _tui_end; return 1 ;;
    esac
  done
}

_selected_names() {
  local name out=""
  for name in "${MOD_ORDER[@]}"; do [[ ${SELECTED[$name]} -eq 1 ]] && out+="${out:+, }$name"; done
  printf '%s' "$out"
}

_selected_count() {
  local name n=0
  for name in "${MOD_ORDER[@]}"; do [[ ${SELECTED[$name]} -eq 1 ]] && n=$((n + 1)); done
  echo "$n"
}

_picker_menu() {
  local cur=$1 msg=$2 i name last_group="" w=0 nw=0 d extra
  for name in "${MOD_ORDER[@]}"; do
    d=${MOD_DESC[$name]}; ((${#d} > w)) && w=${#d}
    ((${#name} > nw)) && nw=${#name}
  done

  printf '\n'
  for i in "${!MOD_ORDER[@]}"; do
    name=${MOD_ORDER[$i]}
    if [[ ${MOD_GROUP[$name]} != "$last_group" ]]; then
      [[ -n $last_group ]] && printf '\n'
      last_group=${MOD_GROUP[$name]}
      printf '  %s%s%s\n' "$C_GREY" "$last_group" "$C_RESET"
    fi
    local ptr=" " tick="$C_GREY$S_OFF$C_RESET" text=$C_DIM req=" "
    [[ ${SELECTED[$name]} -eq 1 ]] && { tick="$C_GREEN$S_ON$C_RESET"; text=""; }
    ((i == cur)) && { ptr="$C_CYAN$S_PTR$C_RESET"; text="$C_BOLD"; }
    # A required step that has been unticked still shows its marker, so it is
    # obvious what you are leaving out.
    [[ ${MOD_REQUIRED[$name]:-no} == yes ]] && req="$C_YELLOW*$C_RESET"
    extra=""
    [[ -n ${MOD_DONE[$name]:-} ]] && extra+="  ${C_GREEN}done${C_RESET}"
    [[ -n ${LAST_SECS[$name]:-} ]] && extra+="  ${C_GREY}$(fmt_est "${LAST_SECS[$name]}")${C_RESET}"
    printf '  %s %s%s %s%-*s%s  %s%-*s%s%s\n' "$ptr" "$tick" "$req" \
      "$text" "$w" "${MOD_DESC[$name]}" "$C_RESET" "$C_GREY" "$nw" "$name" "$C_RESET" "$extra"
  done

  # Buttons. The focused one is drawn reversed so it reads as pressed-to-be.
  local n=${#MOD_ORDER[@]} count est=0 unknown=0; count=$(_selected_count)
  for name in "${MOD_ORDER[@]}"; do
    [[ ${SELECTED[$name]} -eq 1 ]] || continue
    if [[ -n ${LAST_SECS[$name]:-} ]]; then est=$((est + LAST_SECS[$name])); else unknown=1; fi
  done
  local run=" ${btn:-Run} $count step$( ((count == 1)) || printf s)" quit=" Quit "
  ((est > 0)) && run+=", $(fmt_est "$est")$( ((unknown)) && printf '+')"
  run+=" "
  # Without colour the focused button keeps its brackets; the pointer marks it.
  local rev=$'\e[7m'
  [[ -z $C_RESET ]] && { rev=""; run="[$run]"; quit="[$quit]"; }
  if ((cur == n)); then
    run="$C_CYAN$S_PTR$C_RESET $rev$C_BOLD$C_GREEN$run$C_RESET"
  else
    [[ -n $rev ]] && run="[$run]"
    run="  $C_GREEN$run$C_RESET"
  fi
  if ((cur == n + 1)); then
    quit="$C_CYAN$S_PTR$C_RESET $rev$C_BOLD$quit$C_RESET"
  else
    [[ -n $rev ]] && quit="[$quit]"
    quit="  $C_GREY$quit$C_RESET"
  fi
  printf '\n  %s   %s\n' "$run" "$quit"

  printf '\n  %s%s move, space/enter tick, a all, n none, b base, d defaults, r go to Run, q quit%s' \
    "$C_GREY" "$S_UPDOWN" "$C_RESET"
  printf '   %s%s*%s required%s' "$C_GREY" "$C_YELLOW" "$C_GREY" "$C_RESET"
  [[ -n $msg ]] && printf '\n  %s!%s %s' "$C_YELLOW" "$C_RESET" "$msg"
  return 0
}

# Terminal rows a block of text takes, counting lines that wrap.
_screen_rows() {
  local cols=${COLUMNS:-80} line rows=0 esc=$'\e'
  ((cols > 0)) || cols=80
  local re="${esc}\\[[0-9;]*m"
  while IFS= read -r line; do
    # Strip colour codes in bash itself; a sed per line made every key press slow.
    while [[ $line =~ $re ]]; do line=${line/"${BASH_REMATCH[0]}"/}; done
    rows=$((rows + (${#line} > 0 ? (${#line} + cols - 1) / cols : 1)))
  done <<<"$1"
  echo "$rows"
}

_toggle() {
  local n=$1 name
  ((n >= 1 && n <= ${#MOD_ORDER[@]})) || return 1
  name=${MOD_ORDER[$((n - 1))]}
  SELECTED[$name]=$((1 - SELECTED[$name]))
}
