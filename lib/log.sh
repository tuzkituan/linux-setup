# shellcheck shell=bash
# Log file, the per-step status ledger, and the end-of-run report.
#
# Anything a step wants to hand back to the report goes through a FILE, never a
# shell variable: steps run inside a pipeline (`run_x | tee`), so they execute in
# a subshell and any array they touch would be discarded on return.

LOG_DIR="$ROOT/logs"
RUN_STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="$LOG_DIR/setup-$RUN_STAMP.log"
REPORT="$LOG_DIR/report-$RUN_STAMP.md"
TODO_FILE="$LOG_DIR/.todo-$RUN_STAMP"
NOTE_FILE="$LOG_DIR/.note-$RUN_STAMP"

declare -A STATUS_OF=()    # name -> OK | ALREADY | SKIPPED | FAILED | CANCELLED | DRY
declare -A DETAIL_OF=()    # name -> short explanation
declare -A ELAPSED_OF=()   # name -> seconds
declare -a RAN_ORDER=()

RUN_START=$SECONDS

log_init() {
  mkdir -p "$LOG_DIR"
  : >"$LOG"; : >"$TODO_FILE"; : >"$NOTE_FILE"
  {
    printf 'linux-setup run %s\n' "$RUN_STAMP"
    printf 'distro : %s (%s)\n' "${DISTRO:-?}" "${DISTRO_PRETTY:-?}"
    printf 'kernel : %s\n' "$(uname -r)"
    printf 'user   : %s\n' "$(id -un)"
    printf 'argv   : %s\n\n' "$*"
  } >>"$LOG"
  # Keep the last 20 runs, nothing more.
  # shellcheck disable=SC2012
  ls -1t "$LOG_DIR"/setup-*.log 2>/dev/null | tail -n +21 | while read -r old; do rm -f "$old"; done
  # Scratch files from runs that were killed before their trap could fire.
  # The trailing `|| true` is load-bearing: the loop's status is that of the
  # last test it ran, so under `set -e` a final file that is too new to delete
  # would abort the whole run - and which file comes last is up to find.
  find "$LOG_DIR" -maxdepth 1 -name '.todo-*' -o -maxdepth 1 -name '.note-*' 2>/dev/null \
    | while read -r old; do
        [[ $old == "$TODO_FILE" || $old == "$NOTE_FILE" ]] && continue
        [[ -n $(find "$old" -mmin +120 2>/dev/null) ]] && rm -f "$old"
      done || true
  return 0
}

# todo "text"  -> an action the user still has to perform by hand
# note "text"  -> informational, shown under "Notes" in the report
#
# Records are NUL-terminated, not newline-terminated: several of these span
# multiple lines (an SSH public key under its instruction, a two-line command),
# and splitting on newlines would turn one action into several checkboxes.
todo() { _append_once "$TODO_FILE" "$*"; _tolog "TODO  $*"; }
note() { _append_once "$NOTE_FILE" "$*"; _tolog "NOTE  $*"; }

# A step that is retried says the same thing again; keep each record once.
# Compared in bash because records can span lines, which grep cannot match.
_append_once() {
  local file=$1 text=$2 r
  if [[ -s $file ]]; then
    while IFS= read -r -d '' r; do [[ $r == "$text" ]] && return 0; done <"$file"
  fi
  printf '%s\0' "$text" >>"$file"
}

set_status() {
  local name=$1 status=$2 detail=${3:-}
  # A step run again (retry at the end) keeps its first place in the report.
  [[ -n ${STATUS_OF[$name]:-} ]] || RAN_ORDER+=("$name")
  STATUS_OF[$name]=$status
  DETAIL_OF[$name]=$detail
}

_status_badge() {
  case $1 in
    OK)      printf '%s%s OK     %s' "$C_GREEN" "$S_OK" "$C_RESET" ;;
    ALREADY) printf '%s%s ALREADY%s' "$C_GREY" "$S_OK" "$C_RESET" ;;
    SKIPPED) printf '%s%s SKIPPED%s' "$C_YELLOW" "$S_SKIP" "$C_RESET" ;;
    FAILED)  printf '%s%s FAILED %s' "$C_RED" "$S_BAD" "$C_RESET" ;;
    CANCELLED) printf '%s%s CANCEL %s' "$C_YELLOW" "$S_SKIP" "$C_RESET" ;;
    DRY)     printf '%s%s DRY-RUN%s' "$C_BLUE" "$S_DOT" "$C_RESET" ;;
    NA)      printf '%s%s N/A    %s' "$C_GREY" "$S_DOT" "$C_RESET" ;;
    *)       printf '  %s   ' "$1" ;;
  esac
}

