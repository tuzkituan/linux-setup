# shellcheck shell=bash
mod_name="cfwarp"
mod_desc="Cloudflare WARP (1.1.1.1)"
mod_group="Apps"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

CF_WARP_REPO="${CF_WARP_REPO:-https://pkg.cloudflareclient.com}"
CF_WARP_KEY="$CF_WARP_REPO/pubkey.gpg"

check_cfwarp() { have_cmd warp-cli; }

# Cloudflare builds for a short list of releases only, and pointing a package
# manager at a path that 404s breaks every later update - so the suite is
# probed before any repo file is written.
_cf_url_ok() { curl -fsS -o /dev/null --retry 2 --connect-timeout 15 "$1" 2>/dev/null; }

run_cfwarp() {
  have_cmd warp-cli && { dim "Cloudflare WARP already installed"; return 0; }

  case $DISTRO in
    fedora) _cfwarp_rpm || return 1 ;;
    ubuntu|pop) _cfwarp_deb || return 1 ;;
    arch)   aur_install cloudflare-warp-bin || return 1 ;;
  esac

  _cfwarp_service
  todo "Register and connect WARP:  warp-cli registration new && warp-cli connect"
  todo "For a Zero Trust org instead:  warp-cli teams-enroll <team-name>"
}

_cfwarp_rpm() {
  local rel
  rel=$(rpm -E '%{?fedora}'); [[ -n $rel ]] || rel=$(rpm -E '%{?rhel}')
  if [[ -z $rel ]] || ! _cf_url_ok "$CF_WARP_REPO/rpm/$rel/repodata/repomd.xml"; then
    err "Cloudflare publishes no WARP build for this release (rpm/${rel:-unknown})"
    todo "Install Cloudflare WARP by hand once a build exists: https://pkg.cloudflareclient.com/"
    return 1
  fi

  rpm_repo cloudflare-warp <<EOF
[cloudflare-warp-stable]
name=cloudflare-warp-stable
baseurl=$CF_WARP_REPO/rpm/$rel
enabled=1
type=rpm
gpgcheck=1
gpgkey=$CF_WARP_KEY
EOF
  pm_refresh
  pm_install cloudflare-warp
}

_cfwarp_deb() {
  local suite="" c
  # Derivatives report their own codename, which Cloudflare has never heard of,
  # so fall back through the releases it does publish for.
  for c in "$DISTRO_CODENAME" noble jammy bookworm; do
    [[ -n $c ]] || continue
    if _cf_url_ok "$CF_WARP_REPO/dists/$c/Release"; then suite=$c; break; fi
  done
  if [[ -z $suite ]]; then
    err "Cloudflare publishes no WARP build for $DISTRO_CODENAME or any known fallback"
    todo "Install Cloudflare WARP by hand: https://pkg.cloudflareclient.com/"
    return 1
  fi
  [[ $suite == "$DISTRO_CODENAME" ]] ||
    warn "no WARP build for '$DISTRO_CODENAME'; using the '$suite' repository instead"

  apt_repo cloudflare-client "$CF_WARP_KEY" "$CF_WARP_REPO/" "$suite" main || return 1
  pm_refresh
  pm_install cloudflare-warp
}

# The package ships warp-svc but does not always start it, and warp-cli talks
# to nothing without it.
_cfwarp_service() {
  unit_exists warp-svc.service || return 0
  mut sudo systemctl enable --now warp-svc.service ||
    warn "could not start warp-svc; run 'sudo systemctl enable --now warp-svc' by hand"
}

verify_cfwarp() { check_cfwarp; }
