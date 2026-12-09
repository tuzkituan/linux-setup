#!/usr/bin/env bash
#
# linux-setup - rebuild a working dev machine after an OS reinstall.
# Supports Fedora, Ubuntu, Pop!_OS and Arch.
#
#   ./setup.sh                 pick steps interactively
#   ./setup.sh --all --yes     unattended, everything
#   ./setup.sh --help          full usage
#
set -euo pipefail
# IFS is deliberately left at its default. Several places rely on splitting on
# spaces: pkg_map returns multi-package strings, and mod_inputs is a space
# separated list. A restricted IFS also makes "$*" join arguments with newlines, which
# mangles every log line.

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# --- defaults, overridable from config/setup.conf -------------------------
# Choices and identities stay empty here: whatever is still empty when a step
# that needs it runs is asked for (see collect_inputs).
GIT_ACCOUNTS="${GIT_ACCOUNTS:-}"
GIT_PERSONAL_NAME="${GIT_PERSONAL_NAME:-}"
GIT_PERSONAL_EMAIL="${GIT_PERSONAL_EMAIL:-}"
GIT_WORK_NAME="${GIT_WORK_NAME:-}"
GIT_WORK_EMAIL="${GIT_WORK_EMAIL:-}"
GIT_EDITOR_CMD="${GIT_EDITOR_CMD:-}"
SSH_HOST_WORK="${SSH_HOST_WORK:-}"
SSH_HOST_PERSONAL="${SSH_HOST_PERSONAL:-}"
SSH_UPLOAD_KEYS="${SSH_UPLOAD_KEYS:-}"
SHELL_CHOICE="${SHELL_CHOICE:-}"
OH_MY_ZSH="${OH_MY_ZSH:-}"
UBUNTU_MIRROR="${UBUNTU_MIRROR:-}"
WORK_DIR="${WORK_DIR:-$HOME/projects/work}"
PERSONAL_DIR="${PERSONAL_DIR:-$HOME/projects/personal}"
BACKUP_BUNDLE="${BACKUP_BUNDLE:-}"

DRY_RUN=0
ASSUME_YES=0
FORCE=0
SELECT_ALL=0
REQUIRED_ONLY=0
ONLY_LIST=""
SKIP_LIST=""
COMMAND="run"

# --- libraries ------------------------------------------------------------
# shellcheck source=lib/ui.sh
source "$ROOT/lib/ui.sh"
# shellcheck source=lib/distro.sh
source "$ROOT/lib/distro.sh"
# shellcheck source=lib/util.sh
source "$ROOT/lib/util.sh"

[[ -f $ROOT/config/setup.conf ]] && { set +u; source "$ROOT/config/setup.conf"; set -u; }

# shellcheck source=lib/log.sh
source "$ROOT/lib/log.sh"
# shellcheck source=lib/live.sh
source "$ROOT/lib/live.sh"
# shellcheck source=lib/pkg.sh
source "$ROOT/lib/pkg.sh"
# shellcheck source=lib/backup.sh
source "$ROOT/lib/backup.sh"

# --- module registry ------------------------------------------------------
declare -a MOD_ORDER=()
declare -A MOD_DESC=() MOD_GROUP=() MOD_DEFAULT=() MOD_DISTROS=() MOD_FILE=()
declare -A MOD_REQUIRED=() MOD_INPUTS=() MOD_DONE=()
declare -A SELECTED=()

