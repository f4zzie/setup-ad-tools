#!/usr/bin/env bash
# setup-ad-tools installer for Arch Linux (and Arch-based distributions).
# Authorised testing only. No targets are tested and no services are started.
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
AD_PLATFORM=arch
AD_GOOS=linux
AD_SYSTEM_NOTE="System packages are installed with pacman, including a full 'pacman -Syu' upgrade."

ad_usage() {
    printf '%s\n' \
        "Usage: $0 [-y|--yes] [--skip-system] [--require-checksums] [--dry-run] [--phase=NAME]" \
        "Installs Active Directory assessment tooling on Arch Linux." \
        "Phases: all, system, python, ruby, standalone, repos, windows, powershell, verify" \
        "  -y, --yes            do not ask for confirmation before starting" \
        "  --skip-system        do not touch system packages (no pacman -Syu)" \
        "  --require-checksums  refuse any binary or archive without a published SHA-256" \
        "  --dry-run            print what would happen and change nothing" \
        "  --phase=NAME         run a single phase (default: all)" \
        "AD_DIR overrides the destination; AD_PYTHON selects the Python interpreter." \
        "Existing installations are retained. This script never deletes the AD directory." \
        "System installation includes a full system upgrade."
}

assert_platform() {
    [[ -r /etc/os-release ]] || die "Cannot read /etc/os-release; this script targets Arch Linux."
    # shellcheck source=/dev/null
    . /etc/os-release
    case " ${ID:-} ${ID_LIKE:-} " in
        *arch*|*manjaro*) ;;
        *) die "install-arch.sh is for Arch Linux. For other systems use install-debian.sh, install-macos.sh, or install-windows.ps1." ;;
    esac
    PRETTY_NAME="${PRETTY_NAME:-Arch Linux}"
}

install_system() {
    local -a packages
    packages=(git curl wget unzip jq xz ca-certificates base-devel python python-pip
        python-pipx go ruby ruby-erb openldap smbclient hashcat john proxychains-ng
        shellcheck)
    run sudo pacman -Syu --needed --noconfirm "${packages[@]}"
}

# shellcheck source=lib/common.sh
. "${REPO_DIR}/lib/common.sh"
ad_main "$@"
