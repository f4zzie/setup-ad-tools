#!/usr/bin/env bash
# setup-ad-tools installer for macOS (Homebrew).
# Authorised testing only. No targets are tested and no services are started.
#
# Status: STATICALLY WRITTEN and shell-linted, but NOT executed on macOS.
# Homebrew formula names are best-effort. Several tools are Linux- or
# Windows-oriented; on macOS they are staged for transfer, not run locally.
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
AD_PLATFORM=macos
AD_GOOS=darwin
AD_SYSTEM_NOTE="System packages are installed with Homebrew (brew). Xcode Command Line Tools are required."

ad_usage() {
    printf '%s\n' \
        "Usage: $0 [-y|--yes] [--skip-system] [--require-checksums] [--dry-run] [--phase=NAME]" \
        "Installs Active Directory assessment tooling on macOS with Homebrew." \
        "Phases: all, system, python, ruby, standalone, repos, windows, powershell, verify" \
        "  -y, --yes            do not ask for confirmation before starting" \
        "  --skip-system        do not touch system packages (no brew install)" \
        "  --require-checksums  refuse any binary or archive without a published SHA-256" \
        "  --dry-run            print what would happen and change nothing" \
        "  --phase=NAME         run a single phase (default: all)" \
        "AD_DIR overrides the destination; AD_PYTHON selects the Python interpreter." \
        "Existing installations are retained. This script never deletes the AD directory."
}

assert_platform() {
    [[ "$(uname -s)" == Darwin ]] || die "install-macos.sh is for macOS. For other systems use install-arch.sh, install-debian.sh, or install-windows.ps1."
    local product="macOS"
    command -v sw_vers >/dev/null 2>&1 && product="macOS $(sw_vers -productVersion 2>/dev/null)"
    PRETTY_NAME="$product"
    if (( ! SKIP_SYSTEM )) && ! xcode-select -p >/dev/null 2>&1; then
        warn "Xcode Command Line Tools not found. Install them with: xcode-select --install"
    fi
}

install_system() {
    local -a formulae
    if ! command -v brew >/dev/null 2>&1; then
        die "Homebrew (brew) is required but not found. Install it from https://brew.sh, then re-run (or use --skip-system)."
    fi
    # coreutils provides gtimeout (used as a timeout fallback); samba provides
    # smbclient/rpcclient; openldap is keg-only and provides ldapsearch.
    formulae=(git curl wget jq xz coreutils go ruby pipx openldap samba
        hashcat john-jumbo proxychains-ng shellcheck)
    run brew update
    run brew install "${formulae[@]}"
}

# shellcheck source=lib/common.sh
. "${REPO_DIR}/lib/common.sh"
ad_main "$@"