load_modules() {
  local f
  # Required steps are collected separately so they always sort to the front,
  # ahead of everything optional, whatever their filename prefix.
  local -a req=() opt=()

  for f in "$ROOT"/modules/*.sh; do
    [[ -e $f ]] || continue
    mod_name=""; mod_desc=""; mod_group="Other"; mod_default="on"
    mod_required="no"; mod_distros="fedora ubuntu pop arch"; mod_inputs=""
    # shellcheck disable=SC1090
    source "$f"
    [[ -n $mod_name ]] || { warn "module without mod_name, ignored: ${f##*/}"; continue; }

    # Steps that do not apply to the running distro never enter the registry.
    if [[ " $mod_distros " != *" $DISTRO "* ]]; then
      continue
    fi

    MOD_REQUIRED[$mod_name]=$mod_required
    if [[ $mod_required == yes ]]; then req+=("$mod_name"); else opt+=("$mod_name"); fi
    MOD_DESC[$mod_name]=$mod_desc
    MOD_GROUP[$mod_name]=$mod_group
    MOD_FILE[$mod_name]=$f
    MOD_INPUTS[$mod_name]=$mod_inputs

    # config/setup.conf gets the final say on the default selection.
    local cfg="DEFAULT_$mod_name"
    if [[ -n ${!cfg:-} ]]; then
      MOD_DEFAULT[$mod_name]=${!cfg}
    else
      [[ $mod_default == on ]] && MOD_DEFAULT[$mod_name]=1 || MOD_DEFAULT[$mod_name]=0
    fi
    SELECTED[$mod_name]=${MOD_DEFAULT[$mod_name]}
  done

  MOD_ORDER=("${req[@]}" "${opt[@]}")
  ((${#MOD_ORDER[@]} > 0)) || die "No modules found in $ROOT/modules/"
}

# Names of every step marked required, in run order.
required_steps() {
  local n
  for n in "${MOD_ORDER[@]}"; do
    [[ ${MOD_REQUIRED[$n]} == yes ]] && printf '%s\n' "$n"
  done
}

module_exists() { [[ -n ${MOD_DESC[$1]:-} ]]; }

# --- CLI ------------------------------------------------------------------

usage() {
  cat <<EOF
${C_BOLD}linux-setup${C_RESET} - post-install setup for Fedora / Ubuntu / Pop!_OS / Arch

${C_BOLD}USAGE${C_RESET}
  ./setup.sh [options]            interactive step picker (default)
  ./setup.sh <command> [args]

${C_BOLD}COMMANDS${C_RESET}
  run                 run the selected steps (default)
  doctor              report what is installed; changes nothing
  backup [--out F]    encrypt SSH keys + git identity to a bundle (do this BEFORE a reinstall)
  restore <file>      restore that bundle on a fresh install

${C_BOLD}OPTIONS${C_RESET}
  -a, --all           select every step
  -b, --base          select only the required base steps
  -o, --only a,b,c    run only these steps
  -s, --skip a,b,c    run everything except these
  -y, --yes           unattended: no prompts, retry twice then continue
  -n, --dry-run       print what would happen, change nothing
  -f, --force         re-run steps even if they look already done
  -l, --list          list steps for this distro and exit
  -h, --help          this text

${C_BOLD}EXAMPLES${C_RESET}
  ./setup.sh --list
  ./setup.sh --dry-run --all
  ./setup.sh --only git,ssh
  ./setup.sh --all --yes
  ./setup.sh backup --out ~/Dropbox/machine.tar.gz.gpg
EOF
}

parse_args() {
  local out=""
  while (($# > 0)); do
    case $1 in
      run|doctor|backup|restore) COMMAND=$1; shift ;;
      -a|--all)     SELECT_ALL=1; shift ;;
      -b|--base|--required) REQUIRED_ONLY=1; shift ;;
      -o|--only)    ONLY_LIST=${2:-}; shift 2 ;;
      -s|--skip)    SKIP_LIST=${2:-}; shift 2 ;;
      -y|--yes)     ASSUME_YES=1; shift ;;
      -n|--dry-run) DRY_RUN=1; shift ;;
      -f|--force)   FORCE=1; shift ;;
      -l|--list)    COMMAND=list; shift ;;
      -h|--help)    usage; exit 0 ;;
      --out)        out=${2:-}; shift 2 ;;
      --*)          die "Unknown option: $1  (try --help)" ;;
      *)            ARG_REST+=("$1"); shift ;;
    esac
  done
  BACKUP_OUT=$out
}

