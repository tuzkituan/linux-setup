# shellcheck shell=bash
mod_name="upgrade"
mod_desc="Refresh metadata and upgrade every package"
mod_group="Required"
mod_required=yes
mod_default=on
mod_distros="fedora ubuntu pop arch"

# No check_upgrade: an upgrade is never "already done".

run_upgrade() {
  info "upgrading all packages - this is usually the longest step"
  pm_upgrade || return 1

  case $DISTRO in
    ubuntu|pop) mut sudo apt-get -y autoremove ;;
  esac

  _reboot_needed && reboot_hint "kernel or core library updates from the system upgrade"
  return 0
}

_reboot_needed() {
  # `dnf needs-restarting` can take a minute; pointless when nothing was upgraded.
  [[ ${DRY_RUN:-0} -eq 1 ]] && return 1
  case $DISTRO in
    ubuntu|pop)
      [[ -f /var/run/reboot-required ]] ;;
    fedora)
      # dnf5 dropped the -r flag; either form exits non-zero when a reboot is due.
      if dnf needs-restarting -r >/dev/null 2>&1; then return 1; else
        dnf needs-restarting >/dev/null 2>&1 && return 1 || return 0
      fi ;;
    arch)
      local running installed
      running=$(uname -r | sed 's/-arch/.arch/')
      installed=$(pacman -Q linux 2>/dev/null | awk '{print $2}')
      [[ -n $installed && $running != *"${installed%%-*}"* ]] ;;
  esac
}

verify_upgrade() { return 0; }
