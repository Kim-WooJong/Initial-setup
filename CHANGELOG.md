# Changelog

## 0.27.1

- Keep routine commands under `dotctl` and move optional and older tooling out of the default shell surface. `dotctl advanced` can still invoke the extended command set, and the core synchronization aliases remain compatible.
- Keep PowerShell source bytes on LF across checkouts so Git installs and release archives match the same manifest.

- Add one-time `dotctl config ssh --enable-auto` for the directory provider. Newly discovered supported private keys directly under this machine’s `~/.ssh` become local sync changes; the next eligible `dotctl sync` encrypts and verifies them into the existing `private/secrets/ssh/` store. Default off; no automatic overwrite of colliding key names, no key contents in diagnostics.

## 0.27.0

Candidate — not published.

- Keep named work-folder paths under `config.local.work_folders`. A local entry overrides the shared default; cloud payloads, discovery and restore exclude the machine-local paths, without adding a device backup.

- Add opt-in whole-payload age snapshots through `dotctl encrypted`, with scoped SSH/rclone discovery, device-specific recovery, a read-only migration preview, immutable revisions, and no automatic live restore. Existing aliases retain legacy behavior on unenrolled hosts; enrolled hosts use encrypted backup for `dotctl sync`.

- Synchronize proven latest directory-provider changes using component baselines and unique revision ancestry, not file/export timestamps. Exact convergence can advance the baseline without reapplying settings; independent edits remain explicit choices. Protected files are tracked even with their feature disabled, and provider/staging races fail closed.
- Add `dotvault ssh-key candidates` and selected enrollment (`select --names name1,name2`, interactive selection, and dry-run). Registered key rotation remains automatic; explicit same-name replacement uses `add NAME --overwrite` with verified encrypted backups. Unselected keys are not enrolled.
- Prevent stale-peer/fresh same-name SSH keys from silently replacing published keys. SSH receive batches pre-stage pairs, enforce plaintext ACLs, retain private/public recovery copies, and roll back committed pairs on failure. Verification compares exact secret bytes in memory.
- Expose `dotctl push --local-wins` as the explicit reviewed direction for ambiguous local-authoritative replacement. Existing operational conflicts require review after all participating PCs are upgraded; this source change does not deploy or resolve them automatically.

- `rpool-install --version` accepts explicit SemVer prerelease tags such as `v2.23.0-rc.1` (leading `v` optional). The default remains the latest stable release; checksum verification, binary backups, and the running-process guard are unchanged.

## 0.26.2

- Windows secret-path hardening no longer aborts on filesystems without NTFS ACLs. `private-directory`/`private-file` tried to apply an owner-only ACL (`protect-secret-path.ps1`) and failed hard when the secret lived on a cloud-synced folder (e.g. a Proton Drive checkout), which `.SetAccessControl()` rejects — blocking `dotvault ssh-key add`/`add-all` and rpool secret capture on Windows. The ACL is now best-effort: on failure it warns and continues, because the payload is already age-encrypted (defense-in-depth only). A real NTFS volume still gets the owner-only ACL.
- Release-consistency fix: `tools/cloudwins/Cargo.toml`, `cleanup-release-junk.nu` `RELEASE_VERSION`, `CHANGELOG.md` and `RELEASE-MANIFEST.json` are realigned with `VERSION` (0.26.1 had bumped `VERSION`/`README` only, so `validate-project`/cleanup reported a version mismatch).

## 0.26.1

- Fix `dotenv` (and `dotvault edit-identity`) hanging the terminal on Windows. `run-command --live` captured the child's stdout through `tee`/`complete`, so a TUI editor (nvim) could not attach to the real terminal and froze with Ctrl+C unresponsive. New `run-command --interactive` mode runs the editor attached to the terminal with no capture.
- `rpool-local-hash` tolerates a failing rpool `export`. rpool 2.14+ refuses to export without an `rclone.conf`, which a fresh machine lacks until the same pull restores it; the sync fingerprint now falls back to a stable marker instead of aborting the whole sync.

## 0.26.0

- Add `.gitattributes` enforcing LF line endings for text/shell/nu files (CRLF only for `*.ps1`/`*.bat`). A Windows `git` checkout with `core.autocrlf=true` had rewritten `*.sh`/`*.nu` to CRLF, which synced to macOS and broke `/bin/sh` (acquire-operation-lock.sh "syntax error near unexpected token ')'", LOCK_CREATE_FAILED) and desynced manifest hashes. Now every checkout keeps LF regardless of platform.


