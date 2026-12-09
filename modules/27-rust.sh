# shellcheck shell=bash
mod_name="rust"
mod_desc="Rust via rustup (stable toolchain)"
mod_group="Dev tools"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

check_rust() {
  [[ -x $HOME/.cargo/bin/rustup && -x $HOME/.cargo/bin/cargo ]]
}

run_rust() {
  # rustc links through the system C toolchain.
  pm_install_generic curl build-essential || return 1

  if [[ -x $HOME/.cargo/bin/rustup ]]; then
    dim "rustup already installed"
    mut "$HOME/.cargo/bin/rustup" update stable || return 1
  else
    info "installing rustup"
    # --no-modify-path: the shell step owns PATH, so rustup must not append
    # its own line to the rc files.
    run_installer https://sh.rustup.rs -y --no-modify-path --default-toolchain stable || return 1
  fi
  _rust_refresh_path
  ok "Rust installed ($("$HOME/.cargo/bin/rustc" --version 2>/dev/null || echo stable))"
}

# ~/.cargo did not exist when the shell step wrote PATH, so write it again now
# that it does, in whichever shell files that step manages.
_rust_refresh_path() {
  local rc
  for rc in "$HOME/.zshrc" "$HOME/.bashrc"; do
    managed_block_present "$rc" && write_managed_block "$rc" "$(_managed_shell_content)"
  done
  [[ -f $FISH_CONF ]] && _write_fish_conf
  todo "Open a new terminal for cargo and rustc to be on PATH."
  return 0
}

verify_rust() {
  check_rust && "$HOME/.cargo/bin/cargo" --version >/dev/null 2>&1
}
