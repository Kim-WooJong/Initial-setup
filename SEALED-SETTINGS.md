# Sealed settings snapshots (advanced)

Sealed sync is an **opt-in** whole-payload backup transport. It writes only age ciphertext and format metadata to a dedicated folder managed by your existing filesystem cloud client. It requires Python 3.9+, age, age-keygen and an owner-only local state directory. It targets macOS and Linux filesystems supporting no-follow directory operations, atomic same-directory hard links, and owner-only permissions. Native Windows is disabled for this feature until equivalent ACL, reparse-point and publication guarantees are implemented. The legacy commands are unchanged on an unenrolled machine.

## Approve and preview

Use a new, empty cloud-client folder separate from the old private source, Git checkout, local identity, and restore workspace. Use a unique lower-case device ID on each machine. Choose a local owner-only directory for the policy and recovery identity. Use an existing native X25519 age identity dedicated to this store, or generate a new one locally with age-keygen; never put the identity inside the cloud store or share it in chat. Keep a separate offline recovery copy and the public recipient. If the identity is lost, the data cannot be recovered from the encrypted store alone. Transfer the identity to an authorized second device separately, with owner-only permissions. All holders of this identity can decrypt all shared and device snapshots; device separation governs capture and default restore, not cryptographic access. Keep the store private and trust its writers; age does not sign the publisher's identity.

Example (replace placeholders, after reviewing the locations):

~~~nu
dotctl advanced encrypted configure --store /path/to/cloud/SealedSettings --identity /local/secure/identity.txt --recipient age1... --device machine-a --ssh --rclone --settings /local/approved/private
dotctl advanced encrypted preview --names
dotctl advanced encrypted backup
dotctl advanced encrypted backup --execute
~~~

Configure deliberately approves only selected scopes. The default preview and backup without execute do not publish. Preview names are optional and local; do not share them if they identify sensitive settings. The encrypted payload is the entire selected snapshot, not just its secret files:

- Shared settings: supported managed roots in the explicitly selected settings tree (home, vscode, toolchains, secrets, the chezmoi marker, sync metadata, and supported RPool artifact paths). This is a managed source snapshot, not a scan of the live home; it does not implicitly run chezmoi capture. Review or refresh your local managed source before backup. Unknown root-level files, Git metadata, common browser credential/session directories, and age recovery identities do not belong in the shared snapshot.
- Device scope: approved SSH scans top-level regular files in ~/.ssh for supported private-key headers, matching public sidecars, and the config file. It does not enroll each key individually and does not follow Include statements, symlinks, or search other SSH directories. Host caches, authorized_keys, nested files, PPK, browser sessions, OS keychains, and unrelated files are not captured. Approved rclone covers only ~/.config/rclone/rclone.conf; custom RCLONE_CONFIG is refused. Newly discovered matching files are included on the next backup within the same approved scope.
- Shared snapshots and per-device files persist independently. Shared files or unavailable device roots are not automatically removed. When a selected device root is readable, removed device files are absent from the newest snapshot; historical snapshots remain recoverable. Same-name paths across different devices remain separate; case/Unicode file collisions within one namespace or a reused device ID from a different local policy stop the operation.

## Status, backup, sync and recovery

| Command | Meaning |
|---|---|
| dotctl advanced encrypted status | Verify the encrypted head and report the local baseline, device IDs and selected scopes. |
| dotctl advanced encrypted preview [--names] | Read the approved scope and show what the next backup would capture; no store writes. |
| dotctl advanced encrypted backup --execute | Publish a locally verified encrypted snapshot if the pinned head matches. No live apply. |
| dotctl sync | On an enrolled device, run one encrypted backup; otherwise retain the established legacy sync cycle. |
| dotctl advanced encrypted restore --destination NEW_PATH | Preview restoration into a new owner-only local directory; add --execute to extract. |
| dotctl backup / dotctl restore | Legacy local snapshots of a private source; not encrypted cloud backup/restore. |

