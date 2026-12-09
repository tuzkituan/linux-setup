# shellcheck shell=bash
# Distro detection. Everything downstream branches on $DISTRO, which is
# normalised to one of: fedora | ubuntu | pop | arch

DISTRO=""          # normalised family target
DISTRO_ID=""       # raw ID from os-release
DISTRO_PRETTY=""
DISTRO_VER=""
DISTRO_CODENAME=""  # apt only: noble, jammy, ...
PKG_FAMILY=""      # rpm | deb | arch
DISTRO_EXACT=1     # 0 when we mapped a derivative onto a parent

_osr() { ( . /etc/os-release 2>/dev/null; eval "printf '%s' \"\${$1:-}\"" ); }

detect_distro() {
  [[ -r /etc/os-release ]] || die "/etc/os-release is missing - cannot identify this system."

  DISTRO_ID=$(_osr ID)
  DISTRO_PRETTY=$(_osr PRETTY_NAME)
  DISTRO_VER=$(_osr VERSION_ID)
  DISTRO_CODENAME=$(_osr UBUNTU_CODENAME)
  [[ -n $DISTRO_CODENAME ]] || DISTRO_CODENAME=$(_osr VERSION_CODENAME)
  local like; like=$(_osr ID_LIKE)

  case $DISTRO_ID in
    fedora)                       DISTRO=fedora ;;
    pop)                          DISTRO=pop ;;
    ubuntu)                       DISTRO=ubuntu ;;
    arch)                         DISTRO=arch ;;
    nobara|ultramarine|rhel|centos|almalinux|rocky)
                                  DISTRO=fedora; DISTRO_EXACT=0 ;;
    linuxmint|neon|elementary|zorin|debian|raspbian)
                                  DISTRO=ubuntu; DISTRO_EXACT=0 ;;
    manjaro|endeavouros|cachyos|garuda|artix)
                                  DISTRO=arch;   DISTRO_EXACT=0 ;;
    *)
      case " $like " in
        *" fedora "*|*" rhel "*)  DISTRO=fedora; DISTRO_EXACT=0 ;;
        *" ubuntu "*|*" debian "*) DISTRO=ubuntu; DISTRO_EXACT=0 ;;
        *" arch "*)               DISTRO=arch;   DISTRO_EXACT=0 ;;
        *) die "Unsupported distribution: ${DISTRO_PRETTY:-$DISTRO_ID}. Supported: Fedora, Ubuntu, Pop!_OS, Arch (and close derivatives)." ;;
      esac ;;
  esac

  case $DISTRO in
    fedora)      PKG_FAMILY=rpm ;;
    ubuntu|pop)  PKG_FAMILY=deb ;;
    arch)        PKG_FAMILY=arch ;;
  esac

  [[ -n $DISTRO_PRETTY ]] || DISTRO_PRETTY="$DISTRO_ID $DISTRO_VER"
  # Ubuntu-family repos need a codename; fall back to the newest LTS we know.
  if [[ $PKG_FAMILY == deb && -z $DISTRO_CODENAME ]]; then
    DISTRO_CODENAME=noble
  fi
}

# True when the running system is one of the four first-class targets.
distro_is_derivative() { [[ $DISTRO_EXACT -eq 0 ]]; }

# Convenience predicates used all over the modules.
is_fedora() { [[ $DISTRO == fedora ]]; }
is_arch()   { [[ $DISTRO == arch ]]; }
is_deb()    { [[ $PKG_FAMILY == deb ]]; }
is_pop()    { [[ $DISTRO == pop ]]; }
