# shellcheck shell=bash
mod_name="ssh"
mod_desc="GitHub SSH keys, one per git account (restore, else generate)"
mod_group="Required"
mod_required=yes
mod_default=on
mod_distros="fedora ubuntu pop arch"
mod_inputs="GIT_ACCOUNTS GIT_PERSONAL_EMAIL GIT_WORK_EMAIL SSH_HOST_PERSONAL SSH_HOST_WORK SSH_UPLOAD_KEYS"

KEY_WORK="$HOME/.ssh/id_ed25519_work"
KEY_PERSONAL="$HOME/.ssh/id_ed25519_personal"

# Two accounts when asked for, or, before the questions, when an earlier run
# left a work key behind.
_ssh_two() {
  [[ ${GIT_ACCOUNTS:-} == 2 ]] || { [[ -z ${GIT_ACCOUNTS:-} ]] && [[ -f $KEY_WORK ]]; }
}

check_ssh() {
  [[ -f $KEY_PERSONAL ]] && managed_block_present "$HOME/.ssh/config" || return 1
  if _ssh_two; then [[ -f $KEY_WORK ]]; fi
}

run_ssh() {
  # Minimal installs (Arch, containers) may not have ssh-keygen yet.
  have_cmd ssh-keygen || case $DISTRO in
    fedora)     pm_install openssh-clients ;;
    ubuntu|pop) pm_install openssh-client ;;
    arch)       pm_install openssh ;;
  esac || return 1
  ensure_dir "$HOME/.ssh" 700

  _ssh_try_restore
  _ssh_ensure_key "$KEY_PERSONAL" "$GIT_PERSONAL_EMAIL" personal || return 1
  if _ssh_two; then
    _ssh_ensure_key "$KEY_WORK" "$GIT_WORK_EMAIL" work || return 1
  fi
  _ssh_write_config
  _ssh_fix_perms
  _ssh_known_hosts
  _ssh_publish_keys
}

# If a backup bundle is sitting where the config points, prefer restoring the
# original keys: GitHub already trusts them, so nothing needs re-uploading.
_ssh_try_restore() {
  [[ -f $KEY_PERSONAL ]] && { ! _ssh_two || [[ -f $KEY_WORK ]]; } && return 0
  local bundle=${BACKUP_BUNDLE:-}
  [[ -n $bundle && -f $bundle ]] || return 0

  info "backup bundle found at $bundle - restoring the existing keys"
  if restore_bundle "$bundle"; then
    ok "SSH keys restored from backup"
    note "Keys came from the backup bundle, so GitHub already trusts them."
  else
    warn "restore failed; falling back to generating fresh keys"
  fi
}

_ssh_ensure_key() {
  local path=$1 email=$2 label=$3
  if [[ -f $path ]]; then
    dim "$label key already present ($path)"
    return 0
  fi
  info "generating $label key for $email"
  # -N '' creates an unencrypted key, matching how these were originally made.
  mut ssh-keygen -t ed25519 -C "$email" -f "$path" -N "" -q || return 1
  ok "generated $path"
}

