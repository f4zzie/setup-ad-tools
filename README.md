# setup-ad-tools

Set up a consistent Active Directory assessment toolkit on a workstation, from one
platform-specific command. The installer handles system packages, isolated Python and Ruby
environments, Go binaries, command shortcuts, and downloads of Windows tools and PowerShell
scripts.

It is a setup script, not an automated attack or vulnerability scanner. It does not ask for
domain credentials, test AD targets, or execute the Windows binaries it downloads. **Use the
installed tools only against systems you are explicitly authorised to test.**

## Supported operating systems

There are exactly four installation entry points, one per platform. There is no shared
bootstrap to run first — each script is self-contained and run directly.

| Platform | Script | Package manager | Status |
|---|---|---|---|
| Arch Linux (and Arch-based) | `install-arch.sh` | pacman | **Tested** on Arch x86_64: offline test suite and a full dry run |
| Debian / Ubuntu (and Kali) | `install-debian.sh` | apt | Implemented; shell-linted and run in CI on Ubuntu; a full install is not independently verified |
| macOS | `install-macos.sh` | Homebrew | Statically written and shell-linted; **not executed on macOS** |
| Windows | `install-windows.ps1` | winget | Statically written; parse- and analyser-checked in CI; **not executed on Windows** |

A successful run means the listed tools installed and their version/help checks passed. It does
**not** prove any tool will work against a live AD environment. Architecture detection does not
guarantee that every upstream project publishes a matching binary (see the matrix below).

## Installation

Clone the repository, review the script for your platform, then run it. Keep the `lib/`
directory beside the script; the Unix scripts source `lib/common.sh` and use `lib/assets.py`.

```bash
git clone https://github.com/f4zzie/setup-ad-tools.git
cd setup-ad-tools
```

**Arch Linux**

```bash
./install-arch.sh            # review first; --help lists the options
```

**Debian / Ubuntu / Kali**

```bash
./install-debian.sh
```

**macOS** (Homebrew must already be installed)

```bash
./install-macos.sh
```

**Windows** (PowerShell 5.1+ or PowerShell 7+, in a normal user session)

```powershell
# Review the script, then allow it to run for this session only:
powershell -ExecutionPolicy Bypass -File .\install-windows.ps1
```

Each script asks for confirmation before starting (skip it with `--yes` / `-Yes`). On Linux and
macOS, enter your `sudo` password only at the local prompt — never in a source file, a
configuration file, or a GitHub issue. On Windows the script prefers per-user installs and does
not require an administrator session.

When a run finishes, open a new terminal or load the updated command paths:

```bash
. "$HOME/.config/ad-tools/path.sh"      # Linux and macOS
```

Downloaded Windows executables and PowerShell scripts remain files for use on a Windows host.
On Linux and macOS, downloading them does not make them local applications.

## Tool compatibility matrix

How each tool is delivered per platform:

- **native** — installed and runnable on this OS.
- **staged** — downloaded for transfer to a Windows host; **not runnable** on Linux/macOS.
- **—** — not provided here; use the noted alternative.

| Tool | Kind | Arch / Debian | macOS | Windows |
|---|---|---|---|---|
| NetExec (`nxc`) | Python (pipx) | native | native | native |
| Impacket | Python (pipx) | native | native | native |
| Certipy | Python (pipx) | native | native | native |
| bloodyAD | Python (pipx) | native | native | native |
| BloodHound collector (`bloodhound-python`) | Python (pipx) | native | native | native |
| ldapdomaindump · pywerview · ldeep · DonPAPI · smbmap · Coercer · mitm6 · ACLPwn · ADExplorerSnapshot | Python (pipx) | native | native | native (mitm6 needs Npcap) |
| Evil-WinRM | Ruby gem | native | native | native |
| Kerbrute | Go binary | native | native¹ | native |
| Chisel · Ligolo-ng (proxy) | Go binary | native | native | native |
| smbclient · rpcclient | System (Samba) | native | native | — (native Windows SMB / `nxc`) |
| ldapsearch | System (OpenLDAP) | native | native² | — (use `nxc ldap` / native) |
| hashcat · John · ProxyChains | System package | native | native | — |
| enum4linux-ng · windapsearch · gMSADumper · targetedKerberoast · pyGPOAbuse · PlumHound · dnschef · Responder · ADRecon | Source checkout + venv | native | native³ | — |
| SharpHound · Rubeus · GhostPack · Certify (SharpCollection) | Windows `.exe` | staged | staged | native |
| mimikatz · LaZagne · PsExec · AdFind · Inveigh · PrintSpoofer · GodPotato · Juicy/Rogue/RemotePotato · SweetPotato | Windows `.exe` | staged | staged | native⁴ |
| PowerView · PowerUp · Inveigh.ps1 · DomainPasswordSpray | PowerShell `.ps1` | staged | staged | native |
| BloodHound GUI + Neo4j | Separate infrastructure | — | — | — |

