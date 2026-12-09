# shellcheck shell=bash
# Small building blocks shared by every module.

MANAGED_BEGIN="# >>> linux-setup managed block >>>"
MANAGED_END="# <<< linux-setup managed block <<<"

have_cmd() { command -v "$1" >/dev/null 2>&1; }

# Escape a literal string for use inside an extended regular expression.
# Note that '/' is NOT escaped: grep -E treats "\/" as a stray escape and warns.
ere_quote() { printf '%s' "$1" | sed 's/[][\.*^$(){}?+|]/\\&/g'; }

# mut <cmd...> - run a mutating command, or just describe it under --dry-run.
mut() {
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s %s\n' "$C_BLUE" "$C_RESET" "$*"
    return 0
  fi
  "$@"
}

# Copy a file aside before touching it. Safe to call repeatedly.
backup_file() {
  local f=$1
  [[ -e $f ]] || return 0
  local bak="$f.bak.$RUN_STAMP"
  [[ -e $bak ]] && return 0
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s backup %s -> %s\n' "$C_BLUE" "$C_RESET" "$f" "$bak"
    return 0
  fi
  if [[ -w $(dirname "$f") ]]; then cp -a "$f" "$bak"; else sudo cp -a "$f" "$bak"; fi
  _tolog "BACKUP $f -> $bak"
}

ensure_dir() {
  local d=$1 mode=${2:-}
  if [[ ! -d $d ]]; then
    mut mkdir -p "$d" || return 1
  fi
  if [[ -n $mode ]]; then
    mut chmod "$mode" "$d" || return 1
  fi
  return 0
}

# Replace (or create) our marker-delimited block in a shell rc file.
# Existing content outside the markers is left completely alone.
write_managed_block() {
  local file=$1 content=$2 tmp
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s refresh managed block in %s\n' "$C_BLUE" "$C_RESET" "$file"
    return 0
  fi
  [[ -e $file ]] || : >"$file"
  backup_file "$file"
  tmp=$(mktemp)
  awk -v b="$MANAGED_BEGIN" -v e="$MANAGED_END" '
    $0 == b { inblock = 1; next }
    $0 == e { inblock = 0; next }
    !inblock { print }
  ' "$file" >"$tmp"
  # Collapse trailing blank lines so repeated runs do not grow the file.
  printf '%s\n' "$(cat "$tmp")" >"$file"
  {
    printf '\n%s\n' "$MANAGED_BEGIN"
    printf '%s\n' "$content"
    printf '%s\n' "$MANAGED_END"
  } >>"$file"
  rm -f "$tmp"
  _tolog "MANAGED block written to $file"
}

managed_block_present() {
  [[ -e $1 ]] && grep -qxF "$MANAGED_BEGIN" "$1"
}

# Delete lines matching a regex from a file (used to retire lines that older
# vendor installers appended by hand, once we own them in the managed block).
drop_lines() {
  local file=$1 pattern=$2
  [[ -e $file ]] || return 0
  grep -Eq "$pattern" "$file" || return 0
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s drop /%s/ from %s\n' "$C_BLUE" "$C_RESET" "$pattern" "$file"
    return 0
  fi
  backup_file "$file"
  local tmp; tmp=$(mktemp)
  grep -Ev "$pattern" "$file" >"$tmp" && cat "$tmp" >"$file"
  rm -f "$tmp"
  _tolog "DROP /$pattern/ from $file"
}

# Set key=value in an ini-ish config file, replacing any existing key.
set_conf_key() {
  local file=$1 key=$2 value=$3
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s set %s=%s in %s\n' "$C_BLUE" "$C_RESET" "$key" "$value" "$file"
    return 0
  fi
  backup_file "$file"
  if sudo grep -Eq "^[#[:space:]]*${key}[[:space:]]*=" "$file" 2>/dev/null; then
    sudo sed -i -E "s|^[#[:space:]]*${key}[[:space:]]*=.*|${key}=${value}|" "$file"
  else
    printf '%s=%s\n' "$key" "$value" | sudo tee -a "$file" >/dev/null
  fi
}

# curl with retries, to a destination path.
download() {
  local url=$1 dest=$2
  mut curl -fsSL --retry 3 --retry-delay 2 --retry-connrefused --connect-timeout 20 \
    -o "$dest" "$url"
}

# --- desktop integration --------------------------------------------------