To restore on a new device, configure it against the same store with the separately recovered identity and a **new** device ID. Restore shared settings and explicitly pick an old device with --device machine-a only if you intend to recover that device's credentials. You can choose an older verified --revision. Create an owner-only local parent first; use a fresh destination outside any Git checkout, cloud folder, settings root, or live SSH directory. A destination with .restore-incomplete was interrupted: do not apply it. Inspect the shared/ and device/ trees and then separately reconcile or import the files you want. Imported legacy `secrets/` and RPool crypt artifacts remain encrypted inside the backup but are not exported by default; use `--legacy-secrets` to stage them separately under `legacy/`. The command never replaces live settings or automatically installs SSH keys. Review transferred SSH config directives before using them.

A new writer or a writer behind the cloud head cannot publish until you inspect the newer snapshot, reconcile shared edits locally, and explicitly run dotctl advanced encrypted adopt --head REVISION. On a filesystem cloud client, separate machines may publish concurrent immutable revisions while offline; no server-side lock is assumed. Once visible together, divergent or missing ancestry blocks further writes. Keep all versions and reconcile manually into a separately reviewed new store; do not delete an apparent competitor to make a write succeed. An already-enrolled device detects a cloud view missing its pinned revision. A brand-new recovery device cannot detect replay without a separately saved trusted revision. Save a trusted revision ID with your offline recovery plan.

## Machine-local project paths

Use `dotctl config local work-folder default --set /absolute/local/project-root` to set the default for `newproj`, or replace `default` with a named folder for lookup. These values live under `local.work_folders` in the existing machine `~/.config/dotfiles/config.nuon`. `dotctl config local` still edits the existing Nushell `local.nu`; it is not a second work-folder store. A local named value wins over the same name in an optional shared `INITIAL_SETUP_WORK_FOLDERS` JSON environment string. An explicit `newproj --path` remains an invocation override. With neither a configured default nor `--path`, `newproj` still uses the current directory. Work-folder paths, recognized local config files and their chezmoi source forms are not included in encrypted discovery, cloud payloads or staged restore. The existing machine configuration rollback excludes `config.local` and preserves the current local value on restore. No additional device backup is created.

Scheduled backup is off by default. Only after a verified first backup, dotctl advanced encrypted automation enable permits the existing upgraded worker to publish encrypted snapshots if its existing sync and auto_push settings are enabled. Disable with dotctl advanced encrypted automation disable. No scheduler is installed by these commands; the existing worker must already run from a compatible checkout with Python and age on its PATH. Scheduled backup never pulls or applies settings. No plaintext diagnostic or fallback to legacy transport is used for scheduled encrypted backups.

## Migrate without modifying the old store

1. Inventory and pause older clients and their jobs before migration. An older checkout cannot recognize the new marker. Never point older software at the new encrypted folder; use a separate folder and provider permissions where possible.
2. Configure with the old managed private source explicitly selected, preferably from a verified local offline copy, and a **different** new cloud-client folder. Do not make the old source the new store. Run dotctl advanced encrypted migrate (preview), then dotctl advanced encrypted migrate --execute. The old source is read only; existing ciphertext inside it is nested inside the new whole-payload ciphertext.
3. Verify restoration in a private staging directory on a second device. If older provider copies and server-side versions contain plaintext, they remain unchanged; retention/removal and any real cutover require a distinct decision. Upgraded legacy setup sync and normal push/pull are blocked while sealed sync is configured. Keep the local enrollment marker: if the local policy is lost, the marker prevents a fallback to plaintext transport. Legacy local backup/restore and aliases remain for compatibility; old transports do not read the sealed format.

## Candidate limitations

Filesystem cloud-client folders only; the old rclone revision-store protocol is not upgraded in place. This version has no automatic live apply, store-wide key rotation, server-verified publisher signatures, automatic conflict merge, or automatic retention pruning. Each revision is self-contained. The candidate caps a payload at roughly 24 MiB encoded, an individual file at 6 MiB, and the store at 128 revisions. Unsupported ownership, permissions, link semantics, corrupted data, a mismatched recipient or a wrong identity stop the operation. Do not treat a local test as verification of a real cloud provider or of an OS not tested.
