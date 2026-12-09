# shellcheck shell=bash
mod_name="discord"
mod_desc="Discord (Flathub)"
mod_group="Apps"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

check_discord() {
  have_cmd flatpak && flatpak_installed com.discordapp.Discord
}

run_discord() {
  ensure_flatpak || { err "could not set up flatpak/flathub"; return 1; }
  flatpak_install com.discordapp.Discord
}

verify_discord() { check_discord; }
