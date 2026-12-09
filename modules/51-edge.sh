# shellcheck shell=bash
mod_name="edge"
mod_desc="Microsoft Edge"
mod_group="Apps"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

check_edge() {
  have_cmd microsoft-edge || have_cmd microsoft-edge-stable
}

run_edge() {
  _install_edge
}

_install_edge() {
  { have_cmd microsoft-edge || have_cmd microsoft-edge-stable; } && { dim "Edge already installed"; return 0; }

  case $DISTRO in
    fedora)
      rpm_repo microsoft-edge <<'EOF'
[microsoft-edge]
name=Microsoft Edge
baseurl=https://packages.microsoft.com/yumrepos/edge-stable
enabled=1
gpgcheck=1
gpgkey=https://packages.microsoft.com/keys/microsoft.asc
EOF
      pm_refresh
      pm_install microsoft-edge-stable ;;

    ubuntu|pop)
      apt_repo microsoft-edge https://packages.microsoft.com/keys/microsoft.asc \
        https://packages.microsoft.com/repos/edge stable main || return 1
      pm_refresh
      pm_install microsoft-edge-stable ;;

    arch)
      aur_install microsoft-edge-stable-bin ;;
  esac
}

verify_edge() { check_edge; }
