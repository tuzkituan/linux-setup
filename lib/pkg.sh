# shellcheck shell=bash
# Package-manager abstraction. Modules only ever call pm_* / flatpak_* helpers
# and pkg_map, never a distro's native command directly.

# --- primitives -----------------------------------------------------------

pm_refresh() {
  case $DISTRO in
    fedora)     mut sudo dnf makecache --refresh ;;
    ubuntu|pop) mut sudo apt-get update ;;
    arch)       mut sudo pacman -Sy --noconfirm ;;
  esac
}

pm_upgrade() {
  case $DISTRO in
    fedora)     mut sudo dnf upgrade -y --refresh ;;
    ubuntu|pop) mut sudo apt-get update && mut sudo env DEBIAN_FRONTEND=noninteractive apt-get -y full-upgrade ;;
    arch)       mut sudo pacman -Syu --noconfirm ;;
  esac
}

pm_install() {
  (($# > 0)) || return 0
  # Filter out what is already installed. This keeps re-runs fast and, more
  # usefully, means a fully-provisioned machine never needs sudo at all.
  local -a want=(); local p
  for p in "$@"; do
    pm_installed "$p" 2>/dev/null || want+=("$p")
  done
  if ((${#want[@]} == 0)); then
    dim "already installed: $*"
    return 0
  fi
  set -- "${want[@]}"

  case $DISTRO in
    fedora)     mut sudo dnf install -y "$@" ;;
    ubuntu|pop) mut sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@" ;;
    arch)       mut sudo pacman -S --needed --noconfirm "$@" ;;
  esac
}

# Install packages, tolerating ones that do not exist in this distro's repos.
# Returns 0 if at least one package went in.
pm_install_optional() {
  local p any=1
  for p in "$@"; do
    [[ -n $p ]] || continue
    if pm_install "$p"; then any=0; else warn "package not available here, skipped: $p"; fi
  done
  return $any
}

pm_installed() {
  case $DISTRO in
    fedora)     rpm -q "$1" >/dev/null 2>&1 ;;
    ubuntu|pop) dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q "^install ok installed$" ;;
    arch)       pacman -Qi "$1" >/dev/null 2>&1 ;;
  esac
}

# Does this name exist in the configured repositories at all?
pm_available() {
  case $DISTRO in
    fedora)     dnf -q list --available "$1" >/dev/null 2>&1 || dnf -q list --installed "$1" >/dev/null 2>&1 ;;
    ubuntu|pop) apt-cache show "$1" >/dev/null 2>&1 ;;
    arch)       pacman -Si "$1" >/dev/null 2>&1 ;;
  esac
}

pm_remove() {
  case $DISTRO in
    fedora)     mut sudo dnf remove -y "$@" ;;
    ubuntu|pop) mut sudo apt-get remove -y "$@" ;;
    arch)       mut sudo pacman -Rns --noconfirm "$@" ;;
  esac
}

# --- vendor package files -------------------------------------------------

# The package-file extension this distro takes, for picking the right asset
# off a project's own release page.
pkg_file_ext() {
  case $DISTRO in
    fedora)     echo rpm ;;
    ubuntu|pop) echo deb ;;
    arch)       echo pkg.tar.zst ;;
  esac
}

# Install a downloaded package file. Deliberately not `dpkg -i` / `rpm -i`:
# going through the package manager means a vendor package's dependencies are
# still resolved instead of leaving it half-configured.
pm_install_file() {
  local f=$1
  case $DISTRO in
    fedora)     mut sudo dnf install -y "$f" ;;
    ubuntu|pop) mut sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "$f" ;;
    arch)       mut sudo pacman -U --noconfirm "$f" ;;
  esac
}