¹ Kerbrute publishes no ARM build; Apple-Silicon macOS uses the amd64 asset under Rosetta 2.
² On macOS `ldapsearch` is keg-only; use the OpenLDAP keg path if it is not on `PATH`.
³ Responder is Linux-oriented; its poisoning features are limited on macOS.
⁴ Microsoft Defender quarantines several of these by design. The Windows script warns and does
not alter antivirus settings or add exclusions — that decision is left to you.

CrackMapExec is intentionally omitted in favour of the maintained NetExec (`nxc`). The
**BloodHound GUI and Neo4j are not deployed** by any of these scripts; only the collectors are
installed. Stand those up separately to analyse the collected data.

## Options

All four scripts accept the same options (Unix uses `--flag`, Windows uses `-Flag`):

| Unix | Windows | Effect |
|---|---|---|
| `-y`, `--yes` | `-Yes` | Do not ask for confirmation before starting. |
| `--skip-system` | `-SkipSystem` | Do not touch system packages (on Arch this skips `pacman -Syu`). |
| `--require-checksums` | `-RequireChecksums` | Refuse any binary or archive without a published SHA-256; it is skipped and reported as failed. |
| `--dry-run` | `-DryRun` | Print what would happen and change nothing — no installs, downloads, or PATH edits. |
| `--phase=NAME` | `-Phase NAME` | Run a single phase (default `all`). |
| `-h`, `--help` | `-Help` | Show usage. |

Phases: `all`, `system`, `python`, `ruby`, `standalone`, `repos`, `windows`, `powershell`,
`verify`. The `verify` phase only checks that commands exist; it does not test AD behaviour.

Environment variables:

```bash
AD_DIR="$HOME/AD" ./install-arch.sh --yes          # choose another destination
AD_PYTHON=/path/to/python3.12 ./install-arch.sh    # select the Python interpreter
REQUIRE_CHECKSUMS=1 ./install-debian.sh --yes      # same as --require-checksums
```

The default destination is `~/Desktop/AD` (`%USERPROFILE%\Desktop\AD` on Windows), holding
`bin/`, `scripts/`, `tools/`, and `logs/`. Existing contents are never deleted. `--yes` skips the
installer confirmation, not `sudo`/elevation. Do not put passwords in the script, configuration,
or repository.

## Verifying an installation

Re-run only the verification phase, which reports `OK`/`FAIL` for each expected command:

```bash
./install-arch.sh --yes --skip-system --phase=verify
```

Or load the paths and check a command yourself:

```bash
. "$HOME/.config/ad-tools/path.sh"
nxc --version
certipy --help
```

Each run writes a log directory, printed at the end: `$AD_DIR/logs/<timestamp>-<pid>/`.

- `results.tsv` — every task and its `OK`/`FAIL`/`SKIP`/`PLAN` outcome and log path.
- `sources.tsv` — source URLs, recorded hashes, and checkout commits.
- `artifacts.sha256` — hashes of the final staged Windows and PowerShell artifacts.
- per-task `.log` files and `runtimes.log`.

Review your own logs for private paths or sensitive data before sharing them. Logs and
downloaded tools are excluded from this repository by `.gitignore`.

## Updating

The scripts are idempotent and safe to re-run. Existing pipx environments and source checkouts
are kept as they are; re-running mainly re-verifies them and fills in anything missing. Use
`--skip-system` to avoid another system upgrade.

- Python tools: `pipx upgrade-all` (or `pipx upgrade <name>`).
- Ruby: `gem update evil-winrm`.
- Source-checkout tools: `git -C "$AD_DIR/tools/<name>" pull`, then re-run `--phase=repos`.
- Go binaries and Windows/PowerShell artifacts: delete the file under `$AD_DIR` (or
  `~/.local/bin`) and re-run the relevant phase to fetch the pinned version again.

This is not a locked or reproducible build; upstream requirements can change between runs.

## Uninstalling

There is no uninstaller. To remove what was installed:

```bash
rm -rf "$AD_DIR"                                   # staged tools, checkouts, logs
rm -rf "$HOME/.config/ad-tools"                    # PATH helper
# Remove the pipx tools you no longer want:
pipx uninstall netexec   # ...and the others listed by: pipx list
gem uninstall evil-winrm
# Remove launchers and standalone binaries placed in ~/.local/bin, then delete the
# "path.sh" source line from ~/.bashrc, ~/.zshrc and ~/.profile. Each file was backed
# up as <file>.ad-tools.<epoch>.bak before it was edited.
```

On Windows, remove `%AD_DIR%`, the pipx tools (`pipx uninstall ...`), and the `setup-ad-tools`
entries from your user `PATH`.

## Troubleshooting the installer

Operational problems during an assessment (DNS, Kerberos clock skew, LDAP binds, SMB
authentication) are covered in the field manual, linked below. Installation problems:

- **A command is not found after installing.** Open a new shell, or run
  `. "$HOME/.config/ad-tools/path.sh"`. Confirm `~/.local/bin` and the Ruby user gem bin are on
  `PATH`. On Windows, start a new terminal so the updated user `PATH` is picked up.
- **Python dependency conflicts.** Each Python CLI is isolated with pipx and each
  repository tool has its own virtualenv, so conflicts are contained. If one tool fails, read its
  log in the run's log directory and re-run just that phase with `--skip-system`.
- **A download is skipped as unverified.** With `--require-checksums`, assets without a published
  SHA-256 (for example Sysinternals PSTools, AdFind, and some release assets) are refused by
  design. Drop the flag to download them with a recorded local hash instead.
- **GitHub API rate limiting.** The release logic falls back to explicit release filenames when
  the API is unavailable, so a rate-limited run still proceeds for pinned tools.
- **Unsupported architecture.** The scripts handle `amd64` and `arm64` (and `armv7` on Linux).
  Some upstreams publish no ARM build — Kerbrute, for one — and those tasks will fail or fall back
  to amd64; the run reports this rather than inventing a binary.
- **Tool version differences.** Versions come from upstream at install time and are not pinned to
  a lockfile; a tool's behaviour or flags may differ from any example here.
- **Wrong platform.** Each script refuses to run on a platform it does not target and names the
  correct script to use.

## Download safety

Downloads use HTTPS. Published release digests are verified when available; otherwise a local
hash is recorded without claiming upstream authenticity, or the download is skipped entirely under
`--require-checksums`. Raw GitHub downloads resolve a branch to a specific commit. Archive
extraction rejects path traversal, absolute paths, and links, and downloaded Windows executables
are checked for the `MZ` header. These checks do not establish that upstream code or binaries are
safe; third-party compiled collections are not independently audited by this project.

## Tests

Run the offline tests and shell lint without installing anything:

```bash
python3 test-setup-ad-tools.py
shellcheck -x install-arch.sh install-debian.sh install-macos.sh lib/common.sh
```

The suite stubs the network and package managers: it covers shell syntax for all four shell
files, side-effect-free help, OS and architecture detection, dry-run behaviour, task-failure
handling, download preservation, GitHub API fallback, checksum enforcement, safe archive
handling, script validation, and launchers. CI additionally parse-checks and runs
PSScriptAnalyzer against `install-windows.ps1`, and runs ShellCheck, on every push.

Passing the tests does not establish cross-distribution compatibility or live AD functionality.

## In the field

The installed tools support an authorised internal AD assessment in a logical progression:

**Preparation → Discovery → Enumeration → Attack-path analysis → Validation → Lateral movement → Evidence → Reporting.**

A practical, tool-by-tool methodology that maps this toolkit onto that progression is drawn from
the author's field manual:

- Field manual index — <https://f4zzie.dev/notes/field-manual/>
- Active Directory enumeration — <https://f4zzie.dev/notes/field-manual/01-information-gathering/active-directory-enumeration/>
- Lateral movement — <https://f4zzie.dev/notes/field-manual/05-lateral-movement/>
- Procedures (end-to-end AD compromise) — <https://f4zzie.dev/notes/field-manual/06-procedures/>
- Toolkit (NetExec and more) — <https://f4zzie.dev/notes/field-manual/07-toolkit/>

> Account lockout, disruptive operations, and cleanup matter. Understand password-policy and
> lockout thresholds before any spraying or roasting, prefer the least intrusive technique that
> answers the question, keep credentials and tickets in private evidence storage, and record the
> exact command and output behind every finding.

## Notes

Downloaded third-party projects retain their respective licences and usage terms. This toolkit is
for authorised security testing and education only.
