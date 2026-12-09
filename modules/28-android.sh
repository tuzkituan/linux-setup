# shellcheck shell=bash
mod_name="android"
mod_desc="adb and fastboot, with udev rules for phones"
mod_group="Dev tools"
mod_required=no
mod_default=on
mod_distros="fedora ubuntu pop arch"

check_android() {
  have_cmd adb && have_cmd fastboot
}

run_android() {
  case $DISTRO in
    fedora)     pm_install android-tools || return 1 ;;
    ubuntu|pop) pm_install adb fastboot || return 1
                # 51-android.rules, so phones work without root
                pm_install_optional android-sdk-platform-tools-common ;;
    arch)       pm_install android-tools || return 1
                pm_install_optional android-udev ;;
  esac
  # New rules apply to the next plug-in, not to a phone already connected.
  if [[ ${DRY_RUN:-0} -eq 0 ]] && have_cmd udevadm; then
    sudo udevadm control --reload-rules 2>/dev/null && sudo udevadm trigger 2>/dev/null || true
  fi
  ok "adb and fastboot installed"
  note "Unplug and replug a phone that was connected during setup so the udev rules apply."
}

verify_android() { check_android; }