apply_selection() {
  local name
  if [[ -n $ONLY_LIST ]]; then
    for name in "${MOD_ORDER[@]}"; do SELECTED[$name]=0; done
    local IFS=,
    for name in $ONLY_LIST; do
      module_exists "$name" || die "Unknown step '$name'. Run ./setup.sh --list to see the valid names."
      SELECTED[$name]=1
    done
  elif ((REQUIRED_ONLY)); then
    for name in "${MOD_ORDER[@]}"; do
      [[ ${MOD_REQUIRED[$name]} == yes ]] && SELECTED[$name]=1 || SELECTED[$name]=0
    done
  elif ((SELECT_ALL)); then
    for name in "${MOD_ORDER[@]}"; do SELECTED[$name]=1; done
  fi

  if [[ -n $SKIP_LIST ]]; then
    local IFS=,
    for name in $SKIP_LIST; do
      module_exists "$name" || die "Unknown step '$name'. Run ./setup.sh --list to see the valid names."
      SELECTED[$name]=0
    done
  fi
}

list_steps() {
  section "Steps available on $DISTRO_PRETTY"
  local name last=""
  for name in "${MOD_ORDER[@]}"; do
    [[ ${MOD_GROUP[$name]} != "$last" ]] && { last=${MOD_GROUP[$name]}; printf '\n  %s%s%s\n' "$C_GREY" "$last" "$C_RESET"; }
    local def="off"; [[ ${MOD_DEFAULT[$name]} -eq 1 ]] && def="on "
    local req=" "; [[ ${MOD_REQUIRED[$name]} == yes ]] && req="*"
    printf '   %s%-12s%s %s%s%s  %s\n' \
      "$C_BOLD" "$name" "$C_RESET" "$C_DIM" "[$def]$req" "$C_RESET" "${MOD_DESC[$name]}"
  done
  printf '\n'
}

# --- inputs ---------------------------------------------------------------

# What each variable a module can list in mod_inputs looks like as a question:
# its label, the allowed answers (none = free text), and a suggestion taken
# from what an earlier run left behind, or a sensible default.
input_label() {
  local who="Git"
  [[ ${GIT_ACCOUNTS:-} == 2 ]] && who="Personal git"
  case $1 in
    GIT_ACCOUNTS)       echo "Git accounts" ;;
    GIT_PERSONAL_NAME)  echo "$who name" ;;
    GIT_PERSONAL_EMAIL) echo "$who email" ;;
    GIT_WORK_NAME)      echo "Work git name" ;;
    GIT_WORK_EMAIL)     echo "Work git email" ;;
    GIT_EDITOR_CMD)     echo "Commit editor" ;;
    SSH_HOST_PERSONAL)  echo "Personal SSH alias" ;;
    SSH_HOST_WORK)      echo "Work SSH alias" ;;
    SSH_UPLOAD_KEYS)    echo "Upload SSH key with gh" ;;
    SHELL_CHOICE)       echo "Login shell" ;;
    OH_MY_ZSH)          echo "Install oh-my-zsh" ;;
    UBUNTU_MIRROR)      echo "Ubuntu mirror" ;;
    *)                  echo "$1" ;;
  esac
}

# One "value|description" per line; no output means a free-text answer.
input_choices() {
  case $1 in
    GIT_ACCOUNTS)    printf '%s\n' "1|One identity" "2|Personal + work, picked by clone URL" ;;
    SHELL_CHOICE)    printf '%s\n' "zsh|" "bash|" "fish|nvm needs a plugin here" ;;
    OH_MY_ZSH)       printf '%s\n' "yes|Themes and plugins" "no|Plain zsh" ;;
    SSH_UPLOAD_KEYS) printf '%s\n' "yes|Only when gh is signed in" "no|Add it on github.com yourself" ;;
    UBUNTU_MIRROR)   printf '%s\n' "stock|Keep archive.ubuntu.com" \
                       "list|First reachable of UBUNTU_MIRRORS" "url|Enter a mirror URL" ;;
  esac
}