# Fetch a package straight from a project's download page and install it.
pm_install_url() {
  local url=$1 name=${2:-${url##*/}}
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s download %s and install it\n' "$C_BLUE" "$C_RESET" "$url"
    return 0
  fi
  local tmp; tmp=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" RETURN
  info "downloading $name"
  download "$url" "$tmp/$name" || { err "download failed: $url"; return 1; }
  pm_install_file "$tmp/$name"
}

# --- third-party repositories --------------------------------------------

# rpm_repo <filename-without-ext> <heredoc-content-on-stdin>
rpm_repo() {
  local name=$1 file="/etc/yum.repos.d/$1.repo"
  if [[ -f $file ]]; then
    dim "repo already present: $name"
    cat >/dev/null   # drain stdin
    return 0
  fi
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s create %s\n' "$C_BLUE" "$C_RESET" "$file"
    cat >/dev/null
    return 0
  fi
  sudo tee "$file" >/dev/null
  sudo chmod 644 "$file"
  ok "added repo $name"
}

# apt_repo <name> <key-url> <repo-url> <suite> <components>
# Writes a keyring under /etc/apt/keyrings and a matching .list entry.
apt_repo() {
  local name=$1 keyurl=$2 repourl=$3 suite=$4 comps=$5
  local keyring="/etc/apt/keyrings/$name.gpg"
  local listfile="/etc/apt/sources.list.d/$name.list"
  local arch; arch=$(dpkg --print-architecture)

  # /etc is root-owned, so this needs sudo rather than the plain ensure_dir.
  [[ -d /etc/apt/keyrings ]] || mut sudo install -d -m 0755 /etc/apt/keyrings

  if [[ ! -f $keyring ]]; then
    if [[ ${DRY_RUN:-0} -eq 1 ]]; then
      printf '%s[dry-run]%s import key %s -> %s\n' "$C_BLUE" "$C_RESET" "$keyurl" "$keyring"
    else
      curl -fsSL --retry 3 "$keyurl" | gpg --dearmor | sudo tee "$keyring" >/dev/null \
        || { err "failed to import signing key for $name"; return 1; }
      sudo chmod 644 "$keyring"
    fi
  fi

  local line="deb [arch=$arch signed-by=$keyring] $repourl $suite $comps"
  if [[ -f $listfile ]] && grep -qF "$repourl" "$listfile" 2>/dev/null; then
    dim "repo already present: $name"
    return 0
  fi
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s write %s (%s)\n' "$C_BLUE" "$C_RESET" "$listfile" "$line"
    return 0
  fi
  printf '%s\n' "$line" | sudo tee "$listfile" >/dev/null
  ok "added repo $name"
}

# --- AUR (arch only) ------------------------------------------------------

aur_helper() {
  if have_cmd paru; then echo paru
  elif have_cmd yay; then echo yay
  else echo ""; fi
}

# Build and install paru so Chrome/Edge/VS Code have a path on Arch.
ensure_aur_helper() {
  is_arch || return 0
  [[ -n $(aur_helper) ]] && return 0
  info "bootstrapping the paru AUR helper (needed for Chrome, Edge and VS Code)"
  pm_install base-devel git || return 1
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s build and install paru from the AUR\n' "$C_BLUE" "$C_RESET"
    return 0
  fi
  local build; build=$(mktemp -d)
  (
    cd "$build" || exit 1
    git clone --depth 1 https://aur.archlinux.org/paru-bin.git || exit 1
    cd paru-bin || exit 1
    makepkg -si --noconfirm
  ) || { rm -rf "$build"; err "paru bootstrap failed"; return 1; }
  rm -rf "$build"
  have_cmd paru
}

aur_install() {
  # Under --dry-run the helper bootstrap is only described, never performed, so
  # there is no paru to find afterwards. Report the intent instead of failing.
  if [[ ${DRY_RUN:-0} -eq 1 ]]; then
    printf '%s[dry-run]%s install from the AUR: %s\n' "$C_BLUE" "$C_RESET" "$*"
    return 0
  fi
  local helper; helper=$(aur_helper)
  [[ -n $helper ]] || { ensure_aur_helper || return 1; helper=$(aur_helper); }
  [[ -n $helper ]] || { err "no AUR helper available"; return 1; }
  mut "$helper" -S --needed --noconfirm "$@"
}

# --- flatpak --------------------------------------------------------------

ensure_flatpak() {
  have_cmd flatpak || pm_install flatpak || return 1
  if ! flatpak remotes 2>/dev/null | grep -q '^flathub'; then
    mut sudo flatpak remote-add --if-not-exists flathub \
      https://dl.flathub.org/repo/flathub.flatpakrepo || return 1
  fi
  return 0
}

flatpak_installed() {
  flatpak list --app --columns=application 2>/dev/null | grep -qx "$1"
}

flatpak_install() {
  local app=$1
  flatpak_installed "$app" && { dim "flatpak already installed: $app"; return 0; }
  mut sudo flatpak install -y --noninteractive flathub "$app"
}

# --- name mapping ---------------------------------------------------------
# One generic name in, this distro's package name out. Empty output means
# "no native package here" and the caller should use its fallback.

pkg_map() {
  local g=$1
  case $g in
    git)          echo git ;;
    curl)         echo curl ;;
    zsh)          echo zsh ;;
    fish)         echo fish ;;
    unzip)        echo unzip ;;
    flatpak)      echo flatpak ;;
    jq)           echo jq ;;

    gh)           case $DISTRO in fedora) echo gh ;; arch) echo github-cli ;; *) echo gh ;; esac ;;

    chrome)       case $DISTRO in
                    fedora) echo google-chrome-stable ;;
                    arch)   echo google-chrome ;;     # AUR
                    *)      echo google-chrome-stable ;;
                  esac ;;
    edge)         case $DISTRO in
                    fedora) echo microsoft-edge-stable ;;
                    arch)   echo microsoft-edge-stable-bin ;;  # AUR
                    *)      echo microsoft-edge-stable ;;
                  esac ;;
    vscode)       case $DISTRO in
                    fedora) echo code ;;
                    arch)   echo visual-studio-code-bin ;;     # AUR
                    *)      echo code ;;
                  esac ;;

    build-essential) case $DISTRO in
                    fedora) echo "gcc gcc-c++ make" ;;
                    arch)   echo base-devel ;;
                    *)      echo build-essential ;;
                  esac ;;
    *) echo "" ;;
  esac
}

# Install by generic name. Word-splitting is intentional: a mapping can
# expand to several packages.
pm_install_generic() {
  local g pkgs
  for g in "$@"; do
    pkgs=$(pkg_map "$g")
    if [[ -z $pkgs ]]; then
      warn "no native package mapping for '$g' on $DISTRO"
      continue
    fi
    # shellcheck disable=SC2086
    pm_install $pkgs || return 1
  done
}