_ssh_write_config() {
  local cfg="$HOME/.ssh/config" block github
  github=$(cat <<EOF
Host github.com
	HostName github.com
	User git
	IdentityFile ~/.ssh/${KEY_PERSONAL##*/}
	IdentitiesOnly yes
EOF
)

  if ! _ssh_two; then
    write_managed_block "$cfg" "$github"
    ok "~/.ssh/config maps github.com to ${KEY_PERSONAL##*/}"
    return 0
  fi

  # Existing stanzas outside our markers would shadow the managed ones (first
  # match wins in ssh_config), so retire them first. Only these two exact
  # aliases are touched; every other Host entry is left alone.
  if [[ -f $cfg ]] && ! managed_block_present "$cfg"; then
    _drop_host_stanza "$cfg" "$SSH_HOST_WORK"
    _drop_host_stanza "$cfg" "$SSH_HOST_PERSONAL"
  fi

  block=$(cat <<EOF
Host $SSH_HOST_PERSONAL
	HostName github.com
	User git
	IdentityFile ~/.ssh/${KEY_PERSONAL##*/}
	IdentitiesOnly yes

Host $SSH_HOST_WORK
	HostName github.com
	User git
	IdentityFile ~/.ssh/${KEY_WORK##*/}
	IdentitiesOnly yes

$github
EOF
)
  write_managed_block "$cfg" "$block"
  ok "~/.ssh/config written with $SSH_HOST_WORK and $SSH_HOST_PERSONAL"
}

# Remove "Host <alias>" and its indented body, stopping at the next Host line.
_drop_host_stanza() {
  local file=$1 alias=$2 tmp
  grep -q "^Host[[:space:]]\+$alias[[:space:]]*$" "$file" 2>/dev/null || return 0
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s drop existing "Host %s" stanza from %s\n' "$C_BLUE" "$C_RESET" "$alias" "$file"
    return 0
  fi
  backup_file "$file"
  tmp=$(mktemp)
  awk -v a="$alias" '
    /^Host[[:space:]]/ { drop = ($2 == a) }
    !drop { print }
  ' "$file" >"$tmp"
  cat "$tmp" >"$file"; rm -f "$tmp"
  dim "retired the old '$alias' stanza (now managed)"
}

_ssh_fix_perms() {
  [[ ${DRY_RUN:-0} -eq 1 ]] && return 0
  chmod 700 "$HOME/.ssh"
  chmod 600 "$HOME/.ssh"/id_* 2>/dev/null || true
  chmod 644 "$HOME/.ssh"/*.pub 2>/dev/null || true
  [[ -f $HOME/.ssh/config ]] && chmod 600 "$HOME/.ssh/config"
  [[ -f $HOME/.ssh/known_hosts ]] && chmod 644 "$HOME/.ssh/known_hosts"
  return 0
}

# Pre-trust github.com so the first clone does not stop on a fingerprint prompt.
_ssh_known_hosts() {
  local kh="$HOME/.ssh/known_hosts"
  grep -q '^github.com ' "$kh" 2>/dev/null && return 0
  [[ ${DRY_RUN:-0} -eq 1 ]] && { printf '%s[dry-run]%s ssh-keyscan github.com >> known_hosts\n' "$C_BLUE" "$C_RESET"; return 0; }
  ssh-keyscan -t rsa,ecdsa,ed25519 github.com 2>/dev/null >>"$kh" && ok "github.com host keys pinned"
}

# With SSH_UPLOAD_KEYS=yes and gh signed in, upload the personal key (gh can
# only add keys to the account it is signed in to). Anything not uploaded goes
# to the report so it is impossible to forget.
_ssh_publish_keys() {
  local uploaded=0
  if [[ $SSH_UPLOAD_KEYS == yes ]] && have_cmd gh && gh auth status >/dev/null 2>&1; then
    local label; label="$(hostname)-$(date +%Y%m%d)"
    if mut gh ssh-key add "$KEY_PERSONAL.pub" --title "personal-$label" 2>/dev/null; then
      ok "personal key uploaded to the authenticated GitHub account"
      uploaded=1
    fi
  elif [[ $SSH_UPLOAD_KEYS == yes ]]; then
    dim "gh is not signed in; the key is left for you to add"
  fi

  local which pub
  for which in personal work; do
    [[ $which == work ]] && ! _ssh_two && continue
    [[ $which == personal ]] && pub="$KEY_PERSONAL.pub" || pub="$KEY_WORK.pub"
    [[ -f $pub ]] || continue
    if ((uploaded)) && [[ $which == personal ]]; then continue; fi
    todo "Add the $which key to GitHub -> https://github.com/settings/keys
       $(cat "$pub")"
  done

  if _ssh_two; then
    todo "Verify both identities once the keys are added:
       ssh -T git@$SSH_HOST_PERSONAL   # expect: Hi <personal>!
       ssh -T git@$SSH_HOST_WORK       # expect: Hi <work>!"
  else
    todo "Verify the key once it is added:  ssh -T git@github.com"
  fi
}

verify_ssh() {
  [[ -f $KEY_PERSONAL ]] &&
    ssh -G github.com 2>/dev/null | grep -qi "identityfile.*id_ed25519_personal" || return 1
  _ssh_two || return 0
  [[ -f $KEY_WORK ]] &&
    ssh -G "$SSH_HOST_WORK" 2>/dev/null | grep -qi "identityfile.*id_ed25519_work" &&
    ssh -G "$SSH_HOST_PERSONAL" 2>/dev/null | grep -qi "identityfile.*id_ed25519_personal"
}