_fmt_secs() {
  local s=$1
  if ((s < 60)); then printf '%ds' "$s"; else printf '%dm%02ds' "$((s / 60))" "$((s % 60))"; fi
}

print_report() {
  local name status failed=() total=$((SECONDS - RUN_START))

  section "Summary"
  if ((${#RAN_ORDER[@]} == 0)); then
    info "Nothing ran."
  fi
  for name in "${RAN_ORDER[@]}"; do
    status=${STATUS_OF[$name]}
    [[ $status == FAILED || $status == CANCELLED ]] && failed+=("$name")
    printf '  %s  %-22s %s%s%s\n' \
      "$(_status_badge "$status")" "$name" \
      "$C_DIM" "${DETAIL_OF[$name]:-${MOD_DESC[$name]:-}}" "$C_RESET"
  done

  local counts=""
  for status in OK ALREADY SKIPPED FAILED CANCELLED DRY NA; do
    local n=0
    # n=$((n+1)) rather than ((n++)): post-increment evaluates to the OLD value,
    # so the first bump from 0 returns exit status 1 and set -e aborts the
    # report half-written. Same reason everywhere else a counter is bumped.
    for name in "${RAN_ORDER[@]}"; do [[ ${STATUS_OF[$name]} == "$status" ]] && n=$((n + 1)); done
    ((n > 0)) && counts+="$n $status  "
  done
  printf '\n  %s%s%s in %s\n' "$C_BOLD" "${counts% }" "$C_RESET" "$(_fmt_secs "$total")"

  if [[ -s $TODO_FILE ]]; then
    section "Action required"
    local i=0 first rest
    while IFS= read -r -d '' line; do
      i=$((i + 1))
      first=${line%%$'\n'*}
      printf '  %s%2d.%s %s\n' "$C_YELLOW$C_BOLD" "$i" "$C_RESET" "$first"
      if [[ $line == *$'\n'* ]]; then
        rest=${line#*$'\n'}
        while IFS= read -r cont; do
          printf '      %s%s%s\n' "$C_DIM" "$cont" "$C_RESET"
        done <<<"$rest"
      fi
    done <"$TODO_FILE"
  fi

  if [[ -s $NOTE_FILE ]]; then
    section "Notes"
    while IFS= read -r -d '' line; do printf '  %s %s\n' "$S_DOT" "$line"; done <"$NOTE_FILE"
  fi

  if ((${#failed[@]} > 0)); then
    section "Retry the failures"
    printf '  %s./setup.sh --only %s%s\n' "$C_BOLD" "$(IFS=,; echo "${failed[*]}")" "$C_RESET"
  fi

  section "Files"
  printf '  log    %s\n' "$LOG"
  printf '  report %s\n' "$REPORT"

  _write_report_md
  printf '\n'
}

_write_report_md() {
  local name status
  {
    printf '# linux-setup report\n\n'
    printf -- '- **when**: %s\n' "$(date -Iseconds)"
    printf -- '- **distro**: %s (`%s`)\n' "${DISTRO_PRETTY:-?}" "${DISTRO:-?}"
    printf -- '- **elapsed**: %s\n' "$(_fmt_secs $((SECONDS - RUN_START)))"
    printf -- '- **log**: `%s`\n\n' "$LOG"

    printf '## Steps\n\n| Step | Status | Time | Detail |\n|---|---|---|---|\n'
    for name in "${RAN_ORDER[@]}"; do
      status=${STATUS_OF[$name]}
      printf '| `%s` | %s | %s | %s |\n' "$name" "$status" \
        "$(_fmt_secs "${ELAPSED_OF[$name]:-0}")" "${DETAIL_OF[$name]:-}"
    done

    if [[ -s $TODO_FILE ]]; then
      printf '\n## Action required\n\n'
      local first rest cont
      while IFS= read -r -d '' line; do
        first=${line%%$'\n'*}
        printf -- '- [ ] %s\n' "$first"
        # Continuation lines become an indented code block so keys and commands
        # stay inside the same checklist item and stay copy-pasteable.
        if [[ $line == *$'\n'* ]]; then
          rest=${line#*$'\n'}
          printf '\n'
          while IFS= read -r cont; do
            printf '      %s\n' "$(printf '%s' "$cont" | sed 's/^[[:space:]]*//')"
          done <<<"$rest"
          printf '\n'
        fi
      done <"$TODO_FILE"
    fi
    if [[ -s $NOTE_FILE ]]; then
      printf '\n## Notes\n\n'
      while IFS= read -r -d '' line; do printf -- '- %s\n' "$line"; done <"$NOTE_FILE"
    fi
  } >"$REPORT"
}