# Questions that only make sense after an earlier answer.
input_applies() {
  case $1 in
    GIT_WORK_NAME|GIT_WORK_EMAIL|SSH_HOST_PERSONAL|SSH_HOST_WORK) [[ $GIT_ACCOUNTS == 2 ]] ;;
    OH_MY_ZSH) [[ $SHELL_CHOICE == zsh ]] ;;
    *) return 0 ;;
  esac
}

input_suggestion() {
  local v=""
  case $1 in
    GIT_ACCOUNTS)       [[ -f $HOME/.gitconfig-work ]] && v=2 || v=1 ;;
    GIT_PERSONAL_NAME)  v=$(git config --file "$HOME/.gitconfig-personal" user.name 2>/dev/null ||
                            git config --global user.name 2>/dev/null) ;;
    GIT_PERSONAL_EMAIL) v=$(git config --file "$HOME/.gitconfig-personal" user.email 2>/dev/null ||
                            git config --global user.email 2>/dev/null) ;;
    GIT_WORK_NAME)      v=$(git config --file "$HOME/.gitconfig-work" user.name 2>/dev/null) ;;
    GIT_WORK_EMAIL)     v=$(git config --file "$HOME/.gitconfig-work" user.email 2>/dev/null) ;;
    GIT_EDITOR_CMD)     v=$(git config --global core.editor 2>/dev/null) ||
                          { have_cmd code && v="code --wait" || v=nano; } ;;
    SSH_HOST_PERSONAL)  v=github.com-personal ;;
    SSH_HOST_WORK)      v=github.com-work ;;
    SSH_UPLOAD_KEYS)    v=yes ;;
    SHELL_CHOICE)       v=${SHELL##*/}; [[ " zsh bash fish " == *" $v "* ]] || v=zsh ;;
    OH_MY_ZSH)          v=yes ;;
    UBUNTU_MIRROR)      v=stock ;;
  esac
  printf '%s' "$v"
}

