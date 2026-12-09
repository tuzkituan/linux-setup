# shellcheck shell=bash
# Encrypted backup / restore of the things a reinstall destroys but that no
# package manager can reproduce: SSH keys and git identity.
#
# Run `./setup.sh backup` BEFORE wiping the machine, keep the bundle somewhere
# off-disk, then `./setup.sh restore <file>` on the fresh install - the same
# keys come back, so GitHub still trusts them and nothing needs re-uploading.

BACKUP_ITEMS=(
  ".ssh/id_ed25519_work"
  ".ssh/id_ed25519_work.pub"
  ".ssh/id_ed25519_personal"
  ".ssh/id_ed25519_personal.pub"
  ".ssh/config"
  ".ssh/known_hosts"
  ".gitconfig"
  ".gitconfig-work"
  ".gitconfig-personal"
)

# Normally gpg asks for the passphrase interactively. Setting
# LINUX_SETUP_PASSPHRASE switches to batch mode for unattended runs - handy for
# scripted restores, but it puts the passphrase in the environment, so prefer
# the interactive prompt on a machine you share.
_gpg_args() {
  if [[ -n ${LINUX_SETUP_PASSPHRASE:-} ]]; then
    printf '%s\n' --batch --yes --pinentry-mode loopback \
      --passphrase "$LINUX_SETUP_PASSPHRASE"
  fi
}

do_backup() {
  local out=${1:-}
  [[ -n $out ]] || out="$HOME/linux-setup-backup-$(date +%Y%m%d).tar.gz.gpg"

  have_cmd gpg || die "gpg is required for backups. Install it first (e.g. ${DISTRO:+$DISTRO }package 'gnupg2')."

  local staging; staging=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$staging'" RETURN

  local item present=0
  for item in "${BACKUP_ITEMS[@]}"; do
    if [[ -e $HOME/$item ]]; then
      mkdir -p "$staging/$(dirname "$item")"
      cp -a "$HOME/$item" "$staging/$item"
      present=$((present + 1))
      dim "  + $item"
    fi
  done

  # An inventory makes it obvious later what the machine had installed.
  _backup_inventory >"$staging/inventory.txt"

  ((present > 0)) || die "Nothing to back up - none of the expected key or git files exist."

  section "Encrypting"
  local -a gpgargs=(); mapfile -t gpgargs < <(_gpg_args)
  if ((${#gpgargs[@]} == 0)); then
    info "You will be asked for a passphrase. Store it somewhere you will still have after the reinstall."
  fi
  tar -C "$staging" -czf - . \
    | gpg "${gpgargs[@]}" --symmetric --cipher-algo AES256 -o "$out" \
    || die "encryption failed"
  chmod 600 "$out"

  ok "backed up $present files -> $out"
  say ""
  say "  Keep this off the machine you are about to wipe (cloud drive, USB stick, phone)."
  say "  On the new install:  ./setup.sh restore $(basename "$out")"
}

_backup_inventory() {
  printf '# linux-setup inventory, %s\n' "$(date -Iseconds)"
  printf '# distro: %s\n\n' "${DISTRO_PRETTY:-unknown}"
  printf '## native packages\n'
  case ${DISTRO:-} in
    fedora)     rpm -qa --qf '%{NAME}\n' | sort ;;
    ubuntu|pop) dpkg-query -W -f='${Package}\n' 2>/dev/null | sort ;;
    arch)       pacman -Qqe 2>/dev/null | sort ;;
  esac
  printf '\n## flatpaks\n'
  flatpak list --app --columns=application 2>/dev/null | sort || true
  printf '\n## nvm node versions\n'
  ls -1 "$HOME/.nvm/versions/node" 2>/dev/null || true
  # This runs under `set -e`; an absent directory must not abort the backup.
  return 0
}

do_restore() {
  local bundle=${1:-}
  [[ -n $bundle ]] || die "Usage: ./setup.sh restore <bundle.tar.gz.gpg>"
  restore_bundle "$bundle" || die "restore failed"

  section "Restored"
  ok "SSH keys and git identity are back in place"
  note "Keys were restored, so GitHub already trusts them."
  say "  Check it worked:  ssh -T git@github.com"
}

# Shared with the ssh module, which calls this when a bundle is configured.
restore_bundle() {
  local bundle=$1
  [[ -f $bundle ]] || { err "no such file: $bundle"; return 1; }
  have_cmd gpg || { err "gpg is required to restore"; return 1; }

  local staging; staging=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$staging'" RETURN

  local -a gpgargs=(); mapfile -t gpgargs < <(_gpg_args)
  gpg "${gpgargs[@]}" --quiet --decrypt "$bundle" 2>/dev/null | tar -C "$staging" -xzf - \
    || { err "could not decrypt or unpack $bundle (wrong passphrase?)"; return 1; }

  local item restored=0
  for item in "${BACKUP_ITEMS[@]}"; do
    [[ -e $staging/$item ]] || continue
    mkdir -p "$HOME/$(dirname "$item")"
    # Never clobber a key that already exists on this machine.
    if [[ -e $HOME/$item && $item == .ssh/id_* && $item != *.pub ]]; then
      warn "keeping the existing $item (restore would overwrite a private key)"
      continue
    fi
    [[ -e $HOME/$item ]] && backup_file "$HOME/$item"
    cp -a "$staging/$item" "$HOME/$item"
    restored=$((restored + 1))
    dim "  restored $item"
  done

  chmod 700 "$HOME/.ssh" 2>/dev/null || true
  chmod 600 "$HOME/.ssh"/id_* 2>/dev/null || true
  chmod 644 "$HOME/.ssh"/*.pub 2>/dev/null || true
  chmod 600 "$HOME/.ssh/config" 2>/dev/null || true

  [[ -f $staging/inventory.txt ]] && cp "$staging/inventory.txt" "$LOG_DIR/restored-inventory.txt"
  ((restored > 0))
}
