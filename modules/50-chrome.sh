# shellcheck shell=bash
mod_name="chrome"
mod_desc="Google Chrome"
mod_group="Apps"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

check_chrome() {
  have_cmd google-chrome || have_cmd google-chrome-stable
}

run_chrome() {
  _install_chrome
}

_install_chrome() {
  { have_cmd google-chrome || have_cmd google-chrome-stable; } && { dim "Chrome already installed"; return 0; }

  case $DISTRO in
    fedora)
      rpm_repo google-chrome <<'EOF'
[google-chrome]
name=google-chrome
baseurl=https://dl.google.com/linux/chrome/rpm/stable/x86_64
enabled=1
gpgcheck=1
gpgkey=https://dl.google.com/linux/linux_signing_key.pub
EOF
      pm_refresh
      pm_install google-chrome-stable ;;

    ubuntu|pop)
      apt_repo google-chrome https://dl.google.com/linux/linux_signing_key.pub \
        https://dl.google.com/linux/chrome/deb/ stable main || return 1
      pm_refresh
      pm_install google-chrome-stable ;;

    arch)
      aur_install google-chrome ;;
  esac
}

verify_chrome() { check_chrome; }
