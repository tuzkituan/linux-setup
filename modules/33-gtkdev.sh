# shellcheck shell=bash
mod_name="gtkdev"
mod_desc="GTK 4 and libadwaita headers"
mod_group="Dev tools"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

check_gtkdev() {
  have_cmd pkg-config && pkg-config --exists gtk4 libadwaita-1 2>/dev/null
}

run_gtkdev() {
  case $DISTRO in
    fedora)     pm_install gtk4-devel libadwaita-devel pkgconf-pkg-config ;;
    ubuntu|pop) pm_install libgtk-4-dev libadwaita-1-dev pkg-config ;;
    arch)       pm_install gtk4 libadwaita pkgconf ;;   # Arch ships headers in the main packages
  esac || return 1
  ok "GTK 4 $(pkg-config --modversion gtk4 2>/dev/null) and libadwaita $(pkg-config --modversion libadwaita-1 2>/dev/null) headers installed"
}

verify_gtkdev() { check_gtkdev; }
