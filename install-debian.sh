#!/usr/bin/env bash
# setup-ad-tools installer for Debian and Ubuntu (and derivatives such as Kali).
# Authorised testing only. No targets are tested and no services are started.
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
AD_PLATFORM=debian
AD_GOOS=linux
AD_SYSTEM_NOTE="System packages are installed with apt-get after 'apt-get update'."

ad_usage() {
    printf '%s\n' \
        "Usage: $0 [-y|--yes] [--skip-system] [--require-checksums] [--dry-run] [--phase=NAME]" \
        "Installs Active Directory assessment tooling on Debian or Ubuntu." \
        "Phases: all, system, python, ruby, standalone, repos, windows, powershell, verify" \
        "  -y, --yes            do not ask for confirmation before starting" \
        "  --skip-system        do not touch system packages" \
        "  --require-checksums  refuse any binary or archive without a published SHA-256" \
        "  --dry-run            print what would happen and change nothing" \
        "  --phase=NAME         run a single phase (default: all)" \
        "AD_DIR overrides the destination; AD_PYTHON selects the Python interpreter." \
        "Existing installations are retained. This script never deletes the AD directory."
}

assert_platform() {
    [[ -r /etc/os-release ]] || die "Cannot read /etc/os-release; this script targets Debian/Ubuntu."
    # shellcheck source=/dev/null
    . /etc/os-release
    case " ${ID:-} ${ID_LIKE:-} " in
        *debian*|*ubuntu*) ;;
        *) die "install-debian.sh is for Debian/Ubuntu. For other systems use install-arch.sh, install-macos.sh, or install-windows.ps1." ;;
    esac
    PRETTY_NAME="${PRETTY_NAME:-Debian/Ubuntu}"
}

install_system() {
    local -a packages optional
    local package
    packages=(git curl wget unzip jq xz-utils ca-certificates build-essential
        python3 python3-pip python3-venv python3-dev pipx golang-go ruby ruby-dev
        ldap-utils libldap2-dev libsasl2-dev libssl-dev libffi-dev
        samba-common-bin smbclient)
    run sudo apt-get update
    run sudo apt-get install -y "${packages[@]}"
    # These are best-effort: packaging and names vary across releases.
    optional=(hashcat john proxychains4 shellcheck)
    for package in "${optional[@]}"; do
        attempt "system-${package}" run sudo apt-get install -y "$package"
    done
}

# shellcheck source=lib/common.sh
. "${REPO_DIR}/lib/common.sh"
ad_main "$@"
