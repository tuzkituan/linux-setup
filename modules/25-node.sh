# shellcheck shell=bash
mod_name="node"
mod_desc="nvm + Node LTS (plus bun)"
mod_group="Dev tools"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

NVM_VERSION="${NVM_VERSION:-v0.40.6}"

check_node() {
  [[ -s $HOME/.nvm/nvm.sh ]] && [[ -n $(ls -A "$HOME/.nvm/versions/node" 2>/dev/null) ]]
}

run_node() {
  pm_install_generic curl git || return 1

  if [[ ! -s $HOME/.nvm/nvm.sh ]]; then
    info "installing nvm $NVM_VERSION"
    run_installer "https://raw.githubusercontent.com/nvm-sh/nvm/$NVM_VERSION/install.sh" || return 1
  else
    dim "nvm already installed"
  fi

  _nvm_install_lts
  [[ ${ENABLE_BUN:-1} -eq 1 ]] && _install_bun
  return 0
}

# nvm is a shell function, so it has to be sourced before it can be called.
_nvm_install_lts() {
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s nvm install --lts && nvm alias default lts/*\n' "$C_BLUE" "$C_RESET"
    return 0
  fi
  export NVM_DIR="$HOME/.nvm"
  # shellcheck disable=SC1091
  . "$NVM_DIR/nvm.sh" || { err "could not source nvm"; return 1; }

  nvm install --lts || return 1
  nvm alias default 'lts/*' >/dev/null
  nvm use default >/dev/null

  corepack enable >/dev/null 2>&1 || true
  ok "Node $(node -v) installed and set as the default"
  note "Node $(node -v) / npm $(npm -v) via nvm"
}

_install_bun() {
  have_cmd bun && { dim "bun already installed"; return 0; }
  [[ -x $HOME/.bun/bin/bun ]] && { dim "bun already installed"; return 0; }
  info "installing bun"
  run_installer https://bun.sh/install || warn "bun install failed (not fatal)"
}

verify_node() {
  [[ -s $HOME/.nvm/nvm.sh ]] || return 1
  ( export NVM_DIR="$HOME/.nvm"
    # shellcheck disable=SC1091
    . "$NVM_DIR/nvm.sh" >/dev/null 2>&1 && node -v >/dev/null 2>&1 )
}
