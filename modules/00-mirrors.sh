# shellcheck shell=bash
mod_name="mirrors"
mod_desc="Package manager tuning + nearest mirrors"
mod_group="Required"
mod_required=yes
mod_default=on
mod_distros="fedora ubuntu pop arch"
# Only Ubuntu's archive gets repointed (Pop!_OS is left alone by design).
[[ ${DISTRO:-} == ubuntu ]] && mod_inputs="UBUNTU_MIRROR"

check_mirrors() {
  case $DISTRO in
    fedora) grep -q '^max_parallel_downloads' /etc/dnf/dnf.conf 2>/dev/null ;;
    arch)   grep -q '^ParallelDownloads' /etc/pacman.conf 2>/dev/null ;;
    ubuntu|pop) [[ -f /etc/apt/apt.conf.d/99linux-setup ]] ;;
  esac
}

run_mirrors() {
  case $DISTRO in
    fedora) _mirrors_fedora ;;
    arch)   _mirrors_arch ;;
    *)      _mirrors_apt ;;
  esac
}

_mirrors_fedora() {
  local conf=/etc/dnf/dnf.conf
  backup_file "$conf"
  # fastestmirror makes librepo rank mirrors by measured speed rather than by
  # metalink order, which is the closest thing dnf has to "pick the nearest".
  set_conf_key "$conf" fastestmirror True
  set_conf_key "$conf" max_parallel_downloads "${DNF_PARALLEL:-10}"
  set_conf_key "$conf" defaultyes True
  set_conf_key "$conf" keepcache True
  pm_install dnf-plugins-core || true
  ok "dnf tuned (fastestmirror, ${DNF_PARALLEL:-10} parallel downloads)"
}

_mirrors_arch() {
  local conf=/etc/pacman.conf
  backup_file "$conf"
  # ParallelDownloads and Color ship commented out in the stock pacman.conf.
  mut sudo sed -i -E 's/^#[[:space:]]*(ParallelDownloads[[:space:]]*=).*/\1 10/' "$conf"
  mut sudo sed -i -E 's/^#[[:space:]]*(Color)[[:space:]]*$/\1/' "$conf"
  grep -q '^ParallelDownloads' "$conf" 2>/dev/null || \
    mut sudo sed -i '/^\[options\]/a ParallelDownloads = 10' "$conf"

  pm_install reflector || { warn "reflector unavailable; leaving the mirrorlist alone"; return 0; }
  backup_file /etc/pacman.d/mirrorlist

  local args=(--latest 20 --protocol https --sort rate --save /etc/pacman.d/mirrorlist)
  [[ -n ${MIRROR_COUNTRY:-} ]] && args=(--country "$MIRROR_COUNTRY" "${args[@]}")
  info "ranking Arch mirrors (this takes a minute)"
  mut sudo reflector "${args[@]}" || {
    warn "reflector failed - restoring the previous mirrorlist"
    mut sudo cp -a "/etc/pacman.d/mirrorlist.bak.$RUN_STAMP" /etc/pacman.d/mirrorlist 2>/dev/null || true
    return 1
  }
  pm_refresh
  ok "pacman tuned and mirrors ranked"
}

_mirrors_apt() {
  # apt has no parallel downloading, but dropping translation files and
  # keeping connections alive makes a visible difference on a fresh install.
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s write /etc/apt/apt.conf.d/99linux-setup\n' "$C_BLUE" "$C_RESET"
  else
    sudo tee /etc/apt/apt.conf.d/99linux-setup >/dev/null <<'EOF'
# Written by linux-setup
Acquire::Languages "none";
Acquire::http::Pipeline-Depth "5";
Acquire::Retries "3";
EOF
  fi

  if is_pop; then
    # Pop!_OS serves its own repos from a CDN and pins them; rewriting
    # system.sources is a known way to break pop-upgrade. Leave it alone.
    note "Pop!_OS repositories are CDN-backed and were intentionally left untouched."
    ok "apt tuned (mirror rewrite skipped on Pop!_OS by design)"
    return 0
  fi

  _apt_use_mirror
  pm_refresh
  ok "apt tuned and pointed at ${APT_MIRROR_CHOSEN:-the stock archive}"
}

