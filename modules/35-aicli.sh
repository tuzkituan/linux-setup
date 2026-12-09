# shellcheck shell=bash
mod_name="aicli"
mod_desc="Claude Code"
mod_group="Dev tools"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

check_aicli() {
  have_cmd claude || [[ -x $HOME/.local/bin/claude ]]
}

run_aicli() {
  _install_claude
}

_install_claude() {
  { have_cmd claude || [[ -x $HOME/.local/bin/claude ]]; } && { dim "Claude Code already installed"; return 0; }
  info "installing Claude Code"
  run_installer https://claude.ai/install.sh || return 1
  ok "Claude Code installed"
  todo "Sign in to Claude Code:  claude   (then follow the browser prompt)"
}

verify_aicli() {
  have_cmd claude || [[ -x $HOME/.local/bin/claude ]]
}