# Fill every variable the steps about to run need and nobody set. Asked once,
# up front, so the run itself never stops for typing. Unattended runs take the
# suggestion or stop with a list of what is missing.
collect_inputs() {
  local name var value
  local -a needed=() missing=()
  for name in "${MOD_ORDER[@]}"; do
    [[ ${SELECTED[$name]} -eq 1 ]] || continue
    ((FORCE == 0)) && declare -F "check_$name" >/dev/null && "check_$name" 2>/dev/null && continue
    for var in ${MOD_INPUTS[$name]}; do
      [[ -z ${!var:-} && " ${needed[*]} " != *" $var "* ]] && needed+=("$var")
    done
  done
  ((${#needed[@]} > 0)) || return 0

  local interactive=0
  ((ASSUME_YES == 0)) && [[ -r /dev/tty ]] && interactive=1
  ((interactive)) && section "Setup choices"
  local -a opts
  for var in "${needed[@]}"; do
    input_applies "$var" || continue
    value=$(input_suggestion "$var")
    if ((interactive)); then
      mapfile -t opts < <(input_choices "$var")
      if ((${#opts[@]} > 0)); then
        value=$(ask_choice "$(input_label "$var")" "$value" "${opts[@]}")
      else
        value=$(ask_value "$(input_label "$var")" "$value")
      fi
      # A mirror given by URL is asked for as text.
      [[ $var == UBUNTU_MIRROR && $value == url ]] && value=$(ask_value "Mirror URL" "")
    fi
    if [[ -n $value ]]; then
      printf -v "$var" '%s' "$value"
    else
      missing+=("$var")
    fi
  done
  ((${#missing[@]} == 0)) ||
    die "Missing: ${missing[*]}. Set them in config/setup.conf or the environment (e.g. ${missing[0]}=... ./setup.sh --yes)."
}

# --- the runner -----------------------------------------------------------

# Run one step, wrapped in logging, verification and the retry/skip prompt.
run_step() {
  local name=$1 desc=${MOD_DESC[$1]}
  local started=$SECONDS rc=0

  # Already satisfied? Say so and move on - this is what makes re-runs cheap.
  if ((FORCE == 0)) && declare -F "check_$name" >/dev/null && "check_$name" 2>/dev/null; then
    ELAPSED_OF[$name]=0
    set_status "$name" ALREADY "$desc"
    printf '  %s  %-22s %s%s%s\n' "$(_status_badge ALREADY)" "$name" "$C_DIM" "$desc" "$C_RESET"
    return 0
  fi

  section "[$STEP_NO/$STEP_TOTAL] $desc"
  local attempt=0
  while true; do
    attempt=$((attempt + 1))
    rc=0
    set +e
    "run_$name" 2>&1 | tee -a "$LOG" | sed -u 's/^/    /'
    rc=${PIPESTATUS[0]}
    set -e

    # A step that "succeeded" but fails its own post-condition has not
    # succeeded. Skipped under --dry-run, where nothing was actually installed
    # and every post-condition would legitimately fail.
    if ((rc == 0 && DRY_RUN == 0)) && declare -F "verify_$name" >/dev/null; then
      if ! "verify_$name" 2>/dev/null; then
        rc=90
        err "$name reported success but its verification check failed"
      fi
    fi

    if ((rc == 0)); then
      ELAPSED_OF[$name]=$((SECONDS - started))
      set_status "$name" "$([[ $DRY_RUN -eq 1 ]] && echo DRY || echo OK)" "$desc"
      save_duration "$name" "${ELAPSED_OF[$name]}"
      ok "$desc  ($(_fmt_secs "${ELAPSED_OF[$name]}"))"
      return 0
    fi

    err "$desc failed (exit $rc)"
    _tail_log

    # Unattended: two silent retries, then record the failure and keep going.
    if ((ASSUME_YES)); then
      if ((attempt <= 2)); then
        warn "retrying automatically ($attempt/2)"
        sleep $((attempt * 3))
        continue
      fi
      ELAPSED_OF[$name]=$((SECONDS - started))
      set_status "$name" FAILED "$desc - failed after $attempt attempts"
      return 0
    fi

    case "$(ask_failure_action "$desc")" in
      retry) continue ;;
      shell) _rescue_shell "$name"
             if declare -F "verify_$name" >/dev/null && "verify_$name" 2>/dev/null; then
               ELAPSED_OF[$name]=$((SECONDS - started))
               set_status "$name" OK "$desc - fixed by hand"
               ok "$desc now verifies"
               return 0
             fi
             warn "still not verifying"
             continue ;;
      skip)  ELAPSED_OF[$name]=$((SECONDS - started))
             set_status "$name" SKIPPED "$desc - skipped after a failure"
             todo "Step '$name' was skipped after failing. Retry with: ./setup.sh --only $name"
             return 0 ;;
      abort) ELAPSED_OF[$name]=$((SECONDS - started))
             set_status "$name" FAILED "$desc - run aborted here"
             ABORTED=1
             return 1 ;;
    esac
  done
}

_tail_log() {
  printf '  %slast lines of the log:%s\n' "$C_DIM" "$C_RESET"
  tail -n 15 "$LOG" | sed "s/^/    ${C_GREY}/;s/\$/${C_RESET}/"
  printf '  %sfull log: %s%s\n' "$C_DIM" "$LOG" "$C_RESET"
}

_rescue_shell() {
  local name=$1
  say ""
  info "Dropping into a shell so you can fix '$name' by hand."
  info "Type 'exit' when you are done and the step will be re-verified."
  say ""
  "${SHELL:-/bin/bash}" || true
  say ""
}

do_run() {
  local name selected=()
  for name in "${MOD_ORDER[@]}"; do
    [[ ${SELECTED[$name]} -eq 1 ]] && selected+=("$name")
  done

  ((${#selected[@]} > 0)) || { warn "No steps selected - nothing to do."; return 0; }

  if ((DRY_RUN)); then
    section "Dry run - nothing will be changed"
  else
    sudo_init
  fi

  section "Running ${#selected[@]} step(s) on $DISTRO_PRETTY"

  # With a terminal: the live checklist, and a chance to run again whatever
  # failed or was cancelled before the report.
  if [[ -t 0 && -t 2 ]]; then
    run_live "${selected[@]}"
    local -a again
    while ((ABORTED == 0 && ASSUME_YES == 0)); do
      again=()
      for name in "${selected[@]}"; do
        case ${STATUS_OF[$name]:-}:${DETAIL_OF[$name]:-} in
          FAILED:*|CANCELLED:*|SKIPPED:*"after a failure") again+=("$name") ;;
        esac
      done
      ((${#again[@]} > 0)) || break
      [[ $(ask_choice "${#again[@]} step(s) did not finish: ${again[*]}" retry \
             "retry|Run them again now" "done|Finish and show the report") == retry ]] || break
      run_live "${again[@]}"
    done
    return 0
  fi

  STEP_TOTAL=${#selected[@]}
  STEP_NO=0
  for name in "${selected[@]}"; do
    STEP_NO=$((STEP_NO + 1))
    run_step "$name" || break
  done
}

do_doctor() {
  section "Doctor - $DISTRO_PRETTY"
  say "Reporting current state only; nothing is installed or changed."
  local name state
  for name in "${MOD_ORDER[@]}"; do
    if ! declare -F "check_$name" >/dev/null; then
      # Steps like `upgrade` have no persistent state to inspect.
      state=NA
    elif "check_$name" 2>/dev/null; then
      state=ALREADY
    else
      state=SKIPPED
    fi
    ELAPSED_OF[$name]=0
    set_status "$name" "$state" "${MOD_DESC[$name]}"
  done
  # The summary block below prints the table, so nothing is listed here.
  say ""
  say "  ALREADY = set up   SKIPPED = missing or incomplete   N/A = nothing to detect"
  say "  Install the missing ones with:  ./setup.sh --only <name>"
}

# --- entry point ----------------------------------------------------------

ABORTED=0
declare -a ARG_REST=()
BACKUP_OUT=""

cleanup() {
  local rc=$?
  sudo_stop
  if [[ ${REPORT_ON_EXIT:-0} -eq 1 ]]; then
    REPORT_ON_EXIT=0
    print_report
    ((ABORTED)) && say "  ${C_YELLOW}Run aborted at your request.${C_RESET}"
  fi
  # Scratch files have been consumed by the report; the .md keeps the content.
  rm -f "${TODO_FILE:-}" "${NOTE_FILE:-}" 2>/dev/null || true
  exit $rc
}

main() {
  parse_args "$@"
  detect_distro
  log_init "$@"

  if distro_is_derivative; then
    warn "$DISTRO_PRETTY is being handled as '$DISTRO'. Most things work; a package name may differ."
    note "Detected as a $DISTRO derivative - unverified territory, check the log if a step misbehaves."
  fi

  case $COMMAND in
    backup)  do_backup "$BACKUP_OUT"; exit 0 ;;
    restore) do_restore "${ARG_REST[0]:-}"; exit 0 ;;
  esac

  load_modules
  apply_selection

  case $COMMAND in
    list)   list_steps; exit 0 ;;
    doctor) trap cleanup EXIT; REPORT_ON_EXIT=1; do_doctor; exit 0 ;;
  esac

  load_durations
  ((ASSUME_YES == 0)) && [[ -t 0 && -t 2 ]] && banner

  # Interactive picker when the user did not preselect anything.
  if ((ASSUME_YES == 0 && SELECT_ALL == 0 && REQUIRED_ONLY == 0)) && [[ -z $ONLY_LIST && -z $SKIP_LIST ]]; then
    if [[ -t 0 ]]; then
      mark_done_steps
      picker || { say "Nothing to do."; exit 0; }
    else
      die "No steps selected and stdin is not a terminal. Use --all, --only or --yes."
    fi
  fi

  collect_inputs
  trap cleanup EXIT
  REPORT_ON_EXIT=1
  do_run
}

main "$@"
