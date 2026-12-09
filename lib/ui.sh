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
else
  S_OK="[ok]"; S_BAD="[!!]"; S_SKIP="[--]"; S_DOT="*"; S_ARROW="->"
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

hr() {
  local w=${COLUMNS:-0}
  [[ $w -gt 0 ]] || w=$(tput cols 2>/dev/null || echo 72)
  [[ $w -gt 100 ]] && w=100
  printf '%s%*s%s\n' "$C_GREY" "$w" '' "$C_RESET" | tr ' ' '-'
}

section() {
  printf '\n%s%s%s\n' "$C_BOLD$C_CYAN" "$*" "$C_RESET"
  hr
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

# Prompt with an optional default and, optionally, a list of allowed answers.
# Prints the answer on stdout, so the prompt itself goes to stderr; asks again
# until it gets something valid.
ask_value() {
  local prompt=$1 default=${2:-} choices=${3:-} reply hint=""
  [[ -n $choices ]] && hint=" (${choices// //})"
  [[ -n $default ]] && hint+=" ${C_DIM}[$default]${C_RESET}"
  while true; do
    printf '%s?%s %s%s: ' "$C_YELLOW" "$C_RESET" "$prompt" "$hint" >&2
    read -r reply </dev/tty || reply=""
    reply=${reply:-$default}
    [[ -n $reply ]] || continue
    if [[ -n $choices ]]; then
      reply=${reply,,}
      [[ " $choices " == *" $reply "* ]] || { printf '  %sPick one of: %s%s\n' "$C_DIM" "$choices" "$C_RESET" >&2; continue; }
    fi
    printf '%s' "$reply"; return 0
  done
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

# Interactive step picker. Reads MOD_ORDER / MOD_DESC / MOD_GROUP / SELECTED
# from the caller's scope and toggles SELECTED in place. Each redraw replaces
# the previous menu instead of printing a new one below it.
picker() {
  local input n name tok menu msgs="" drawn=0 COLUMNS
  while true; do
    # Read the width here: inside $(...) stdout is a pipe, so tput there
    # cannot see the terminal. hr and _screen_rows both use COLUMNS.
    COLUMNS=$(tput cols 2>/dev/null || echo 80)
    menu=$(_picker_menu)
    ((drawn > 0)) && [[ -t 1 ]] && printf '\e[%dA\e[J' "$drawn"
    printf '%s\n' "$menu"
    [[ -n $msgs ]] && printf '%s\n' "$msgs"
    read -r -p "> " input </dev/tty || input=q
    drawn=$(( $(_screen_rows "$menu") + $(_screen_rows "> $input") ))
    [[ -n $msgs ]] && drawn=$((drawn + $(_screen_rows "$msgs")))
    msgs=""

    case ${input,,} in
      q|quit) return 1 ;;
      r|run|"") return 0 ;;
      a|all)   for name in "${MOD_ORDER[@]}"; do SELECTED[$name]=1; done; continue ;;
      n|none)  for name in "${MOD_ORDER[@]}"; do SELECTED[$name]=0; done; continue ;;
      d|def*)  for name in "${MOD_ORDER[@]}"; do SELECTED[$name]=${MOD_DEFAULT[$name]}; done; continue ;;
      b|base)  for name in "${MOD_ORDER[@]}"; do
                 [[ ${MOD_REQUIRED[$name]:-no} == yes ]] && SELECTED[$name]=1 || SELECTED[$name]=0
               done; continue ;;
    esac

    for tok in $input; do
      if [[ $tok =~ ^([0-9]+)-([0-9]+)$ ]]; then
        for ((n = BASH_REMATCH[1]; n <= BASH_REMATCH[2]; n++)); do
          _toggle "$n" || msgs+="${msgs:+$'\n'}${C_YELLOW}!${C_RESET} no step $n"
        done
      elif [[ $tok =~ ^[0-9]+$ ]]; then
        _toggle "$tok" || msgs+="${msgs:+$'\n'}${C_YELLOW}!${C_RESET} no step $tok"
      else
        msgs+="${msgs:+$'\n'}${C_YELLOW}!${C_RESET} ignored: $tok"
      fi
    done
  done
}

_picker_menu() {
  local i name last_group=""
  printf '\n%sChoose what to run%s  %s(%s detected)%s\n' \
    "$C_BOLD" "$C_RESET" "$C_DIM" "$DISTRO_PRETTY" "$C_RESET"
  hr
  for i in "${!MOD_ORDER[@]}"; do
    name=${MOD_ORDER[$i]}
    if [[ ${MOD_GROUP[$name]} != "$last_group" ]]; then
      last_group=${MOD_GROUP[$name]}
      printf '  %s%s%s\n' "$C_GREY" "$last_group" "$C_RESET"
    fi
    local mark="   " colour=$C_DIM req=" "
    if [[ ${SELECTED[$name]} -eq 1 ]]; then mark="[x]"; colour=$C_RESET; else mark="[ ]"; fi
    # A required step that has been unticked still shows its marker, so it is
    # obvious what you are leaving out.
    [[ ${MOD_REQUIRED[$name]:-no} == yes ]] && req="${C_YELLOW}*${C_RESET}"
    printf '   %s%2d %s%s %s%s%s %s%s%s\n' "$colour" "$((i + 1))" "$mark" "$req" \
      "$C_BOLD" "${MOD_DESC[$name]}" "$C_RESET" "$C_GREY" "($name)" "$C_RESET"
  done
  hr
  printf '  %s%s*%s marks the required base - do those first on a fresh install%s\n' \
    "$C_DIM" "$C_YELLOW" "$C_DIM" "$C_RESET"
  printf '  %stoggle:%s numbers or ranges (e.g. 1 4 7-9)   %sa%s all   %sn%s none   %sd%s defaults   %sb%s base only\n' \
    "$C_DIM" "$C_RESET" "$C_BOLD" "$C_RESET" "$C_BOLD" "$C_RESET" "$C_BOLD" "$C_RESET" "$C_BOLD" "$C_RESET"
  printf '  %sr%s run selected   %sq%s quit\n' "$C_BOLD" "$C_RESET" "$C_BOLD" "$C_RESET"
}

# Terminal rows a block of text takes, counting lines that wrap.
_screen_rows() {
  local cols=${COLUMNS:-80} line rows=0 esc=$'\e'
  ((cols > 0)) || cols=80
  while IFS= read -r line; do
    line=$(sed "s/${esc}\[[0-9;]*m//g" <<<"$line")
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
