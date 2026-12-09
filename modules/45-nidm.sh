# shellcheck shell=bash
mod_name="nidm"
mod_desc="NIDM download manager"
mod_group="Apps"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

NIDM_REPO="${NIDM_REPO:-tuzkituan/nidm}"

check_nidm() {
  have_cmd nidm
}

run_nidm() {
  have_cmd nidm && { dim "NIDM already installed"; return 0; }
  pm_install_generic curl || return 1

  local url
  url=$(gh_release_asset "$NIDM_REPO" "/nidm[-_][0-9][^/]*\.$(pkg_file_ext)$")
  [[ -n $url ]] || { err "no $(pkg_file_ext) package in the latest release of $NIDM_REPO"; return 1; }
  pm_install_url "$url" || return 1
  ok "NIDM installed from ${url##*/}"
  todo "NIDM browser extension: load nidm-extension-*-chrome.zip or -firefox.zip from github.com/$NIDM_REPO/releases"
}

verify_nidm() {
  have_cmd nidm
}
