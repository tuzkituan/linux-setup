# shellcheck shell=bash
mod_name="telegram"
mod_desc="Telegram (Flathub)"
mod_group="Apps"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

check_telegram() {
  have_cmd flatpak && flatpak_installed org.telegram.desktop
}

run_telegram() {
  ensure_flatpak || { err "could not set up flatpak/flathub"; return 1; }
  flatpak_install org.telegram.desktop
}

verify_telegram() { check_telegram; }
