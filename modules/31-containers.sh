# shellcheck shell=bash
mod_name="containers"
mod_desc="Podman and Distrobox"
mod_group="Dev tools"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

check_containers() {
  have_cmd podman && have_cmd distrobox
}

run_containers() {
  pm_install podman distrobox || return 1
  ok "Podman $(podman --version 2>/dev/null | awk '{print $3}') and Distrobox installed"
}

verify_containers() {
  check_containers && podman info >/dev/null 2>&1
}