- New `rpool-install` command: installs or updates the RPool binary from its public GitHub releases (https://github.com/Kim-WooJong/RPool) into `~/.cargo/bin`, where `resolve-rpool-executable` finds it without a PATH change and which is machine-local (never the cloud-synced checkout). Auto-detects OS/arch and the matching asset, verifies the download against `SHA256SUMS.txt` before replacing anything, backs up the previous binary (`.prev`), installs `rpool-gui` too when present, removes the macOS quarantine attribute, and confirms `rpool --version`. `--version vX.Y.Z` (default latest), `--check` compares installed vs target only. Idempotent (no-op when already current); refuses to replace a running/mounted rpool; reports network/rate-limit failures; ARM Linux/Windows report "unsupported". No background or scheduled updates — it runs only when invoked. New `scripts/modules/rpool-install.nu`, `scripts/rpool-install.nu`, `scripts/rpool-install-test.nu`.
- Fix cross-OS Nushell startup: `platform.nu` (sourced by the synchronized `config.nu`) is now created on every OS, so a `config.nu` synced from macOS/Linux no longer makes Windows Nushell fail to start with "File not found: ~/.config/dotfiles/platform.nu".
- dotpull no longer fails on a machine that does not have rpool installed. When the synced source contains an rpool artifact but this machine has no rpool (and no active rpool settings), the rpool restore is skipped with a warning and the rest of the pull proceeds; it still fails closed if active rpool settings exist but the CLI is missing. Install rpool (or set RPOOL_BIN) and re-run dotpull to restore rpool settings.

- The "age identity is not the vault recipient" readiness message now names the exact fix (`dotvault rekey --execute` to adopt this identity as the recipient, or `dotvault edit-identity` to restore the shared identity) and notes that `dotctl verify` tests real decryption. This recipient-vs-identity drift (from running `dotvault init` separately on each machine) — not any OS path difference — is what blocks cross-machine pull; `dotvault rekey --execute` aligns a machine whose identity already decrypts the synced data.

- Sync no longer aborts on cloud-client conflict copies in the private source. Files whose names look like a sync-client conflict copy (containing "# Edit conflict", "sync-conflict" or "conflicted copy", e.g. the ones Proton Drive/Dropbox create) are ignored by the publish audit and manifest instead of failing `dotpush` with "...allowed in the portable rpool sync payload" / "Only named .age ciphertext files...". Delete the stray copy from the private source at your convenience.
- New age-encrypted SSH private key sync. `dotvault ssh-key add-all` enrolls every private key in `~/.ssh` at once (skipping `.pub`, certificates, `config`, `known_hosts` and PuTTY `.ppk`; idempotent), and `dotvault ssh-key add <name>` enrolls `~/.ssh/<name>`: the private key is encrypted to the vault recipients at `<data_root>/secrets/ssh/<name>.age` (the set of those files is the manifest — no extra metadata is published); `dotpush` re-encrypts changed enrolled keys and `dotpull` restores them to `~/.ssh/<name>` with owner-only permissions, backing up any existing local key first. `dotvault ssh-key remove`/`list` manage enrollment; `dotctl verify` reports per-key match/differ. Plaintext private keys never enter the chezmoi tree and are never printed; restore fails closed without the vault identity. New `scripts/modules/ssh-key-sync.nu`, `scripts/ssh-key-sync-test.nu`.

## 0.24.0

- New `dotvault edit-identity` (`scripts/edit-identity.nu`): opens the machine-local age identity (`~/.config/dotfiles/age/identity.txt`, or the path in the vault policy) in an editor — default `nvim`, `--editor`/`--editor-argument` to override — so it can be set to the same private key as another machine. Creates the file owner-only if missing, re-restricts permissions after editing, validates it with `age-keygen -y`, and reports whether its public key matches the vault recipient (with the next step on a mismatch). Local only: no provider is read or written and the secret value is never printed. New `edit-identity-test.nu`.

## 0.23.1

- The repository no longer ships the internal `.project/` work notes (they contained machine-specific paths); `.project/` is git-ignored. Copies that still have it lose it on the next `prune-obsolete.nu --execute`.

## 0.23.0

- New `scripts/prune-obsolete.nu` for the copy-over-existing-folder update workflow: lists (preview) or deletes (`--execute`) files not in `RELEASE-MANIFEST.json`, removes folders left empty, never touches `private/`, `.git/` or `tools/cloudwins/target/`, refuses when VERSION and the manifest disagree, and reports missing/modified release files. The setup preflight's manifest-difference notice now points to it. New `prune-obsolete-test.nu`.
- New `dotvault rekey [--execute]`: after an identity/recipient mismatch, makes this machine's age identity the only vault recipient (policy backed up under `~/.config/dotfiles/vault-backups/`); the next `dotpush` re-encrypts rclone.conf and rpool crypt passwords for it. Other machines then need this identity file.
- rclone capture no longer reuses an existing encrypted copy that this machine cannot decrypt (for example after a rekey), even when the recorded hashes are unchanged.
- `dotctl verify` explains a decryption failure with matching local keys as "encrypted for a different key (another machine ran dotvault rekey)". The rpool e2e covers mismatch -> rekey -> dotpush -> verify on both machines.

## 0.22.1

- New age key check: `identity-recipient-status` (vault.nu) derives the local identity's public key with `age-keygen -y` and checks it is a vault recipient. `dotctl verify` shows it first ("age keys"), and `dotctl config rclone`/doctor show an "Identity key" line; Pull is no longer reported READY when the identity is not a recipient (encrypted copies could never be decrypted there). Public keys only.
- `dotctl verify` reports rpool crypt passwords that cannot be decrypted as `decrypt-failed` (private copy) or `decrypt-failed-local` (fresh export, i.e. the vault recipient is not this identity) instead of "DIFFER".

## 0.22.0

- New read-only `dotctl verify` (`scripts/verify-sync.nu`): compares this machine's `rclone.conf` with the private encrypted copy (decrypted in memory; per-remote/key names, OAuth token-only refresh reported as normal) and this machine's rpool settings and crypt passwords with the private artifact (fresh export to a private stage, differing settings sections named, `rpool import --dry-run` must pass). Never writes the private source or live config and never prints secret values; `--json` output, exit 1 on a difference.
- rclone.conf parsing/comparison moved to `scripts/modules/rclone-compare.nu` (shared by the crypt fingerprint and verification); new `rclone-compare-test.nu`; the rpool two-machine e2e now checks `dotctl verify` before publish, after pull, after the round trip, and for token-only refresh.
- Existing installs: the command list changed, so run `scripts/refresh-commands.nu` once (or setup) to get `dotctl verify` in the shell.

## 0.21.0

- The private data location is now fixed to `<checkout>/private`. Commands resolve `data_root` as `<tools_root>/private` regardless of the saved value (`core.nu` `fixed-private-context`), so a `data_root` saved by an older version (the checkout's parent folder or `../home`) is ignored: setup prints a notice and starts fresh in `private/`; the old folder is never read, changed or deleted. `--data-dir` is accepted only in isolated test mode. `relocate-private-data.nu` and its move/adopt modes are removed.

## 0.20.0

- Fix two stale test fixtures that kept the release gates red: the sandbox setup self-test now strips ANSI colors before matching `Mode : initial/existing`, and the partial-extraction entrypoint test copies setup.nu's computed parse-time closure (now including `console.nu` and `nushell-config-dir.nu`).
- New installations store the synchronized private settings in `<checkout>/private` (next to `setup.nu`, git-ignored) instead of the sibling `../home`. `private/` is excluded from release manifests, `dotupgrade` verification, `cleanup-release-junk.nu`, syntax and project validation (new `scripts/checkout-private-test.nu`). Existing installations move with `scripts/relocate-private-data.nu --execute` (default destination is now `<checkout>/private`); this also fixes `dotpush` failing with "Only rpool/config/portable-config.json ... File: rpool/Cargo.lock" when `data_root` is a parent folder that contains rpool source code (covered by a new legacy-parent e2e scenario). Machine-local state, vault policy and age identity stay in `~/.config/dotfiles`. Cloud-wins cannot target a data root inside the checkout. The relocation test now resolves macOS temp symlinks and passes.
- Cleanup: remove the orphaned Nu binary extractors (`scripts/posix/extract-nu-runtime.sh`, `scripts/windows/extract-nu-runtime.ps1`; superseded since the native bootstrap change), the unused `scripts/rclone-config-path.nu`, and the copied-module dependency list/closure check made obsolete by the command shim (generating the shim now validates the checkout).
- Installed commands now run from the checkout: `refresh-commands.nu`/setup install a small generated `~/.config/nushell/modules/dotfiles.nu` shim (no imports) instead of copying 14 runtime modules. Each command forwards to `<tools_root>/scripts/dotcmd.nu`, which loads the checkout's `dotfiles.nu`, converts arguments by the real signature, and runs it, so checkout script/module edits apply without setup or refresh. A signature hash in the shim makes the runner print a refresh hint when commands or flags change. `dotpull --reload` reloads the user's own shell. Existing installs: run `scripts/refresh-commands.nu` once from the checkout. Shim flags have no tab-completion; `--help` shows a generated usage line. New `scripts/command-shim-test.nu`; the rpool two-machine e2e now calls dotpush/dotpull through the shim. The refresh test fixture now declares schema 5.
- Fix RPool crypt-password-only changes being invisible to the local sync fingerprint when `rclone.conf` sync is disabled: with an artifact-capable rpool, the fingerprint now includes a SHA-256 digest of the active `rclone.conf` crypt sections (OAuth token refreshes of other remotes are ignored), so auto-sync and push detect the change. New `scripts/rpool-two-machine-test.nu` runs a real two-sandbox push/pull (rpool, age, chezmoi, rclone; skipped when missing).
- RPool settings sync now carries crypt-remote passwords: with an artifact-capable rpool (`rpool export`/`rpool import`, 0.7.x), `dotpush` writes `rpool/config/portable-config.json` plus age-encrypted `rpool/secrets/rclone.age` (vault recipient), and `dotpull` imports it with a dry-run first, after the encrypted `rclone.conf` commit. Pulls fail before live changes when an incoming crypt vault cannot be decrypted. Unchanged settings/secrets keep the existing files. Legacy JSON-only bundles are still restored and are migrated to the new layout on the next capture.
- Fix `bootstrap.sh` on macOS's default bash 3.2: empty optional-argument arrays no longer abort under `set -u`, so the pinned Nushell release fast path and the Cargo fallback both work on a stock Mac.
- Route the remaining direct `str lowercase` calls (setup-main, update, nushell-config-dir) through the version-aware `text-case.nu` adapter so Nushell 0.109.1-0.113.x can parse setup; project validation now rejects direct `str lowercase`/`str uppercase` outside the modern adapter.
- `dotpull --source-only` no longer lets the next push silently re-capture stale live files over the fetched private changes: directory/transport-only source-only pulls no longer advance the baseline, and revision-store source-only pulls leave a pending marker that blocks automatic pushes and manual pushes whose live files still differ. `dotresolve` "Save this machine" remains an explicit local-wins push (`--local-wins`).
- Live `dotrollback` now runs the same local-change guard and `before-rollback` local backup as a normal pull (new `--discard-local` override).
- Exclude Nushell history files from the local sync fingerprint so ordinary shell use is not treated as a configuration change (the stored local baseline differs once after upgrading).
- `dotvault migrate-rclone` choosing ACTIVE no longer copies the live plaintext `rclone.conf` into the synchronized private folder; the legacy copy is left superseded (or removed with `--remove-legacy`).
- An rclone pull whose ciphertext is unchanged since the last synchronization no longer restores it over a locally refreshed `rclone.conf` (OAuth token rollback); plaintext restore backups are pruned to the newest five.
- `dotfiles-secrets.nu` is created/edited with owner-only permissions on POSIX.
- Push/pull select the Nushell runtime like auto-sync (current supported Nu or cached managed runtime) instead of requiring a live crates.io query and the newest release; offline push/pull works and a newer crates.io release no longer forces a Cargo build.
- Build/toolchain output from the runtime gate goes to stderr so captured single-path stdout protocols stay intact; `setup.nu` delegates an unsupported Nushell to bootstrap before running the preflight.
- `prepare-nu-release.sh`: correct single-backslash archive member rejection, exit 129/130/143 after signal cleanup, and pipefail-safe musl detection.
- cloudwins: resolve symlinked ancestors of source/target/state roots (for example macOS `/tmp`) while still rejecting symlinks inside managed trees; ignore foreign entries in `state/runs/`; ignore the tool's own stale temp files in target scans.

## 0.19.2

- Fix Windows runtime-module closure validation by comparing expanded dependency paths instead of separator-sensitive relative-path strings.
- Correct erroneous double-backslash normalization literals in command-runtime validation, release cleanup, and project validation so Windows `\` paths normalize consistently.
- Keep the canonical 14-module installed runtime closure unchanged; this release fixes validation/path normalization rather than adding another dependency.

## 0.19.1

- Fix installed Nushell command startup after the v0.19.0 helper consolidation by deploying the complete parse-time dependency closure for `dotfiles.nu`, not only the original four runtime modules.
- Centralize the installed command-runtime module set in `scripts/modules/command-runtime.nu` and reuse it from private-source initialization, local command refresh, refresh regression coverage, and project validation.
- Preserve nested runtime module paths such as `compat/case-legacy.nu` / `compat/case-modern.nu` during copy, backup, rollback, and private-source seeding.
- Add a static runtime-closure guard that follows every `.nu` `path self` dependency in the installed module set and fails validation if a newly introduced parse-time module is not deployed.

## 0.19.0

- Reduce shared-module API surface by making internal helpers private and removing dead exports while preserving the public `dotctl` / legacy command set.
- Route machine config, provider config, Cloud-wins config, sync state, provider state, and vault state through canonical owner modules instead of ad-hoc production writers; keep raw transaction rollback writes explicit where byte-for-byte recovery is required.
- Consolidate repeated home/config/VS Code path discovery and NUON parsing into shared helpers, while retaining bootstrap- and compatibility-sensitive local implementations where centralization would weaken early-startup support.
- Make `dotctl` the canonical command surface and keep existing `dot*` commands as thin compatibility wrappers over the same private implementations rather than having primary commands depend on legacy wrappers.
- Remove the obsolete `scripts/verify-0.13.2.nu` wrapper and keep historical data-format compatibility tests separately from retired command aliases.
- Eliminate active Nushell 0.114+ case-conversion deprecation warnings by routing release cleanup through the version-aware `text-case.nu` adapter; legacy syntax remains isolated to the pre-0.114 compatibility module and warning fixture.
- Reorganize README, START_HERE, command reference, architecture, synchronization, troubleshooting, and Cloud-wins guidance around the compact `dotctl` routine interface, with advanced and compatibility commands documented separately.
- Extend static maintenance guards for canonical state writers, primary-command direction, deprecated case commands, module imports, and release inventory consistency.

## 0.18.8

- Start incremental state-schema migration work with one shared registry for `sync-state`, `provider-state`, and `vault` records while leaving the existing machine-config `SCHEMA_VERSION=5` migration unchanged.
- Add verified owner-only migration backups and an atomic commit/rollback primitive for future state migrations; no sync/provider/vault state file is rewritten automatically in this step.
- Extend `dotmigrate --check` with a read-only inventory of legacy/scoped sync state, provider state, and vault files so upcoming migrations can be reviewed before they are enabled.
- Keep current legacy `version` fields readable during the transition while defining `schema_version` as the canonical field for migrated state records.
- Add explicit sync-state `2 -> 3`, provider-state `1 -> 2`, and vault `1 -> 2` migration paths with legacy readers, canonical writers, verified backups, atomic replacement, future-schema guards, and owner-only vault migration handling.
- Keep vault migration scoped to the machine-local policy only; the age private identity is never copied into migration backups or rewritten by schema migration.
- Make `dotmigrate` the single schema-write entrypoint: preflight every machine/sync/provider/vault state, create and verify every recovery backup before the first commit, recheck live hashes, and roll back committed files in reverse order on failure.
- Route setup through the same all-state migration transaction instead of directly migrating only machine config, and remove the now-redundant per-state migration/status scripts and standalone commit path.
- Add shared read-only schema health to `dotdoctor`, including CURRENT / MIGRATION NEEDED / BLOCKED / INVALID / NOT INITIALIZED reporting without mutating state or bypassing the transaction.
- Add `cleanup-release-junk.nu` for conservative version-close cleanup of known editor/build/cache artifacts; no-op successfully when nothing matches, with `--check` for read-only review.
- Complete the schema migration architecture/validation inventory and restore README/version documentation consistency found during the final static audit.
- Close final transaction safety gaps by rechecking the machine-config backup SHA-256 inside transaction-mode migration and preserving a `rollback-failed` transaction status if an individual state cannot restore its verified backup.

## 0.18.7

- Simplify the primary `dotctl pull` interface by removing the redundant `--backup` flag; every normal pull already creates a verified `before-verified-pull` local backup before live configuration changes.
- Stop coupling a backup request to `--force` in the primary command surface. The legacy `dotpull --backup` behavior remains available unchanged for compatibility with existing scripts that explicitly request an additional named backup.
- Add concise flag descriptions to `dotctl pull` so completion distinguishes normal pull controls from advanced conflict/force overrides.

## 0.18.6

- Route the primary human-readable output of `dotstatus`, `dotdoctor`, vault/rclone reconciliation, `dotrun`, `dotupdate`, and `dotupgrade` through the shared `console.nu` presentation layer.
- Standardize terminal semantics: headings magenta, labels/info cyan, successful states green, warnings/cancellations yellow, and failures/recovery failures red while continuing to respect `NO_COLOR`.
- Extend shared child-output coloring for vault/rclone/push/pull/encrypted status tags without changing raw structured tables, event logs, or live external-program streams.
- Keep diagnostics details, machine-readable values, paths, hashes, and IDs copyable by coloring only their labels/status markers where practical.

## 0.18.5

- Add one read-only rclone readiness inspector shared by `dotctl config rclone` / `dotrclone` and `dotdoctor`.
- Report active rclone config discovery, `rclone` / `age` / `age-keygen` health, vault policy, age recipient count, local age identity, and encrypted `secrets/rclone.age` availability separately.
- Split encrypted-sync readiness into independent `Push` and `Pull` results so a recipient-only machine can be recognized as push-capable while a missing identity or ciphertext keeps pull unavailable.
- Keep readiness inspection non-mutating: it never registers vault entries, creates keys, rewrites policy, or changes `rclone.conf`.

## 0.18.4

- Route `dotrclone --capture` through the same active-path discovery, unchanged-content reuse, encryption, and sync-state implementation used by automatic `dotpush`.
- Route `dotrclone --restore` through the authenticated staging, SHA-256 recheck, recovery-backup, and transactional commit implementation used by automatic `dotpull`.
- Add `--capture` / `--restore` to `dotctl config rclone` so manual rclone synchronization stays inside the compact primary command surface while legacy `dotrclone` remains compatible.
- Make manual rclone capture/restore fail clearly when the machine profile has `rclone_config` disabled instead of silently doing nothing.

## 0.18.3

- Add automatic rpool v0.5.3+ portable configuration capture on `dotpush` and import on `dotpull`.
- Synchronize only `rpool/portable-config.json`; rclone credentials remain in the separate age-encrypted vault.
- Restore rpool after the incoming rclone config so portable remote/default-path references use the current remotes.
- Add `dotctl config rpool` status/manual capture/restore controls while keeping rpool optional on machines where it is not installed.

## 0.18.2

- Authenticate/decrypt an incoming `secrets/rclone.age` into a restricted machine-local staging directory before `dotpull` starts chezmoi or other live configuration changes.
- Commit the exact pre-authenticated plaintext later in the pull transaction instead of decrypting the ciphertext again after local apply has already started.
- Fail closed before live apply when the age identity is missing/wrong, ciphertext is corrupt, or the ciphertext changes during authentication; clean restricted staging on failed local apply.
- Recheck both the ciphertext SHA-256 and active rclone config destination before commit, preserve the previous local config in the existing verified recovery area, and keep unchanged encrypted config on the fast path.

## 0.18.1

- Treat `age`/`age-keygen` as required setup dependencies whenever `features.rclone_config` is enabled, independently of the optional `cli_tools` feature.
- Reuse the existing cross-platform package installer in a required-single-package mode instead of adding age to the normal optional CLI manifest.
- Add verified package mappings for WinGet (`FiloSottile.age`), Homebrew (`age`), and supported Linux package managers (`age`), and require both `age --version` and `age-keygen --version` to succeed before the dependency is considered healthy.

## 0.18.0

- Make encrypted rclone configuration part of normal synchronization: when `rclone_config` is enabled, `dotpush`/`dotctl push` always capture the active `rclone.conf` into the age-backed `secrets/rclone.age`, and `dotpull`/`dotctl pull` authenticate and restore it automatically.
- Lazily register/migrate the machine-local `rclone` vault entry for existing vaults and enable automatic capture/restore flags. New vault initialization registers rclone with automatic synchronization enabled.
- Track machine-local plaintext/ciphertext SHA-256 pairs so unchanged rclone configuration reuses the existing age ciphertext instead of generating a new randomized file on every push/pull.
- Preserve the previous local `rclone.conf` in a private verified recovery directory before an incoming encrypted config replaces it. The age identity remains machine-local and is never synchronized.
- Add the compact `dotctl ...` primary command family for day-to-day use (`status`, `diff`, `push`, `pull`, `sync`, `backup`, `restore`, `config`, `preflight`, `doctor`, `update`) while keeping all existing `dot*` commands compatible for advanced workflows.

## 0.17.1

- Restore `dotpush` as an explicit local-authoritative conflict resolution for the `directory`/cloud-client provider. When the provider changed since the saved baseline, a manual `dotpush` now preserves a verified recovery copy under `~/.config/dotfiles/sync-recovery/<id>` before recapturing local configuration. Automatic/background pushes retain the strict saved-baseline guard.
- Make manual `dotpull` usable without memorizing a destructive flag: when post-baseline local edits are detected, show the existing colorized incoming diff and ask whether the private source should replace them. The default remains cancel; non-interactive replacement still requires `--discard-local`.
- Replace the raw transport `Original failure` stack dump with concise colored synchronization errors after lock cleanup, while preserving nonzero exit status and `last-transport-error.nuon`.
- Route push/pull phase progress, provider workspace-backup notices, and Nushell runtime status lines through colored terminal output while continuing to respect `NO_COLOR`.
- Keep manual pull terminal ownership direct through the transport path so conflict confirmation remains a real TTY interaction.

## 0.17.0

- Add Nushell-native Tab completion for `dotvault`, `dotbackend`, and `dotcloud` subcommands, plus local-only target/value completion for registered vault entries, snapshots, backups, setup runs, release modes, project kinds, and plan directions. Completion performs no network or mutation work.
- Prevent manual `dotpull`/`dotrpull` from silently rolling back live configuration changed after the last successful local sync baseline. Pull now shows the incoming managed-file diff and stops before changing live configuration or the private workspace unless `--discard-local` is supplied explicitly.
- Recheck the live fingerprint immediately before apply so edits made while a pull is being prepared also stop the operation.
- Add a shared terminal presentation module with consistent colored `info`, `ok`, `warn`, `error`, and diff output while respecting `NO_COLOR`. Apply it to pull/push status, preflight diffs, protected conflicts, `dotstatus`, and `dotdiff`.
- Keep `--force` separate from local-authority selection: force does not imply permission to discard newer local edits.
- Keep rclone-only local baselines isolated under the existing provider-state scope, so explicit rclone pulls do not advance or contaminate the normal provider `sync-state.nuon`.

## 0.16.3

- Let interactive setup reconcile a changed directory-provider baseline by reviewing differences and choosing local or private managed configuration, with cancellation as the default.
- Preserve the reviewed private payload in a verified recovery copy before setup mutations, independently of optional rotating snapshots, alongside the existing local configuration backup.
- Recheck the approved source revision, leave baseline acknowledgement until successful setup, and start a fresh transaction when a resumed run needs a new direction.
- Keep background/revision-store conflict guards and protected Git/SSH review. Reject captured reconciliation prompts.
- Add isolated reconciliation regressions to the verification suite and cover real terminal selection, invalid input, cancellation, and Ctrl+C separately from production configuration apply.

## 0.16.2

- Fix Nushell 0.114+ setup interruption parsing and remove the remaining deprecated case conversion from the active update path. Retain the version-selected legacy adapter and warning-test fixture.
- Fix nullable variable annotations, mutable catch captures, pipeline conditions, and reserved helper names exposed by Nushell 0.115.1.
- Keep captured chezmoi diffs non-interactive with the built-in diff and no pager; run merge editors directly on the terminal.
- Keep interactive setup attached to the native terminal; inspect captured setup leaves for interactive input in the regression guard.
- Make Windows policy tests traverse literal paths, preserve child arguments in launcher help handling, and move the POSIX compiler fixture into its own shell file.
- Apply private Windows owner/DACL changes through .NET without Security-module autoload or unnecessary SACL privileges, including repeated backups.
- Align structural checks with shared provider ownership and align the Cloud-wins package version with the release.

Validation: Windows with Nushell 0.115.1; all active-source parser checks and real setup menu/cancellation checks passed. Rust's 35 tests passed sequentially. A parallel rerun intermittently hit Windows Access Denied during file replacement; its cause is not resolved by this patch. Native Linux/macOS, a separate Nu 0.114 interpreter, and age encryption round trips were not exercised.

## 0.16.1

- Restored direct TTY ownership for `setup-main.nu`: `setup.nu` now transfers control with `exec` instead of wrapping the interactive orchestrator in the captured subprocess pipeline; prerequisite bootstraps also receive the terminal directly so their re-entry cannot hide prompts.
- Kept stdout/stderr capture only for non-interactive leaf commands, preventing hidden `input` prompts while preserving detailed subprocess diagnostics.
- Made every production `input` site print its choices/default explicitly before reading from stdin.
- Added setup progress messages before operation-lock and provider fingerprint work so startup no longer appears idle before the first setup section.
- Classified Ctrl+C / `nu::shell::io::interrupted` as a user interruption, persist run status as `interrupted`, keep it resumable, and exit with code 130 instead of wrapping it as a generic setup failure.
- Added regression policy coverage for the interactive TTY boundary and explicit-prompt rule.

## 0.16.0

- Added `dotrpush` and `dotrpull` for an isolated rclone-only revision transport. The commands use a separate provider baseline, leave the normal provider configuration/source untouched, and can persist a reviewed dedicated remote with `--save-remote`.

- Added a maintainer-oriented code architecture and maintenance map covering entry/bootstrap, setup stages, command routing, subprocess diagnostics, synchronization/providers, recovery, Cloud-wins, validation, state layout, and change-by-purpose ownership.
- Extended wiki regression coverage so the code-architecture page is required and every shared module must remain represented in the architecture map.
- Added structured diagnostic health probes for doctor, audit, preflight, verification, and release gating; working-tree verification can report manifest drift without weakening strict release verification.
- Completed the production subprocess cleanup for non-interactive/captured commands so child exit codes and diagnostics are preserved consistently across update, scheduler, migration, state-capture, platform, and command-wrapper paths.
- Kept only two explicit subprocess boundaries: the real-TTY managed editor invocation and the self-contained seed-Nushell runtime gate; both are documented and guarded by regression policy.
- Hardened Rust/VS Code/tool state capture so command failures cannot silently become empty desired state, and added a production subprocess policy gate to the verification suite.
- Added a shared subprocess contract that preserves launch state, exit code, stdout, stderr, and diagnostics; sensitive commands can redact diagnostics, while long-running setup stages can stream output live and still retain a result record.
- Converted installer health checks to validate real executable behavior after installation instead of treating PATH visibility or package-manager success as proof of a working tool.
- Added explicit required/optional setup stage policy. Optional feature failures are recorded as warnings and do not abort core setup; required failures retain the underlying diagnostic and provide a resumable checkpoint.
- Resume now retries warning/interrupted stages, skips successful checkpoints by default, and re-runs explicitly health-sensitive stages such as rclone and auto-sync checks.
- Persist final run diagnostics and optional warning checkpoints in run history, and preserve primary setup errors together with any lock-cleanup failures.
- Routed setup child scripts, project validation, and protected chezmoi operations through the shared subprocess diagnostics instead of replacing their root cause with generic wrapper errors.

## 0.15.0

- Hardened Starship setup on Windows, Linux, and macOS. A PATH-visible executable is no longer accepted until both `starship --version` and `starship init nu` succeed.
- Added candidate discovery for PATH, Cargo, user-local, WinGet, and Scoop locations so a stale PATH entry cannot hide a healthy installation.
- Capture and print the actual `starship init nu` exit code and stderr instead of replacing the root cause with a generic setup error.
- Preserve the existing Nushell Starship autoload until a complete new init script has been generated successfully.
- Treat Starship as optional consistently: a broken prompt integration warns and setup continues instead of aborting the entire machine setup.
- On Windows, an unhealthy WinGet installation is offered an upgrade attempt before falling back to Cargo.

## 0.14.2

- Restored normal `nu setup.nu` behavior: startup blocks only on files required to execute safely, then continues to the existing configuration review/diff flow.
- Release-manifest drift is advisory in `--diagnose` and strict only in `--check`/the verification suite.
- Replaced the ambiguous diagnostic `read_only` field with `diagnostic_only` and `setup_blocked`; diagnostics no longer imply a synchronization policy.
- Removed the obsolete `install.sh`. Linux/macOS systems without Nushell use `bash bootstrap.sh`.
- Regenerated the release manifest so removed files cannot cause a false `MISSING_OR_NONREGULAR` startup failure.

## 0.14.1

- Restored `nu setup.nu` as the canonical Windows/Linux/macOS setup entry point.
- Added automatic prerequisite routing from `setup.nu` when Nu, Git, or chezmoi is not ready.
- Kept `install.sh` only as a fallback for machines without Nushell.
- Reused a compatible existing Nushell on Windows instead of rebuilding it unnecessarily.
- Converted maintained Markdown documentation to English and consolidated long-lived guidance into the wiki.
- Removed version-specific audit, migration, and testing documents from the release.

## [0.14.0] - 2026-09-18

- Promoted Linux to a first-class quick-start target with `sh install.sh`, automatic workstation/server profile selection (WSL defaults to server), and script-relative entrypoint routing.
- Added apt/dnf/pacman/zypper/apk support alignment, root-aware privilege handling, Debian `fdfind`/`batcat` shims, and a machine-local PATH bridge for `~/.local/bin`, Cargo and Juliaup.
- Added pinned official Nushell release binaries as the fast POSIX bootstrap path with SHA-256 verification; Cargo compilation remains the fallback.
- Made Linux auto-sync tolerant of WSL/containers without a working `systemctl --user`; manual `dotsync` remains available and `dotdoctor` reports scheduler state.
- Changed Linux Starship bootstrap to prefer the user-local official installer before Cargo compilation.
- Added offline POSIX one-command quick-start, official-release selector, and Cargo-selector tests; integrated documentation coverage into verification.
- Added a Wiki under `docs/wiki/` covering installation, feature roles, architecture, profiles, all exported commands, synchronization, Cloud-wins, recovery, troubleshooting and internal components.
- Private schema remains 5; no automatic destructive migration is introduced.

## 0.13.3

- Diagnose missing/mixed release files before setup; provide a flat-root ZIP and
  standalone cwd/project-root/runtime diagnostics without network/config writes.
- Preserve existing `dotpreflight --diff`; new diagnostics live separately.
- Use the current Nu executable for child invocations; align native seed minimum
  at 0.106.1 and keep compatible read-only work available without registry access.
- Repair active cloud-wins command-refresh recovery snapshots across checkout moves;
  preserve backups and refuse unrelated machine-context edits.
- Read compatible 0.13.2 format-2 recovery journals after upgrades; require fresh
  current-version plans for new applies.
- Reject empty-directory namespace collisions; harden file observation, bounded
  JSON reading, target-storage preflight and copied build-input verification.
- Validate run IDs, write checkpoints atomically, retain primary errors on cleanup.
- Stop synchronization after failed capture; propagate incomplete environment capture/restore.
- Add per-stage verification reports, explicit incomplete/blocked states, optional
  seed matrix tests, four Nu regression suites and ten Rust regression cases.
- Actual authoring checks: POSIX bootstrap mocks, shell syntax, native lock cases,
  static/reference checks and archive/patch audits. Nu/Rust/Windows/macOS/live Proton
  runtime execution was unavailable in that build environment. Schema remains 5.

## 0.13.2

- Integrate optional `dotcloud` into the uploaded 0.13.1 project; keep private schema 5 and existing directory/local/rclone paths.
- Add Rust cloudwins format-2 plan/apply/verify/ready/status/rollback with separate local state, whole-inventory SHA-256 checks, explicit plan/run confirmations, non-deleting overlay, verified staging/backups and write-ahead recovery.
- Read-only previews do not create the target or overwrite payloads; plans and operation leases may write local control metadata. Cloud mirror stability is not proof of server freshness.
- Add preview-first configure/activate/deactivate, saved machine policy, interruption-safe fail-closed activation, push/backend/setup blockers, disabled auto worker and configured/explicit prune rejection. Normal dotpull requires an approved local workspace and retains existing protected-file/backup checks.
- Build the optional helper in source-hash keyed local cache, retaining a first-build Cargo.lock and binary receipt. No generated/pinned release Cargo.lock or compiled binary is included.
- Add 26 authored Rust tests, isolated Nu control/engine regressions and explicit verify-0.13.2.nu; retain old release gates and add required cloud engine tests. Release version bumps also update the Rust package version.
- Preserve offline local recovery through the existing validated runtime cache; no cloud-source reads are required by the rollback engine.
- Add root-level usage/migration/testing notes, retaining the no docs/ or .github/ repository policy.
- Verification disclosure: POSIX mocked bootstrap tests and static/artifact checks only in the authoring environment. Rust compile/tests, Nu parser/runtime and native Windows/macOS/Proton integration were not executed here.



## [0.13.1] - 2026-09-17

- Fixed `nu-runtime.nu` assigning a record into a variable inferred as `nothing` by declaring the selector as `any`.
- Fixed the OneDrive policy helper argument path so immutable arguments are captured safely by `do { ... } | complete`.
- Administrator-required OneDrive policy exit code 11 remains a warning and no longer aborts normal setup.
- Protected-file conflicts during private-authoritative setup now show the actual diff and ask whether to keep the local file, overwrite it from the private source, or cancel.
- Local protected-file choices are backed up before apply and restored afterward, including when `chezmoi apply` fails.
- Fixed the same mutable-capture pattern in the edit-managed regression test.

## [0.13.0] - 2026-09-17

- Replaced official-release binary downloads with Cargo builds of the newest stable, non-yanked `nu` found in the official crates.io sparse index. Build an exact version with `--locked --bin nu --registry crates-io`; never silently select an older MSRV-compatible crate.
- Use isolated Cargo installation roots under `CARGO_HOME/initial-setup/nu`, verify version/startup and Cargo tracking, and reuse checksum-checked receipts. Preserve running executables, older builds and old 0.12 downloaded caches. Shared Cargo build cache replaces redundant project update locks.
- Prepare stable Rust through Rustup for new builds without changing an existing default/project override; system Rust must meet the selected MSRV. Build prerequisites remain explicit. Cargo/network/verification failures stop sync.
- Native Windows/POSIX bootstrap can compile the first Nu without an existing Nu parser. Removed Nu binary extractors and WinGet/Homebrew/extra-repository Nu installation paths. Preview does not install dependencies or runtimes.
- Added `dotnuupdate --shell`; session reuse is Cargo-specific and limited to child operations. Idle scheduler cycles do not query/build; actual push/pull checks the registry. No always-running updater is added.
- Fixed the self-updater's 0.12-only manifest and patch-number comparison. New code compares complete stable versions; first migration from an old 0.12 updater must use a full ZIP/patch. Existing setup run-version checks and schema 5 remain.
- Nushell uses the Cargo freshness policy, while toolchain lock-current preserves only the parser minimum for Nu. Rust/Julia version locking stays independent.
- Replaced binary-asset tests with registry-selection, exact Cargo argv, cache integrity, failed-build preservation and launcher regression fixtures. Native POSIX preparation tests (10 mock-tool scenarios) ran successfully; full Nu/Cargo and Windows/macOS integration was not executed because those runtimes/network were unavailable in the authoring environment.
- README/ROADMAP remain concise and English. No docs/, .github/, secret migration, forced push or baseline acknowledgement added.

## [0.12.32] - 2026-09-17

- Fixed the text-case adapter's parse-time selector: replaced regex matching with membership in a literal list of all pre-0.114 minor versions (0 through 113). No numeric conversion or runtime command is used in the selector.
- Extended the real-module constant/import regression to every pre-0.114 minor and boundary/prerelease/future-version inputs. Added an optional `syntax-self-test.nu --case-only` path for local, offline diagnostics.
- Latest-stable runtime preparation, checksum checks, sync/vault/lock behavior and optional startup validation are unchanged. No docs/ or .github/ added.
- Authoring checks: literal-table coverage, source diff and release artifacts verified. Actual Nushell/Windows execution was not run: no Nu executable was available and the official binary download could not be obtained.

## [0.12.31] - 2026-09-17

- Fixed the runtime bootstrap comparator using an unparenthesized negative return value that Nushell parsed as an unknown `-1` flag. It now returns `(-1)`.
- Added focused integer/order regression cases for older, equal and newer major/minor/patch versions, and a parser-acceptance fixture for the negative return expression.
- No change to update selection, checksum verification, sync safety checks or normal-startup validation policy. No docs/ or .github/ directory added.
- Authoring verification: targeted source scan and artifact checks only. Nushell regressions were not run (runtime unavailable; GitHub DNS resolution failed).

## [0.12.30] - 2026-09-17

- Setup and explicit push/pull now check the latest official stable Nushell release before loading business modules or acquiring operation locks. Nested scripts reuse the selected executable and child PATH.
- Install older runtimes side by side in user-local storage from official GitHub release assets; require their SHA-256 digest, exact executable version and isolated execution check. Do not overwrite a running or package-managed nu binary.
- Added runtime-only update/check commands and a guarded compatibility launcher. Network, metadata, checksum or install failure stops synchronization; no silent outdated-runtime fallback.
- Idle automatic-sync cycles use a compatible current/cached runtime, while actual push/pull still checks latest stable. No per-minute release polling when nothing needs syncing.
- Correctly select the legacy case adapter for every 0.x minor below 114, including 0.108. No non-const numeric conversion is used.
- Bootstrap uses an existing Nu only as a seed, prepares/rechecks the selected runtime and preserves argument forwarding. Ancient seeds require native bootstrap/PATH repair before using the Nu launcher.
- Added offline release-selection/launcher regressions and POSIX/Windows single-binary extractors. Explicit validation/release gates remain; normal setup does not scan the whole repository.
- Authoring verification: POSIX extractor behavior, shell syntax, static contracts and patch/artifact checks were run. Nushell and Windows PowerShell integration tests were not run because these executables could not be obtained in the authoring environment.

## [0.12.29] - 2026-09-17

- Vault initialization and restore no longer load sync-provider configuration; capture/migration retain their existing revision and locking guards.
- Added `dotvault init --check` for read-only local path and age/age-keygen prerequisite checks. No package is installed automatically.
- Vault failures print the original rendered diagnostic and the initialization stage, release both held locks, and exit nonzero without another misleading footer error.
- Decode public-key/path command output strictly as UTF-8; optional rclone-path discovery failure no longer invalidates a usable identity.
- Protect a staged policy before committing it, reuse an existing identity on retry, and never overwrite an existing vault policy.
- Added isolated vault-init regressions to the explicit sandbox workflow. Runtime tests were authored but could not be run in the authoring environment (Nushell unavailable).

## [0.12.28] - 2026-09-17

- Separate managed editor commands from synchronization: local editing is the default, with explicit --push and --path options.
- Delegate editor behavior to edit-managed.nu, check source-path exit/empty output, avoid implicit pull, and reject template capture that re-add cannot perform.
- Add a local-only refresh-commands.nu tool with backups, command-module checksum verification, tools_root update and lock cleanup. Restart the shell after refreshing.
- Show both baseline/current tree hashes and independent export-audit blockers in backend status; matching revisions alone never imply export readiness.
- Normalize sync errors to known text fields, preserve the real cause when auxiliary logging fails, and recognize failure envelopes in tables.
- Use the current Nushell executable on the direct push/transport entry paths.
- Add isolated local-editor/refresh regressions; retain the optional normal-setup validation policy.
- Keep README/ROADMAP concise and English; no docs directory or .github directory is added.
- Verification limit: this patch was statically reviewed and packaged, but its Nushell/Windows/chezmoi integration tests were not executed in the authoring environment.

## [0.12.27] - 2026-09-17

- Stabilized directory-provider concurrency checks by requiring consecutive identical cloud-mirror snapshots before comparing against the saved baseline.
- dotbackend status and push now use the same stable provider-head logic; real mismatches report baseline/current revisions and the data root.
- Removed the docs/ directory and generated test-report files; README, ROADMAP, and CHANGELOG remain the maintained documentation.






## [0.12.26] - 2026-09-17

- Fixed `dotnu`, `dotenv`, `dotnvim`, `dotwezterm`, and `dotstarship` editing the private chezmoi source before synchronization.
- Managed editor commands now edit the live/local target first; `dotpush` verifies the provider baseline before `chezmoi re-add` captures the local change.
- This prevents a user's own edit from being misclassified as a concurrent private-source change.
- Simplified `sync-transport.nu` failure reporting so the original synchronization error is printed immediately and is no longer re-rendered through a typed message conversion.
- If synchronization fails after editing, the local edit is preserved.

## [0.12.25] - 2026-09-17

- Rewrote README as a concise quick-start and daily-use guide.
- Moved detailed version history to CHANGELOG only.
- Added ROADMAP.md with the staged rclone-provider migration plan and 1.0 stability criteria.
- No runtime behavior or schema changes.

## [0.12.24] - 2026-09-17

- Removed the redundant machine-local provider lock for the `directory` backend.
- Same-machine serialization now relies only on the existing global `operation.lock`.
- Cross-machine directory-provider conflicts continue to use revision/tree fingerprint checks.
- Obsolete `provider-*.lock` files from v0.12.21-v0.12.23 are ignored and reported diagnostically; they are not probed or deleted automatically.
- True shared-filesystem/NAS (`local`) providers still retain their shared cooperative lock.

## [0.12.23] - 2026-09-17

- Removed setup-side error-object-to-string conversion from stage and final failure handling.
- Original caught errors are printed immediately; setup then returns only a fixed short failure message.
- Lock-cleanup failures are printed separately and no longer participate in message aggregation or type conversion.
- This change is intentionally limited to `setup.nu`; sync/provider behavior is unchanged.

## [0.12.22] - 2026-09-17

- Removed setup error-message aggregation through `str join`; the original operation failure is now rethrown directly.
- Cleanup failures are printed as secondary warnings when another setup error already exists.
- This prevents the teardown/error-reporting path from masking the real failure with a type mismatch.





## [0.12.21] - 2026-09-17

- Removed the cloud-synchronized write lock from the `directory` backend.
- Directory/cloud-mirror providers now use a machine-local provider lock under `~/.config/dotfiles/locks/`.
- Cross-machine protection for directory providers remains optimistic: saved revision/tree fingerprints are checked before writes.
- Existing `.initial-setup-write.lock` entries in cloud folders are treated as legacy diagnostics only; they are never probed or deleted automatically.
- True `local` shared-filesystem/NAS providers keep the cooperative lock in the shared filesystem.
- Updated `dotbackend status`, `lock-status.nu`, security tests, and documentation for the new lock model.

## [0.12.20] - 2026-09-17

- Fixed setup failure propagation that assumed every captured value was an error record with `.msg`.
- Added explicit failure envelopes and normalized error rendering so normal pipeline output cannot be mistaken for an operation failure.
- Applied the same guarded-failure pattern to synchronization, rollback, vault, resolver, and safe-upgrade paths.
- Removed repository-wide syntax/project validation from normal `nu setup.nu` and bootstrap startup.
- Added opt-in `nu setup.nu --validate`, `bootstrap.sh --validate`, and `bootstrap.ps1 -Validate`.
- Full syntax/project validation remains available through `dotvalidate`, `dottest --sandbox`, and the release gate.

## [0.12.19] - 2026-09-17

- Fixed Windows lock and secret-ACL helpers being blocked by restrictive PowerShell execution policy.
- Project-owned `.ps1` helpers now use `-ExecutionPolicy Bypass` only for the spawned PowerShell process; no CurrentUser or LocalMachine policy is modified.
- Added validation preventing new project-owned `-File` PowerShell calls from omitting the process-scoped override.
- Existing lock ownership, collision detection, token verification, and protected-file behavior are unchanged.

## [0.12.18] - 2026-09-17

### Fixed
- Normalize human-readable subprocess diagnostic streams before string operations.
  `complete` may produce binary stderr, so `default ""` was not a text conversion.
  Fix the secondary `str trim` failure in `lock-result-message`.
- Add a dependency-free `process-output.nu` helper: text/null, UTF-8, UTF-8 BOM,
  UTF-16 BOM, an explicit legacy encoding hint, and a marked ASCII-preserving
  fallback. Do not guess a Windows code page or dump raw binary tokens.
- Use the same helper in the failure messages for toolchains, rclone, conflicts,
  auto-sync, validation, updater logs and diagnostic assertions in tests. Leave
  configuration, crypto payloads, fingerprint and other machine-data parsing alone.
- Write Windows lock-helper-owned stderr as UTF-8 through its process-local
  `Console.Error` writer. Do not change the shared console code page or policy.
- Keep the helper's exit code, collision marker check and token redaction. No
  lock is deleted, stolen, retried or treated as successful by this change.

### Tests and limits
- Add literal byte fixtures and an optional raw child-process stderr test; wire
  both into the existing sandbox gate. Runtime Nu/PowerShell tests are authored,
  not executed in the release container. See docs/TEST-REPORT-0.12.18.md.
- Keep schema 5 and the removal of `.github`.

## [0.12.17] - 2026-09-17

### Fixed
- Rewrite the two lock-result messages as lists joined with an empty separator.
  Remove six physical lines beginning with `+` that passed syntax validation
  but violated the existing repository formatting guard.
- Keep the formatting rule active. Its diagnostics now include a 1-based
  physical line number and explicitly identify a repository-format failure.
- Preserve message text, token redaction, lock lifecycle and schema 5.

### Regression checks
- Extend the existing lock test with message-separator, empty-stderr and
  source-format regressions. These Nu tests were authored, not executed here.
- Execute a repository-wide equivalent of all ten operator-leading line guards
  and static comparisons of old/new message fragments. Verify patch and release
  inventories. See the release-specific test report for execution boundaries.

## [0.12.16] - 2026-09-17

### Fixed
- Stop mapping every nonzero lock-helper exit to "Operation is locked". Preserve
  the helper diagnostic and distinguish existing-file collisions, I/O/policy
  failures, missing executables, and post-create token verification failures.
- Windows: report CreateNew file-exists HRESULTs separately from access, path,
  write and flush errors. Keep execution policy unchanged and redact tokens.
- POSIX: use a tested helper with exclusive creation, a retained descriptor,
  explicit Bash/Dash open-failure handling, and distinct collision/I/O exits.
- Preserve the raw-token lock format, lease checks and owner-only release. Never
  automatically remove an old, empty, or apparently stale lock.

### Diagnostics and testing
- Add read-only `scripts/lock-status.nu` with optional, isolated `--probe` of
  create/verify/release in the lock directory. No live lock is deleted.
- Add `scripts/lock-test.nu` and connect it to the existing sandbox self-test.
- Actual Linux helper tests: 20 passed, including 32 competing processes with
  one winner, permissions under an unprivileged UID, and Bash/Dash behavior.
- Nushell and PowerShell were not available here. No actual Nu parser, new Nu
  tests, or Windows integration pass is claimed. See the versioned test report.

## [0.12.15] - 2026-09-17

### Fixed
- Remove `into int` from the case adapter's parse-time selector. Use primitive
  string/list/boolean operations over the documented supported legacy window;
  retain parse-time imports and native Unicode case conversion.
- Accept Nu 0.114.x in the modern side of `check-compatibility.nu`; previously
  the matrix demanded 0.115+ even though the case command boundary is 0.114.

### Validation
- Audit all 100 Nu sources and 147 production constant declarations. No further
  conversion call in a constant initializer was found by lexical inspection.
- Add 15 synthetic-version const/import fixtures using the actual source,
  deliberately invalid inactive adapters, plus an actual-version import smoke
  check using the current interpreter and native adapters.
- Add a negative non-const command fixture and verify error report continuation.
- These Nushell tests were authored, NOT executed in the container. The complete
  evidence/limitations are in `docs/TEST-REPORT-0.12.15.md`.
- Keep schema 5, existing installer/sync/security policies and .github removal.

## [0.12.14] - 2026-09-17

### Fixed
- Rename the private plan helper `run` to `run-plan-script` and update all eight
  calls; never shadow Nushell's parser keyword. Plan children use the current
  executable and no user config.
- Replace nine shared/test case-conversion calls with a parse-time selected
  adapter. Nu >=0.114 uses lowercase/uppercase; older supported Nu uses the
  legacy names without loading them on new Nu. Preserve native Unicode behavior
  and the 0.109.1 minimum rather than simply reversing the previous rename.
- Retain stderr warnings from successful syntax/startup checks instead of
  silently reporting only `[ok]`.

### Validation
- Add explicit inactive-adapter reporting and JSON format 3 fields; no inactive
  file is marked as tested. Add optional `--deny-warnings`.
- Add keyword definition/alias/export, warning capture, case dispatch, Unicode,
  empty-string and safe-helper-name regression cases.
- Add `check-compatibility.nu` for an explicit installed old/new interpreter
  matrix. No binary downloads, package manager changes or live cloud operations.
- Preserve schema 5, .github removal, and existing configuration/sync policies.
- Actual Nushell execution was not available in the authoring container. Static
  and packaging evidence, plus unexecuted-test boundaries, are documented in
  `docs/TEST-REPORT-0.12.14.md`.

## [0.12.13] - 2026-09-17

### Fixed
- Parenthesize both toolchain comparison values passed to `return`; prevent
  `Extra positional argument` during parsing, including through module imports.
- Replace seven 0.114.0-only case-conversion command references with the names
  available on the documented Nushell 0.109.1 baseline. Newer Nu can warn about
  deprecation without rejecting the source.
- Stop rejecting those baseline-compatible names in the structural validator.
- Scope the fingerprint ordering contract to the target inspection operations;
  an earlier home-path helper must not cause a false ordering failure.
- Treat checkout paths literally when collecting validation sources/templates,
  rather than interpolating directory names into a glob pattern.

### Validation
- Add a standalone per-file parser worker accepting target paths as argv values;
  keep `nu-check --debug` and module parsing enabled.
- Collect startup/import diagnostics even after target parser failure. JSON
  report format 2 retains existing result fields and adds per-stage diagnostics.
- Add standalone temporary-fixture tests for valid/invalid returns, failed imports,
  continued scanning, report generation and bracketed/quoted/Unicode paths.
- Add real toolchain comparison fixtures and case-conversion regression checks.
- Preserve schema 5, the rclone dependency installer, secrets/sync policy and
  `.github` removal. No real Nushell or platform integration execution was possible
  in the authoring container; see `docs/TEST-REPORT-0.12.13.md`.


## [0.12.12] - 2026-09-17

### Added
- Ensure rclone is present and `rclone version` succeeds during setup, independent
  of optional CLI/config-capture features; recheck the dependency on resume.
- Add `scripts/install-rclone.nu` with read-only `--check` and `--dry-run` modes.
- Use existing WinGet, Homebrew, apt-get, dnf, pacman, zypper or apk; use sudo only
  for non-root Linux installs. Refresh the apt index before first installation.
- Preserve a working binary/version, fail on a broken one, and fail closed on
  ambiguous WinGet registration or a nonzero installer exit. No download-script,
  package-manager installation, cloud login, mount driver, or upgrade fallback.
- Refresh process PATH after install (including the setup parent), preserving its
  existing precedence; consider Windows registered PATH and WinGet links.
- Keep rclone in package manifests/planner even when optional CLI tools are off;
  explicit plan application also ensures the dependency after consent/preflight.
- Add mocked offline installer regressions to the local sandbox/release gate.

### Compatibility and validation
- Preserve schema 5, existing configuration/secret/sync policies, and `.github` removal.
- Tests in the authoring container are static/Bash/patch/hash only. Nushell,
  PowerShell and real package-manager installation tests were not runnable here.
  See `docs/TEST-REPORT-0.12.12.md` for the exact validation boundary.

## [0.12.11] - 2026-09-16

### Fixed
- Freeze the final setup policy before both apply-stage closures, avoiding Nushell mutable captures.
- Move mutable lock/recovery-handle inspection outside `catch` in setup, sync transport, conflict resolution, snapshot rollback, vault and safe upgrade.
- Attempt local and shared lock releases independently; preserve the original operation error.
- Preserve Rust/Julia version punctuation, prereleases, dated nightly channels and Julia's default marker; handle empty/malformed tool output.
- Propagate Rust/Julia install/default command failures rather than treating the stage as successful.
- Generate unique, high-resolution local backup names and validate all backup payload paths/presence before changing live files.
- Do not roll back an already committed secret merely because recovery-directory deletion failed.
- Isolate Windows AppData and cache directories in self-tests and candidate-validation HOME environments.

### Validation
- Add standalone `scripts/validate-syntax.nu`: isolated per-file parser/startup checks, aggregate diagnostics and optional JSON report.
- Run aggregate checks at the beginning of the project validator and before bootstraps launch setup.
- Add `scripts/regression-test.nu` for capture, version parsing, failure-path lock cleanup and backup regressions; integrate it with sandbox/release tests.
- Keep schema 5 and existing configuration policies; do not restore `.github`.
- Authoring-container validation remains static/Bash/patch/hash only; Nushell and platform integration tests were not executable here.


## [0.12.10] - 2026-09-16

This package bundles the planned 0.12.7–0.12.10 development work; separate
intermediate release artifacts were not produced.

- 0.12.7 scope: add native age secret capture/restore with machine-local allowlists,
  local identities, owner-restricted paths, and explicit verified legacy rclone migration.
- 0.12.8 scope: add directory/local/rclone providers and immutable revision stores,
  staged download, manifest validation, and rclone download-based upload verification.
- 0.12.9 scope: add provider baselines before re-add/capture, HEAD pre/post checks,
  shared local operation locks, planner revision checks, and explicit reconciliation.
- 0.12.10 scope: add manifest/commit-pinned staged self-update, test-before-promotion,
  retained previous tools, and edit-preserving fallback/manual rollback.
- Preserve default directory operation, schema 5, existing profiles/toolchain locks,
  protected targets, planner, and .github removal. Encrypted features stay opt-in.
- Refuse plaintext rclone publication; old cloud versions and backups are not erased.
- Stop silently ignoring automatic push rejection and external rollback failures.
- Guard selected merges; remove the old blanket force-apply after merge-all.
- Keep unpublished explicit-provider workspace edits dirty after setup/merge.
- Harmonize sandbox HOME guards across standalone helpers, fix example NUON loading,
  and use text-safe version loading instead of decoding an already-decoded string.
- Add isolated security regression tests, release inventory generation, a local
  dependency-required release gate, and a migration/limitations guide.
- Validation limitation: Nushell/age/rclone/PowerShell runtime tests were not executed
  in this build environment. See TEST-REPORT.md; static checks are not parser tests.




## [0.12.6] - 2026-09-16

- Automatically configures Neovim diff mode as chezmoi's three-way merge tool when no custom merge section exists.
- Adds `dotmergecfg` for merge-tool inspection/application while preserving custom configuration.

## [0.12.5] - 2026-09-16

- Adds `toolchains/lock.nuon`, `dottoolchain`, exact lock capture, active Rust/Julia channel drift reporting, and Rust/Julia lock application.
- Planner and verification include toolchain drift.

## [0.12.4] - 2026-09-16

- Adds layered profiles: common -> OS -> role -> repository machine -> machine-local overlay.
- Bumps machine config schema to 5 and adds the 4 -> 5 migration.

## [0.12.3] - 2026-09-16

- Adds `dotplan`, `dotapply`, and `dotverify` desired-state workflow.
- Saved plans combine package state, chezmoi status, protected-file conflicts, and toolchain drift.

## [0.12.2] - 2026-09-16

- Transaction rollback now restores local state and the private-source snapshot independently, including shared sync metadata.
- Failed rollback attempts are recorded as `rollback-failed` instead of silently retaining the previous run status.
- Sandbox tests now verify manifest-v2 local backup/restore behavior, including removal of files that were absent before a transaction.

### Three-way conflict resolution and protected files
- Expanded `dotresolve` with per-file `chezmoi merge`, `merge-all`, local -> private publishing, guarded private -> local pulls, and explicit per-file protected overrides.
- Added `defaults/conflict-policy.nuon` with `.ssh/config`, `.gitconfig`, and `.config/git/config` protected by default.
- Added machine-local conflict-policy override support at `~/.config/dotfiles/conflict-policy.nuon`.
- `sync-down.nu` and setup private-authoritative applies now stop before overwriting protected files that differ from the private source.
- Protected policy entries that are not managed by the active chezmoi source are ignored instead of causing false conflicts.

## [0.12.1] - 2026-09-16

### Run history and recoverable configuration transactions
- Added `dotrun --list`, `--status`, `--logs`, `--resume`, and `--rollback`.
- Setup runs now write persistent state and stage events under `~/.config/dotfiles/runs/`.
- Transaction backups include both live local configuration and a private-source snapshot when available.
- Rollback restores the local configuration first, then the matching private snapshot; package-manager changes are intentionally not uninstalled.
- Local backup manifests now record previously-missing targets so rollback can remove files created by a failed transaction.

## [0.12.0] - 2026-09-16

### Checkpoint and resume
- Every setup execution receives a Run ID and checkpoint state.
- Script stages and direct configuration-apply stages record running/success/failure state.
- Added `nu setup.nu --resume [--run-id ID]`; completed stages are skipped and the failed/interrupted stage is retried.
- Resolved profile, data root, synchronization direction, and auto-sync setting are retained in run state so a resume uses the same setup context.
- Setup prints the exact resume command when a checkpointed stage fails.




## [0.11.4] - 2026-09-16

### Fail-fast validation
- `nu setup.nu` now runs the repository validator before any setup mutation.
- Added `dotvalidate` as a first-class command for manual project validation.
- Existing `nu-check` coverage is retained for every Nushell source and module.
- `dotrelease` now requires both project validation and the sandbox smoke test
  before creating a release commit/tag.

### Isolated sandbox smoke testing
- Added `dottest --sandbox` and `scripts/self-test.nu`.
- Sandbox tests use temporary HOME/XDG config/data/state directories plus a fake
  private source, without modifying the user's real machine configuration.
- Smoke tests cover local/private source detection, `push-local` dry-run,
  `pull-private` dry-run, and dry-run side-effect detection.
- `dottest --sandbox --keep` preserves the temporary tree for inspection.
- Added guarded `INITIAL_SETUP_TEST_MODE=1` + `INITIAL_SETUP_HOME_OVERRIDE`
  support to shared setup/core policy helpers strictly for isolated tests.

### Documentation cleanup
- Replaced the obsolete GitHub Actions section after `.github` removal with local
  validation and sandbox-test documentation.

## [0.11.3] - 2026-09-16

- Fixed a Nushell parse error in `scripts/capture-tool-state.nu` where the `lazygit` and `rclone` version checks were accidentally merged into one call.
- Added separate valid `command-version` entries for `lazygit` and `rclone`.
- No configuration-policy behavior changes from v0.11.2.

## [0.11.2] - 2026-09-16

### Bidirectional setup reconciliation
- Added `push-local` and `pull-private` as explicit synchronization policies.
- `nu setup.nu` now offers a first-class "Save local changes to private drive"
  option when local and private configuration coexist.
- Review mode now shows `chezmoi status`/`diff` and then returns to an
  Initial-setup direction menu instead of falling through to chezmoi's raw
  overwrite prompt.
- Existing `keep-local`/`keep-private` policy names remain compatibility aliases.

### Conflict-resolution commands
- Added `dotresolve` for an interactive local-vs-private reconciliation workflow.
- Added `dotpull --force` for explicit private-authoritative pulls.
- Added `dotpull --backup` to create a local configuration backup before an
  explicit private-authoritative pull.
- Added `--force` support to `scripts/sync-down.nu` for guarded internal use.

### Cleanup
- Removed the obsolete `.github/workflows/ci.yml` requirement from the project
  validator after the `.github` directory was removed in v0.11.1.

## [0.11.1] - 2026-09-16

- Removed the `.github` directory and GitHub-specific repository metadata/workflows.
- No runtime behavior changes.

## 0.11.0

### First-run configuration policy
- Replaced the first-run overwrite-centric flow with an explicit six-choice
  source-selection menu: review, keep local, keep private, backup then keep
  private, preview, or cancel.
- Added `--config-policy` for scripted/non-interactive selection.
- `--mode initial` remains supported and maps to the local-authoritative path.
- `--mode existing` uses interactive review on a first run instead of immediately
  forcing a destination overwrite decision.
- Added state-aware recommendations based on whether local/private configuration
  is detected.
- Added private-source validation so destructive private-authoritative policies
  cannot be selected when no private source exists.

### Safer chezmoi reconciliation
- `review` uses chezmoi interactive apply so managed changes can be inspected
  individually.
- `keep-local` explicitly updates existing source entries from the current
  machine instead of falling through to a confusing source overwrite prompt.
- `keep-private` explicitly applies the private source as authoritative.
- `preview` shows the setup plan plus chezmoi status/diff without applying setup
  changes.

### Local recovery and preflight
- Added `backup-local-config.nu` for machine-local live-configuration backups.
- Backups include editor/shell/terminal/Git/SSH-config/VS Code configuration but
  deliberately exclude SSH private keys and secret files.
- Added `dotlocalbackup` and guarded `dotlocalrestore`; restore is preview-only
  unless `--force` is provided.
- Added `dotpreflight` and `dotpreflight --diff` for managed-state inspection.
- `dotdoctor` now reports the count and newest local-configuration backup.
- Local backups follow `maintenance.snapshot_keep` retention.
- Added `backup-private`, which automatically creates a local backup before a
  forced private-source apply.

### Bootstrap and validation
- Added `--config-policy` passthrough to Windows, macOS, and Linux bootstrap
  entry points.
- Extended project validation for the new setup-policy module and recovery
  scripts.

## 0.10.0

### Declarative profiles and modular setup
- Moved workstation, laptop, server, and minimal profile defaults from
  `setup.nu` into composable `profiles/*.nuon` manifests.
- Added reusable `core.nu` and `profiles.nu` modules under `scripts/modules/`.
- Kept existing package manifests and chezmoi private-data architecture intact.

### Folder-specific Git identities
- Added machine-local `~/.config/dotfiles/git-identities.nuon`.
- Added conditional Git identity generation using `includeIf gitdir/i:` rules.
- Each identity can define folder paths, Git name/email, an optional signing key,
  and an optional SSH private-key path.
- Generated identity files live under `~/.config/git/identities/` and are never
  synchronized by Initial-setup.
- Added `dotgitids`, `dotgitids --edit`, and `dotgitids --apply`.
- Added a public example manifest at `templates/git-identities.nuon.example`.
- Added manifest validation for entry types, booleans, duplicate identity names,
  required folder paths, and generated Git-safe values.
- Kept normal identity/doctor checks read-only; the local manifest is created
  only by init/edit/apply flows.

### SSH key recovery and diagnostics
- Added SSH private-key discovery for conventional `id_*` keys and keys
  referenced by folder-specific Git identities.
- Missing `.pub` files are regenerated non-interactively when the private key
  is unencrypted. Encrypted keys are preserved and reported for manual recovery.
- Added `dotsshkeys` and `dotsshkeys --generate`.
- Integrated Git identity and SSH key checks into setup, doctor, repair, and the
  post-setup checklist.

### Validation and documentation
- Extended project validation to cover the new modules, scripts, profile
  manifests, and Git identity template.
- Updated README for the v0.10.0 architecture and commands.

## 0.9.10

### OneDrive upload exclusion policy
- Added Windows OneDrive upload exclusion policy management.
- Uses the official
  `HKLM\SOFTWARE\Policies\Microsoft\OneDrive\EnableODIgnoreListFromGPO`
  string-list policy.
- Manages:
  - `1 = *.log`
  - `2 = *.tmp`
  - `3 = *.cache`
  - `4 = *.bak`
- Preserves additional/unrelated values already present in the policy key.
- Does not force UAC elevation during normal setup.
- If administrator rights are required, setup warns and continues.
- Added `dotonedrive` for status and `dotonedrive --apply` for explicit apply.
- Added `dotdoctor` status/repair integration.

### Configuration schema
- Bumped machine-config schema to 4.
- Added `features.onedrive_ignore_uploads`.
- Defaults to enabled for workstation/laptop and disabled for server/minimal.

### Documentation
- README remains English-only.
- Documented Administrator-rights and OneDrive-restart requirements.

## 0.9.9

### rclone config synchronization
- Added synchronization of the active rclone configuration file only.
- Uses `rclone config file` to resolve the actual platform-specific config
  location instead of hard-coding Windows/macOS/Linux paths.
- Stores the private copy as `rclone/rclone.conf`.
- Initial/push workflows capture the local config.
- Existing/pull workflows restore the private config.
- Identical config files are skipped.
- Added `dotrclone`, `dotrclone --capture`, and `dotrclone --restore`.
- Added rclone config state to synchronization fingerprints, snapshots, and
  rollback.
- Does not install rclone and does not configure or invoke rclone mounts,
  services, drive letters, or VFS mount state.

### Configuration schema
- Bumped machine-config schema to 3.
- Added `features.rclone_config`, defaulting to `true`.

### Documentation
- README remains English-only.
- Added credential/security guidance for synchronized `rclone.conf`.

## 0.9.8

### Repository-wide Nushell syntax normalization
- Removed every physical Nushell source line beginning with `+`.
- Removed the remaining physical arithmetic continuation beginning with `*`.
- Fixed the reported `capture-vscode-extensions.nu` `Command '+' not found`
  failure and the same latent pattern across the rest of the project.
- Added project-wide validation rejecting physical Nushell lines beginning
  with `+`, `*`, or `/`.
- Existing regression checks for leading `and` / `or`, trailing Bash
  continuations, deprecated case-conversion commands, and version-specific
  home fields remain enabled.

### Documentation
- README remains English-only.
- Documented the cross-version Nushell physical-line syntax policy.

## 0.9.7

### Machine-local Nushell setup
- Added `~/.config/dotfiles/local.nu` for computer-specific Nushell setup.
- The file is created only when missing and is never overwritten by
  Initial-setup.
- Canonical Nushell config sources the machine-local file at shell startup.
- Added `dotlocal` for editing the machine-local setup.
- `dotdoctor` reports the file and `dotdoctor --fix` creates it only when
  missing.
- The file is excluded from private-cloud/chezmoi synchronization,
  synchronization fingerprints, snapshots, rollback, and public Git state.

### Documentation
- README remains English-only.
- Documented the machine-local setup contract and `dotlocal`.

## 0.9.6

### Hidden Windows auto-sync
- Windows `DotfilesAutoSync` no longer launches `nu.exe` directly.
- Added a machine-local `auto-sync-hidden.vbs` launcher under
  `~/.config/dotfiles/scheduler/`.
- Task Scheduler now invokes the launcher through
  `wscript.exe //B //Nologo`.
- The launcher starts Nushell with hidden window style and waits for each sync
  cycle to finish.
- Re-running setup replaces an older visible `DotfilesAutoSync` task in place.
- `dotdoctor` now reports whether the Windows hidden launcher exists.

### Scheduler safety
- Added project validation that prevents scheduled auto-sync scripts from
  containing Git pull/fetch/push/clone operations.
- Public Initial-setup repository updates remain explicit rather than periodic.

### Documentation
- README remains English-only.
- Documented the Windows hidden/background scheduler architecture.

## 0.9.5

### Missing-path fingerprint fix
- Fixed `sync-fingerprint.nu` passing `nothing` into `path type` when an
  optional managed path did not exist.
- Fingerprint targets now reject null/empty values before filesystem
  inspection.
- `path exists` is checked before `path expand` and `path type`.
- Missing managed files/directories are represented as `MISSING` fingerprint
  entries instead of aborting synchronization baseline generation.
- `target-entries` and `append-target` now accept optional path values safely.
- Added project validation for the path-existence guard ordering.

### Documentation
- README remains English-only.
- Documented missing-path fingerprint behavior.

## 0.9.4

### Synchronization fingerprint fix
- Fixed `sync-fingerprint.nu` string concatenation where a physical line
  beginning with `+` could be interpreted as an external command.
- Rewrote affected fingerprint strings as complete expressions.
- Explicitly converts variable filesystem patterns with `into glob`.
- Applied the same explicit glob conversion to the project validator.
- Added a regression check for physical `+` continuation lines in the
  synchronization fingerprint implementation.

### Documentation
- README remains English-only.
- Added the fingerprint compatibility note.

## 0.9.3

### Merge-first synchronization
- Added machine-config schema 2.
- Added `sync.prune_extras`, defaulting to `false`.
- VS Code extension synchronization installs missing extensions but preserves
  local-only extensions by default.
- Added `dotpull --prune` for explicit one-time strict reconciliation.
- Persistent strict reconciliation is available through
  `sync.prune_extras: true`.
- VS Code snippets merge file-by-file by default instead of deleting the
  destination snippets directory before copy.
- Settings and keybindings continue to overwrite the managed files.

### Incremental Rust restore
- Existing Rust toolchains are skipped instead of being reinstalled.
- Existing components and targets are skipped instead of being re-added.
- The default toolchain is changed only when it differs.
- New toolchains use the minimal profile before captured components are added.
- Extra local Rust toolchains/components/targets are preserved.

### Documentation
- README remains English-only.
- Documented merge-first synchronization and explicit prune behavior.

## 0.9.2

### Idempotent Windows package handling
- Added a WinGet package-state probe that checks installed state without
  invoking an installer.
- Setup skips WinGet installation when the package is already installed even
  if the executable is not visible in the current process PATH.
- `dotupdate` checks for an available newer version before invoking
  `winget upgrade`.
- When the installed version is already current, no installer/upgrader is
  launched.
- If package state cannot be determined reliably, Initial-setup leaves the
  package unchanged instead of forcing a reinstall.
- Applied the guard to common CLI tools, Neovim, VS Code, Starship, WezTerm,
  Rustup, Julia, and Windows bootstrap prerequisites.
- Existing package-manager behavior on macOS/Linux is unchanged.

### Documentation
- README remains English-only.
- Documented the install/update idempotency policy.

## 0.9.1

### Nushell compatibility fixes
- Fixed `enable-nushell-dotfiles.nu` assigning to an immutable `$current`
  binding; `$current` is now declared with `mut`.
- Removed deprecated lowercase-conversion usage from the legacy direnv cleanup
  migration.
- Avoided the newer lowercase replacement because it was introduced after the
  Nushell 0.109.x compatibility baseline.
- Winget direnv-path detection now uses `str contains --ignore-case`.
- Project validation now rejects reintroduction of the deprecated
  case-conversion commands without self-matching its own validation strings.

### Documentation
- README remains English-only.
- Added a Nushell compatibility policy for deprecation handling.

## 0.9.0

### Configuration schema architecture
- Added `SCHEMA_VERSION` as a separate source of truth from `VERSION`.
- Machine config now stores `app_version` and `schema_version`.
- Added `migrate-config.nu` with sequential schema migration support.
- Added automatic legacy schema-0 to schema-1 migration.
- Legacy machine config is backed up before the first schema migration.
- Newer unsupported schemas fail safely instead of being downgraded.
- Added `dotmigrate` and `dotmigrate --check`.

### Environment state and audit
- Added machine-local tool-version snapshots in
  `~/.config/dotfiles/state/tools.nuon`.
- Added `capture-tool-state.nu` and `dotstate`.
- `dotcapture` now refreshes the tool-version snapshot.
- Added read-only `dotaudit` with non-zero exit on critical failures.
- Environment report and doctor now expose schema/tool-state information.
- Fixed an inherited stray closing brace in `doctor.nu`.

### CI and validation
- Added `.github/workflows/ci.yml`.
- CI covers Windows, macOS, and Ubuntu.
- CI validates Nushell 0.109.1 and 0.115.1.
- Added `validate-project.nu` for parser, manifest, version, schema, and
  repository-structure validation.
- Setup dry-run no longer requires chezmoi, allowing safe orchestration checks
  in CI.
- CI validates Bash and PowerShell bootstrap syntax.

### Release workflow
- Release helper now updates the README version heading.
- Release helper validates the project before creating a release commit.
- README remains English-only.

## 0.8.9

### Final direnv removal migration
- Expanded legacy direnv cleanup to canonical and platform-native Nushell
  configuration directories.
- Removes old managed direnv module/autoload files and stale `source` lines
  from both live and private chezmoi configuration.
- On Windows, removes former Initial-setup User-scope direnv/XDG values only
  when they exactly match the defaults created by older releases.
- Preserves custom User-scope environment values.
- Adds a one-time migration marker so future manually installed direnv
  packages are not removed by later setup runs.
- If the remaining external executable is the exact Winget `direnv.direnv`
  package under Winget's managed package path, the one-time migration
  uninstalls that former managed dependency.
- Added `dotcleanup` and `dotcleanup --force` for migration maintenance.

### Documentation
- Rewrote README.md completely in English.
- Removed stale documentation that still listed direnv as a default package.
- Updated the package list, current feature set, release helpers, environment
  reproduction workflow, and direnv migration policy for v0.8.9.

## 0.8.8

### Remove direnv from the default environment
- Removed direnv from package manifests.
- Removed automatic direnv installation, Nushell hook/wrapper integration,
  validation, doctor/report integration, and `dotdirenv`.
- Added `cleanup-direnv.nu` migration logic.
- Removes legacy managed Nushell direnv module/autoload files.
- Removes the old managed `source ~/.config/nushell/modules/direnv.nu` line.
- On Windows, removes old User-scope `DIRENV_CONFIG`, `XDG_CACHE_HOME`, and
  `XDG_DATA_HOME` only when they exactly match Initial-setup defaults.
- Preserves any custom User-scope values.
- Does not uninstall an existing external `direnv.exe`.
- direnv is now optional/manual and outside Initial-setup's managed scope.

## 0.8.7

### direnv command resolution
- Fixed false `External direnv executable was not found in PATH` errors.
- Changed direnv discovery from deduplicated `which direnv` to
  `which --all direnv`.
- The managed wrapper now resolves the external direnv executable path and
  invokes that exact path.
- The PWD hook uses the same external-resolution logic.
- `setup-direnv.nu` also uses `which --all` when checking whether direnv is
  installed.
- `dotdirenv` now prints the resolved external executable path.
- Fixed `print (name + ...)` typo in `validate-direnv.nu`; the correct variable
  reference is `$name`.

## 0.8.6

### direnv Windows redesign
- Stopped using global Windows XDG variables as the primary direnv mechanism.
- Added a Nushell `direnv` wrapper that injects `DIRENV_CONFIG`,
  `XDG_CACHE_HOME`, and `XDG_DATA_HOME` only into the external direnv process.
- Existing process values continue to take precedence.
- `XDG_CONFIG_HOME` remains untouched.
- Added migration cleanup for old User-scope values written by
  Initial-setup v0.8.2-v0.8.5; only exact old managed defaults are removed.
- Moved the managed direnv integration from canonical autoload to
  `~/.config/nushell/modules/direnv.nu`.
- Canonical `config.nu` now explicitly sources the direnv module, avoiding
  Windows native/canonical autoload path mismatches.
- Removed legacy `initial-setup-direnv.nu` autoload files during migration.
- `dotdirenv` now validates the process-local environment model.

## 0.8.5

### direnv environment persistence
- Fixed the remaining Windows direnv configuration-directory failure.
- Changed `ensure-windows-direnv-env` to `def --env` so `$env` mutations
  persist to the calling Nushell environment.
- Changed `direnv-managed-env` to `export def --env` for the same reason.
- Added regression checks for custom commands that assign to `$env` without
  being declared environment-preserving.
- Updated direnv validation guidance for already-running shell processes.
- `XDG_CONFIG_HOME` remains untouched.

## 0.8.4

### Nushell 0.109 compatibility
- Fixed `Capture of mutable variable` parser error in `setup-direnv.nu`.
- The mutable Windows environment record is now frozen into an immutable
  binding before it is captured by `do --env`.
- Improved `validate-direnv.nu` so the `direnv status` exit code is returned
  from inside the temporary environment scope.
- Added `direnv-managed-env` to the managed Nushell direnv module for
  diagnostics.
- Existing Windows persistent values and current-process values remain
  preserved.
- `XDG_CONFIG_HOME` remains untouched.

## 0.8.3

### direnv Windows reliability
- Fixed a case where persistent Windows environment variables existed but the
  current Nushell process had not inherited them.
- Managed Nushell direnv integration now self-heals missing
  `DIRENV_CONFIG`, `XDG_CACHE_HOME`, and `XDG_DATA_HOME`.
- Resolution order is current process -> persistent User/Machine value ->
  Initial-setup default.
- Existing process and persistent values are preserved.
- Required directories are created idempotently in the active Nushell process.
- `XDG_CONFIG_HOME` remains untouched.
- `setup-direnv.nu` now immediately tests `direnv status` with the effective
  Windows values.
- `dotdirenv` now shows process, persistent, and effective values separately.

## 0.8.2

### direnv / Nushell integration
- Added `setup-direnv.nu` as an idempotent direnv setup unit.
- Reuses the existing package-manifest installation path and provides a
  platform-specific installation fallback when direnv is still unavailable.
- Added Windows User-scope direnv environment configuration using a dedicated
  PowerShell helper and .NET environment APIs.
- Configures `DIRENV_CONFIG`, `XDG_CACHE_HOME`, and `XDG_DATA_HOME` only when
  no existing User/Machine persistent value is present.
- Does not modify `XDG_CONFIG_HOME`.
- Creates the required Windows direnv config/cache/data directories.
- Added a managed Nushell autoload hook that appends to existing PWD hooks.
- Added `validate-direnv.nu` and `dotdirenv` self-check command.
- Added direnv setup/validation to normal setup and `dotdoctor --fix`.
- Environment report now includes the direnv version.

## 0.8.1

### Synchronization stability
- Added a machine-local automatic sync lock.
- Split synchronization into `auto-sync.nu` and `auto-sync-worker.nu`.
- Prevents overlapping one-minute scheduler runs.
- Locks older than 10 minutes are treated as stale.
- `dotdoctor` reports the automatic sync lock state.

### Git / version convenience
- Added `dotversion`.
- Added `dotrepo`.
- Added `dotrelease patch|minor|major`.
- Added `dotrelease set <version>`.
- Release helper updates `VERSION`, adds a CHANGELOG entry, commits, and can
  create an annotated Git tag.
- Remote push only occurs with explicit `--push`.
- Added `--no-tag`.

### Convenience
- Added `dotchecklist`.
- Environment report includes Git describe state when available.

## 0.8.0

### Work environment reproduction
- Added Neovim auto-install to the normal setup workflow.
- Added D2 Coding installation for GUI-oriented profiles.
- New default WezTerm configs prefer D2Coding.
- Added Rust toolchain/default/component/target capture and restore.
- Added Julia Project/Manifest environment capture and restore.
- Added `toolchains/` to private cloud state, cloud fingerprints, snapshots,
  and rollback.
- Added `dotcapture` and `dotrestoreenv`.
- Added post-setup checks for credentials, SSH keys, secrets, cloud login,
  fonts, and Julia environment instantiation.
- Added D2Coding/Rust/Julia state to doctor/report output.

### Reliability
- Removed the accidental nested `const TOOLS_ROOT` declaration from
  `build-machine-config`.
- Normalized inherited multiline boolean expressions for Nushell 0.109.
- Version display continues to use the repository `VERSION` file.

## 0.7.3

### Nushell home-directory compatibility
- Added a common `nu-home` compatibility pattern to every Nushell script that
  accesses the user's home directory.
- Supports both Nushell `$nu.home-path` and `$nu.home-dir` environments through
  optional record lookup.
- Removed all direct `$nu.home-path` and `$nu.home-dir` field accesses from the
  executable Nushell code.
- Added release regression checks so direct version-specific home-field access
  cannot be reintroduced accidentally.
- Updated `VERSION` to `0.7.3`.
- Removed stale hard-coded release numbers from bootstrap display strings.

## 0.7.1

### Nushell 0.109 parser compatibility
- Fixed `install-cli-tools.nu` failing with `missing label` at multiline
  `run-program` calls.
- Audited every Nushell file for the same pattern.
- Rewrote positional custom-command calls in Starship, WezTerm, auto-sync,
  package installation, sync fingerprinting, Git/SSH overrides, VS Code
  config capture/apply, and migration scripts.
- Custom commands with required positional arguments no longer put the command
  head on one line and the first argument on the following line.
- Continuation-style calls that began with `custom-command (` were also
  normalized through temporary variables where appropriate.
- Added a release regression scan that discovers custom commands from each
  `.nu` file and fails packaging if a call head is followed by indented
  positional arguments on later physical lines.

## 0.7.0

### Reliability
- Fixed the `setup.nu` multiline custom-command invocation that could fail on
  Nushell 0.109. `save-machine-config` now receives one record in a deliberate
  single-line invocation.
- The main setup orchestrator now keeps positional custom-command calls on one
  line whenever practical.

### Snapshot and rollback
- Added `dotsnapshot`.
- Added `dotrollback` and `dotrollback --list`.
- Automatic local-to-cloud pushes create a pre-push snapshot.
- Snapshots are machine-local and retained according to
  `maintenance.snapshot_keep`.

### Doctor and repair
- Added `dotdoctor`.
- Added `dotdoctor --fix` to repair shims, management modules, local overrides,
  secrets autoload, optional tools, and the automatic sync scheduler.

### Updates
- Added `dotupdate`.
- Supports `--repo`, `--tools`, `--config`, and `--all`.
- Updates Rust/Julia toolchains and Lazy.nvim plugins when detected.

### Profiles
- `workstation`, `laptop`, `server`, and `minimal` profiles now actually set
  feature defaults.
- Added `nu setup.nu --profile <profile>`.
- Added `--dry-run`.

### Diagnostics
- Added persistent sync log and `dotlog`.
- Added environment report and `dotreport --save`.

### Local secrets
- Added machine-local Nushell secrets autoload.
- Added `dotsecrets`.
- Secrets remain outside the synchronized/private-cloud source.

### Project bootstrap
- Added `newproj rust|julia|python|generic <name>`.

## 0.6.0

### Machine configuration
- Added persistent machine profile, GUI-app switch, synchronization policy,
  interval, automatic push/pull switches, stability delay, and feature toggles.
- Existing values are preserved when `setup.nu` is rerun.
- Added `dotconfig`.

### Synchronization visibility
- Added shared `.dotfiles-sync-meta.nuon`.
- Synchronization state now records last writer, writer time, and last action.
- `dotstatus` shows local/cloud dirty state, interval, machine, profile,
  conflict policy, last writer, and last sync.

### Git / SSH
- Added synchronized common + unsynchronized machine-local split.
- Added `~/.gitconfig.local` and `~/.ssh/config.local`.
- Added `dotgitlocal` and `dotsshlocal`.
- git-delta configuration is machine-local and is enabled only when `delta`
  is actually available.

### Package manifests
- Added `packages/common.txt`, `windows.txt`, `macos.txt`, and `linux.txt`.
- Package installation is manifest-driven.
- Added git-delta and lazygit.

### Platform fixes
- Fixed Windows Neovim shim path escaping by converting `\` to `/` before
  writing Lua.

### Sync policy
- Scheduler interval comes from `sync.interval_minutes`.
- `auto_push` and `auto_pull` are configurable.
- Conflict policies: `stop`, `prefer_local`, `prefer_cloud`.
- Default remains the safer `stop` policy.

## 0.5.0

### Automatic cross-machine synchronization
- Added conflict-safe bidirectional synchronization.
- Managed configuration is fingerprinted with SHA-256.
- Local-only changes are automatically published to the private cloud source.
- Cloud-only changes are automatically applied to the local machine.
- If local and cloud both change since the last successful synchronization,
  automatic overwrite is stopped and `SYNC-CONFLICT.txt` is created.
- Automatic synchronization now runs every 1 minute instead of every 15 minutes.
- Added a short stability delay before automatic writes to avoid applying a
  cloud directory while the cloud client is still updating it.
- `dotpush` explicitly resolves a conflict in favor of local configuration.
- `dotpull` explicitly resolves a conflict in favor of cloud configuration.
- Added `dotsync` for a manual automatic-sync cycle.
- `dotstatus` now shows sync baseline and conflict state.

### VS Code
- Extension synchronization is now exact rather than union-only.
- Removing an extension on the authoritative machine propagates to other machines.
- Settings, keybindings, and snippets remain synchronized.

### Safety
- Automatic synchronization does not silently choose a winner when both sides changed.
- Manual `dotpush` and `dotpull` remain available as explicit conflict resolution.

## 0.4.0

First release-candidate style version of Initial-setup.

### Bootstrap
- Added `bootstrap.ps1` for Windows.
- Added `bootstrap.sh` for macOS/Linux.
- Bootstrap installs the core prerequisites required to run `setup.nu`:
  Git, Nushell, Neovim, and chezmoi.
- Windows bootstrap also attempts to install VS Code.
- macOS bootstrap uses Homebrew and can install Homebrew when it is missing.
- Debian/Ubuntu and Fedora/RHEL bootstrap paths use Nushell's official Gemfury repositories.

### Development tools
- Added optional common CLI installation:
  ripgrep, fd, fzf, bat, zoxide, and direnv.
- Added Rust installation via rustup.
- Added Julia installation via Juliaup.
- Added VS Code application installation where a predictable package-manager route exists.

### Configuration synchronization
- Nushell config, env, modules, and autoload.
- Neovim full config directory, including plugin lock files.
- Git configuration.
- SSH config only; private keys remain excluded.
- WezTerm configuration.
- Starship configuration.
- Cargo `~/.cargo/config.toml`.
- Julia `~/.julia/config/startup.jl`.
- VS Code extensions.
- VS Code `settings.json`, `keybindings.json`, and `snippets/`.

### Reliability
- Optional application installers do not abort the full setup.
- Windows CLI installers do not capture `winget` stdout through Nushell `complete`.
- Public Git repository remains separated from private `home/` and `vscode/` data.
- The default private data root remains the parent directory of `Initial-setup`.
