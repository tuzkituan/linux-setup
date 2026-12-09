# shellcheck shell=bash
mod_name="editors"
mod_desc="Visual Studio Code"
mod_group="Dev tools"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"


check_editors() {
  have_cmd code
}

run_editors() {
  _install_vscode
}

_install_vscode() {
  have_cmd code && { dim "VS Code already installed"; return 0; }

  case $DISTRO in
    fedora)
      rpm_repo vscode <<'EOF'
[code]
name=Visual Studio Code
baseurl=https://packages.microsoft.com/yumrepos/vscode
enabled=1
autorefresh=1
gpgcheck=1
gpgkey=https://packages.microsoft.com/keys/microsoft.asc
EOF
      pm_refresh
      pm_install code ;;

    ubuntu|pop)
      apt_repo vscode https://packages.microsoft.com/keys/microsoft.asc \
        https://packages.microsoft.com/repos/code stable main || return 1
      pm_refresh
      pm_install code ;;

    arch)
      aur_install visual-studio-code-bin ;;
  esac
}

verify_editors() {
  have_cmd code
}
