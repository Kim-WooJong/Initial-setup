#!/usr/bin/env nu
const VAULT = path self ./modules/vault.nu
const CORE = path self ./modules/core.nu
const SAFETY = path self ./modules/safety.nu
use $VAULT *
use $CORE [error-message failure-envelope captured-failure machine-context]
use $SAFETY [operation-lock lock-release]
const PROVIDER = path self ./modules/sync-provider.nu
use $PROVIDER [load-provider assert-expected-head provider-head record-provider-state remote-lock release-remote-lock]
const SSH_KEYS = path self ./modules/ssh-key-sync.nu
use $SSH_KEYS [ssh-key-add ssh-key-add-all ssh-key-remove ssh-key-list ssh-key-candidates ssh-key-add-selected]
const LATEST = path self ./modules/sync-latest.nu
use $LATEST [read-content-head next-content-meta]
use $SAFETY [atomic-record]

# Never print an entire error record: raw/debug/details can be verbose or contain
# unrelated values. Prefer the original rendered location, with a text fallback.
def show-vault-failure [err: any context: string] {
    print --stderr ("[vault] " + $context)
    let rendered = (try { $err | get --optional rendered } catch { null })
    if ($rendered | describe) == "string" and not ($rendered | is-empty) {
        print --stderr $rendered
    } else { print --stderr (error-message $err "Vault operation failed.") }
}

def main [action: string = "status" name: string = "" --force --remove-legacy --recipient: string = "" --check --execute --names: string = "" --overwrite --dry-run] {
    if not ($action in ["status" "init" "capture" "restore" "migrate-rclone" "rekey" "ssh-key-add" "ssh-key-add-all" "ssh-key-remove" "ssh-key-list" "ssh-key-candidates" "ssh-key-select"]) {
        error make {msg: "Use: status, init [--check], capture NAME, restore NAME, migrate-rclone, rekey [--execute], ssh-key-add NAME, ssh-key-add-all, ssh-key-remove NAME, ssh-key-list."}
    }
    if $overwrite and $action not-in ['ssh-key-add' 'ssh-key-select'] {error make {msg: '--overwrite is only supported for explicitly selected SSH key names.'}}
    if $dry_run and $action not-in ['ssh-key-add' 'ssh-key-select' 'ssh-key-add-all'] {error make {msg: '--dry-run is only supported for SSH key enrollment.'}}
    if $names != '' and $action != 'ssh-key-select' {error make {msg: '--names belongs to ssh-key-select.'}}
    if $execute and $action != "rekey" { error make {msg: "--execute is supported only by dotvault rekey."} }
    # Rekey preview is read-only and takes no lock.
    if $action == "rekey" and not $execute { rekey-vault-to-identity; return }
    if $check and $action != "init" { error make {msg: "--check is supported only by dotvault init."} }
    if $action == "status" {
        if not (vault-configured) { print "Vault: not configured (no plaintext capture permitted)."; return }
        let config = (load-vault)
        print ($config.entries | each {|entry|
            {name: $entry.name encrypted_copy: ((ciphertext-path $entry.name) | path exists) auto_capture: ($entry.auto_capture? | default false) auto_restore: ($entry.auto_restore? | default false)}
        })
        print "rclone entries are captured by dotpush and restored by dotpull automatically."
        print "No secret values are displayed."
        return
    }
    # Read-only init preflight does not acquire any lock or load the provider.
    if $action == "init" and $check { initialize-vault $recipient --check; return }
    if $action == "ssh-key-list" { print (ssh-key-list ((machine-context).data_root | path expand)); return }

    if $action == 'ssh-key-candidates' {print (ssh-key-candidates ((machine-context).data_root | path expand)); return}
    let selected = if $action == 'ssh-key-select' {
        if $names != '' { $names | split row ',' | each {|n| $n | str trim} | where {|n| $n != ''} | uniq } else {
            if not (is-terminal --stdin) or not (is-terminal --stderr) {error make {msg: 'Interactive selection needs a terminal. Use dotvault ssh-key candidates, then dotvault ssh-key select --names key1,key2.'}}
            let choices = (ssh-key-candidates ((machine-context).data_root | path expand) | where status != 'missing-locally')
            if ($choices | is-empty) {return}
            print --stderr 'Select only the private keys to synchronize (space toggles selection; escape cancels).'
            let picked = ($choices | input list --multi --display name)
            let names = ($picked | default [] | get --optional name | default [])
            if ($names | is-empty) {return}
            print --stderr ('Selected key names: ' + ($names | str join ', '))
            print --stderr 'Enroll this selection? [y/N]'
            let confirm = (input | str trim)
            if $confirm not-in ['y' 'Y'] {return}
            $names
        }
    } else { [] }
    if $dry_run {
        let root = ((machine-context).data_root | path expand)
        let chosen = if $action == 'ssh-key-add' {[$name]} else if $action == 'ssh-key-select' {$selected} else {ssh-key-candidates $root | where status == 'not-enrolled' | get name}
        ssh-key-add-selected $root $chosen --overwrite=$overwrite --dry-run
        return
    }
    let lock = (operation-lock)
    mut store_lock = null
    let operation_result = (try {
        if $action == "init" {
            initialize-vault $recipient
        } else if $action == "rekey" {
            rekey-vault-to-identity --execute
        } else if $action == "restore" {
            restore-secret $name $force
        } else {
            # Only capture/migration write to the private source. These paths
            # retain the provider lock and revision check; init never resets it.
            let provider = (load-provider)
            $store_lock = (remote-lock $provider)
            if $provider.kind == "directory" { assert-expected-head $provider | ignore }
            let data_root = ((machine-context).data_root | path expand)
            let parent = (read-content-head $data_root)
            if $action == "capture" { capture-secret $name } else if $action == "ssh-key-add" { ssh-key-add $data_root $name --overwrite=$overwrite } else if $action == "ssh-key-select" { ssh-key-add-selected $data_root $selected --overwrite=$overwrite } else if $action == "ssh-key-add-all" { ssh-key-add-all $data_root } else if $action == "ssh-key-remove" { ssh-key-remove $data_root $name } else { migrate-rclone-secret $remove_legacy }
            if $action in ['capture' 'migrate-rclone' 'ssh-key-add' 'ssh-key-add-all' 'ssh-key-select' 'ssh-key-remove'] {
                atomic-record ($data_root | path join '.dotfiles-sync-meta.nuon') (next-content-meta $data_root $parent (machine-context).machine.name $action)
            }
            if $provider.kind == "directory" { record-provider-state $provider (provider-head $provider) }
        }
        null
    } catch {|err|
        show-vault-failure $err ("Original failure during " + $action + ":")
        failure-envelope true
    })
    let operation_failure = (captured-failure $operation_result)

    # Always attempt BOTH releases before reporting failure. No timeout-based
    # unlock, automatic credential deletion, or success-on-error fallback.
    let remote_cleanup_result = (try { release-remote-lock $store_lock; null } catch {|err|
        show-vault-failure $err "Remote-lock cleanup also failed:"
        failure-envelope true
    })
    let local_cleanup_result = (try { lock-release $lock; null } catch {|err|
        show-vault-failure $err "Local-lock cleanup also failed:"
        failure-envelope true
    })
    let remote_cleanup_error = (captured-failure $remote_cleanup_result)
    let local_cleanup_error = (captured-failure $local_cleanup_result)
    # Diagnostics were emitted at the catch site. Do not manufacture a new error
    # at the footer and relocate the blame away from the original failure.
    if $operation_failure != null or $remote_cleanup_error != null or $local_cleanup_error != null { exit 1 }
}