# write_desktop_entry <id>, with the entry body on stdin.
# Applications unpacked from a tarball bring no menu entry of their own.
write_desktop_entry() {
  local id=$1 dir="$HOME/.local/share/applications" file
  file="$dir/$id.desktop"
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    cat >/dev/null
    printf '%s[dry-run]%s write %s\n' "$C_BLUE" "$C_RESET" "$file"
    return 0
  fi
  ensure_dir "$dir" || return 1
  cat >"$file" || return 1
  chmod 644 "$file"
  have_cmd update-desktop-database && update-desktop-database "$dir" >/dev/null 2>&1 || true
  _tolog "DESKTOP $file"
  return 0
}

# Put <name> on PATH via ~/.local/bin, which the shell step already exports.
link_user_bin() {
  local name=$1 target=$2
  ensure_dir "$HOME/.local/bin" || return 1
  mut ln -sfn "$target" "$HOME/.local/bin/$name"
}

# gh_release_asset <owner/repo> <ERE matched against the asset URL>
# Prints the download URL of the first matching asset of the latest release.
# Parsed with grep rather than jq: jq is not a dependency anywhere else, and
# the field we want is one flat string in the response.
gh_release_asset() {
  local repo=$1 pattern=$2
  curl -fsSL --retry 2 --connect-timeout 20 \
    -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null |
    grep -oE '"browser_download_url":[[:space:]]*"[^"]+"' |
    sed -E 's/.*"(https[^"]+)"$/\1/' |
    grep -E "$pattern" | head -n1
}

# Fetch a vendor install script to disk, sanity-check it, then execute it.
# Safer than `curl ... | bash`: a truncated download cannot half-execute.
run_installer() {
  local url=$1; shift
  local interpreter=${INSTALLER_SHELL:-bash}
  local tmp; tmp=$(mktemp /tmp/linux-setup-installer.XXXXXX.sh)
  # shellcheck disable=SC2064
  trap "rm -f '$tmp'" RETURN

  info "fetching installer: $url"
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s download %s and run with %s %s\n' \
      "$C_BLUE" "$C_RESET" "$url" "$interpreter" "$*"
    return 0
  fi
  curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$tmp" "$url" \
    || { err "download failed: $url"; return 1; }

  local size; size=$(stat -c %s "$tmp" 2>/dev/null || echo 0)
  if ((size < 256)); then
    err "installer from $url is only ${size}B - refusing to run it"
    return 1
  fi
  if head -c 512 "$tmp" | grep -qiE '<!doctype html|<html'; then
    err "installer from $url looks like an HTML error page - refusing to run it"
    return 1
  fi
  "$interpreter" "$tmp" "$@"
}

# --- sudo -----------------------------------------------------------------

SUDO_KEEPALIVE_PID=""

sudo_init() {
  [[ ${DRY_RUN:-0} -eq 1 ]] && return 0
  [[ -n $SUDO_KEEPALIVE_PID ]] && return 0
  if [[ $EUID -eq 0 ]]; then
    die "Do not run this as root. Run it as your normal user; it will call sudo when needed."
  fi
  have_cmd sudo || { warn "sudo is not installed - any step needing root will fail"; return 0; }

  # Best-effort, never fatal: a machine that is already provisioned installs
  # nothing and therefore needs no root at all. Steps that genuinely need it
  # fail individually and land in the report, which beats refusing to start.
  if sudo -n true 2>/dev/null; then
    :
  elif [[ -t 0 ]]; then
    info "Administrator rights are needed for package installs; you will be asked once."
    sudo -v || { warn "sudo authentication failed - steps needing root will fail"; return 0; }
  else
    warn "No terminal available to ask for a sudo password."
    warn "Steps that install packages will fail; run this from a terminal instead."
    return 0
  fi

  # Refresh the timestamp so long installs never stop to re-prompt mid-pipeline.
  ( while true; do sleep 45; sudo -n true 2>/dev/null || exit; kill -0 "$$" 2>/dev/null || exit; done ) &
  SUDO_KEEPALIVE_PID=$!
}

sudo_stop() {
  [[ -n $SUDO_KEEPALIVE_PID ]] || return 0
  kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
  SUDO_KEEPALIVE_PID=""
}

# --- misc -----------------------------------------------------------------

# Compare dotted versions: version_ge 2.36.1 2.36 -> true
version_ge() {
  [[ $(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1) == "$2" ]]
}

reboot_hint() {
  todo "Reboot to finish applying: $1"
}

# Portable "is this systemd unit a thing" check, used by a couple of modules.
unit_exists() {
  systemctl list-unit-files "$1" >/dev/null 2>&1 &&
    systemctl list-unit-files "$1" | grep -q "$1"
}