# Ubuntu archive mirrors in preference order; the first one that actually
# answers wins. config/setup.conf is sourced before the modules, so a list set
# there survives - only fill in the default when nobody set one.
if [[ -z ${UBUNTU_MIRRORS+x} ]]; then
  UBUNTU_MIRRORS=(
    "https://mirror.clearsky.vn/ubuntu/"
    "http://mirror.viettelcloud.vn/ubuntu/"
    "https://vn-mirrors.vhost.vn/ubuntu"
  )
fi

# A mirror is usable if it serves the archive layout, not merely if the host
# resolves - a parked domain or an HTTP-only proxy would otherwise poison apt.
_mirror_alive() {
  local base=${1%/}
  curl -fsS --max-time 8 -o /dev/null "$base/dists/" 2>/dev/null
}

_pick_ubuntu_mirror() {
  local m
  have_cmd curl || {
    APT_MIRROR_CHOSEN=${UBUNTU_MIRRORS[0]%/}
    dim "curl missing; taking the first mirror unprobed: $APT_MIRROR_CHOSEN"
    return 0
  }
  for m in "${UBUNTU_MIRRORS[@]}"; do
    if _mirror_alive "$m"; then
      APT_MIRROR_CHOSEN=${m%/}
      return 0
    fi
    dim "mirror unreachable, trying the next one: $m"
  done
  return 1
}

# Repoint the Ubuntu archive per UBUNTU_MIRROR: stock leaves it alone, list
# takes the first working mirror from the list above, a URL is used as given.
# Security updates stay on security.ubuntu.com so a lagging mirror can never
# delay a CVE fix.
_apt_use_mirror() {
  local deb822=/etc/apt/sources.list.d/ubuntu.sources
  local legacy=/etc/apt/sources.list
  local target

  case ${UBUNTU_MIRROR:-stock} in
    stock) dim "keeping the stock Ubuntu archive"; return 0 ;;
    list)  ;;
    http://*|https://*) UBUNTU_MIRRORS=("$UBUNTU_MIRROR") ;;
    *) warn "UBUNTU_MIRROR '$UBUNTU_MIRROR' is not stock, list or a URL; keeping the stock archive"; return 0 ;;
  esac

  if ! _pick_ubuntu_mirror; then
    warn "no configured Ubuntu mirror answered; leaving the stock archive in place"
    return 0
  fi
  target=$APT_MIRROR_CHOSEN
  local host=${target#*://}; host=${host%%/*}

  if [[ -f $deb822 ]]; then
    grep -q "$host" "$deb822" && { dim "already on $host"; return 0; }
    backup_file "$deb822"
    if [[ ${DRY_RUN:-0} -eq 1 ]]; then
      printf '%s[dry-run]%s rewrite archive URIs in %s -> %s\n' "$C_BLUE" "$C_RESET" "$deb822" "$target"
    else
      sudo sed -i -E "s|^(URIs:[[:space:]]*)https?://[a-z.]*archive\.ubuntu\.com/ubuntu/?|\1$target/|" "$deb822"
    fi
  elif [[ -f $legacy ]]; then
    grep -q "$host" "$legacy" && { dim "already on $host"; return 0; }
    backup_file "$legacy"
    if [[ ${DRY_RUN:-0} -eq 1 ]]; then
      printf '%s[dry-run]%s rewrite archive URIs in %s -> %s\n' "$C_BLUE" "$C_RESET" "$legacy" "$target"
    else
      sudo sed -i -E "s|https?://[a-z.]*archive\.ubuntu\.com/ubuntu|$target|g" "$legacy"
    fi
  else
    warn "no ubuntu.sources or sources.list found; skipping mirror rewrite"
    return 0
  fi

  # Universe carries gh and flatpak.
  have_cmd add-apt-repository && {
    mut sudo add-apt-repository -y universe || true
  }
}

verify_mirrors() { check_mirrors; }
