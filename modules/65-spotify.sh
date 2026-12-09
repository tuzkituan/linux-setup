# shellcheck shell=bash
mod_name="spotify"
mod_desc="Spotify (Flathub)"
mod_group="Apps"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

check_spotify() {
  have_cmd flatpak && flatpak_installed com.spotify.Client
}

run_spotify() {
  ensure_flatpak || { err "could not set up flatpak/flathub"; return 1; }
  flatpak_install com.spotify.Client
}

verify_spotify() { check_spotify; }
