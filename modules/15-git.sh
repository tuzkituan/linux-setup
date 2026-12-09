# shellcheck shell=bash
mod_name="git"
mod_desc="git + gh, with one identity or personal + work picked by clone URL"
mod_group="Required"
mod_required=yes
mod_default=on
mod_distros="fedora ubuntu pop arch"
mod_inputs="GIT_ACCOUNTS GIT_PERSONAL_NAME GIT_PERSONAL_EMAIL GIT_WORK_NAME GIT_WORK_EMAIL SSH_HOST_PERSONAL SSH_HOST_WORK GIT_EDITOR_CMD"

check_git() {
  have_cmd git && managed_block_present "$HOME/.gitconfig" &&
    git config --global user.email >/dev/null 2>&1 || return 1
  # Before the questions GIT_ACCOUNTS is empty; a work identity file means an
  # earlier run set up two accounts.
  if [[ ${GIT_ACCOUNTS:-} == 2 ]] || { [[ -z ${GIT_ACCOUNTS:-} ]] && [[ -f $HOME/.gitconfig-work ]]; }; then
    [[ -f $HOME/.gitconfig-work && -f $HOME/.gitconfig-personal ]]
  fi
}

run_git() {
  pm_install_generic git || return 1
  _install_gh

  _git_base_config
  if [[ $GIT_ACCOUNTS == 2 ]]; then
    _git_identity_files
    _git_conditional_includes
  else
    # One identity: the global user.name/email is all there is. Still own the
    # block, so per-URL includes left by an earlier two-account run go away.
    write_managed_block "$HOME/.gitconfig" "# One git identity: user.name and user.email above."
    ok "single git identity: $GIT_PERSONAL_NAME <$GIT_PERSONAL_EMAIL>"
  fi
}

_install_gh() {
  have_cmd gh && { dim "gh already installed"; return 0; }
  case $DISTRO in
    fedora|arch)
      pm_install_generic gh || warn "gh (GitHub CLI) could not be installed" ;;
    ubuntu|pop)
      if pm_available gh; then
        pm_install gh
      else
        apt_repo githubcli https://cli.github.com/packages/githubcli-archive-keyring.gpg \
          https://cli.github.com/packages stable main && pm_refresh && pm_install gh
      fi || warn "gh (GitHub CLI) could not be installed" ;;
  esac
}

# Shared settings, plus the personal identity as the base fallback (with one
# account, it is simply the identity).
#
# The fallback matters: if a repo matches neither conditional include (say it
# was cloned over https, or via plain github.com), git would otherwise refuse
# to commit with "please tell me who you are". Personal is the safe default
# because ~/.ssh/config also maps plain github.com to the personal key, so the
# two mechanisms agree. Work repos cloned via the work alias override it.
_git_base_config() {
  local -a kv=(
    user.name "$GIT_PERSONAL_NAME"
    user.email "$GIT_PERSONAL_EMAIL"
    init.defaultBranch main
    pull.rebase false
    fetch.prune true
    push.autoSetupRemote true
    credential.helper store
    core.editor "$GIT_EDITOR_CMD"
  )
  local i
  for ((i = 0; i < ${#kv[@]}; i += 2)); do
    mut git config --global "${kv[i]}" "${kv[i + 1]}"
  done
  ok "global git defaults applied"
}

_git_identity_files() {
  _write_identity "$HOME/.gitconfig-personal" "$GIT_PERSONAL_NAME" "$GIT_PERSONAL_EMAIL"
  _write_identity "$HOME/.gitconfig-work"     "$GIT_WORK_NAME"     "$GIT_WORK_EMAIL"
  ok "identity files written for $GIT_PERSONAL_EMAIL and $GIT_WORK_EMAIL"
}

_write_identity() {
  local file=$1 name=$2 email=$3
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s write %s (%s <%s>)\n' "$C_BLUE" "$C_RESET" "$file" "$name" "$email"
    return 0
  fi
  backup_file "$file"
  cat >"$file" <<EOF
# Managed by linux-setup. Loaded conditionally from ~/.gitconfig.
[user]
	name = $name
	email = $email
EOF
}

# The actual fix: before this, ~/.gitconfig-work and ~/.gitconfig-personal
# existed but nothing ever included them, so every commit used the base
# identity. Includes go at the END of the file because git applies includes in
# order and the last value wins.
_git_conditional_includes() {
  local gitver; gitver=$(git --version | awk '{print $3}')
  local block

  if version_ge "$gitver" 2.36; then
    # Identity follows the remote URL, matching the github.com-work /
    # github.com-personal host aliases these repos are already cloned with.
    # The ":*/**" tail is load-bearing. Git matches these patterns with
    # wildmatch, where "**" only spans "/" when it sits between slashes - so
    # "git@host:**" fails against "git@host:org/repo.git", while
    # "git@host:*/**" matches it and any deeper group nesting too.
    block=$(cat <<EOF
# Identity is selected by the remote URL of each repository.
#   git clone git@$SSH_HOST_WORK:org/repo.git      -> $GIT_WORK_NAME
#   git clone git@$SSH_HOST_PERSONAL:you/repo.git  -> $GIT_PERSONAL_NAME
[includeIf "hasconfig:remote.*.url:git@$SSH_HOST_WORK:*/**"]
	path = ~/.gitconfig-work
[includeIf "hasconfig:remote.*.url:git@$SSH_HOST_PERSONAL:*/**"]
	path = ~/.gitconfig-personal
EOF
)
    note "git $gitver supports hasconfig includes - identity follows the clone URL."
  else
    block=$(cat <<EOF
# git $gitver is older than 2.36, so URL-conditional includes are unavailable.
# Falling back to directory rules.
[includeIf "gitdir:$WORK_DIR/"]
	path = ~/.gitconfig-work
[includeIf "gitdir:$PERSONAL_DIR/"]
	path = ~/.gitconfig-personal
EOF
)
    warn "git $gitver < 2.36: using directory-based identity rules instead of URL-based"
    todo "Keep work repos under $WORK_DIR and personal repos under $PERSONAL_DIR, or upgrade git to 2.36+ for URL-based identity."
  fi

  write_managed_block "$HOME/.gitconfig" "$block"
  ok "conditional identity includes wired into ~/.gitconfig"
}

verify_git() {
  have_cmd git || return 1
  managed_block_present "$HOME/.gitconfig" || return 1
  # Prove the includes parse; a malformed conditional makes this exit non-zero.
  if [[ $GIT_ACCOUNTS == 2 ]]; then
    git config --global --get-regexp '^includeif\.' >/dev/null 2>&1 || return 1
  fi
  git config --global user.email >/dev/null 2>&1
}
