# shellcheck shell=bash
mod_name="tauri"
mod_desc="Tauri build libraries (WebKitGTK and friends)"
mod_group="Dev tools"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

# Tauri 2's Linux prerequisites, per distro.
check_tauri() {
  have_cmd pkg-config && pkg-config --exists webkit2gtk-4.1 2>/dev/null
}

run_tauri() {
  pm_install_generic build-essential || return 1
  case $DISTRO in
    fedora)
      pm_install webkit2gtk4.1-devel openssl-devel curl wget file \
        libappindicator-gtk3-devel librsvg2-devel libxdo-devel pkgconf-pkg-config ;;
    ubuntu|pop)
      pm_install libwebkit2gtk-4.1-dev curl wget file libxdo-dev libssl-dev \
        libayatana-appindicator3-dev librsvg2-dev pkg-config ;;
    arch)
      pm_install webkit2gtk-4.1 curl wget file openssl appmenu-gtk-module \
        libappindicator-gtk3 librsvg xdotool pkgconf ;;
  esac || return 1
  ok "Tauri build libraries installed"
  have_cmd cargo || [[ -x $HOME/.cargo/bin/cargo ]] || note "Tauri apps also need Rust: tick the rust step."
}

verify_tauri() { check_tauri; }
