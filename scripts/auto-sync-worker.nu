#!/usr/bin/env nu
const CORE = path self ./modules/core.nu
use $CORE [nu-home try-machine-context encrypted-sync-configured encrypted-sync-policy]
const CLOUD_CONFIG = path self ./modules/cloud-wins-config.nu
use $CLOUD_CONFIG [cloud-mode-active]
const SUBPROCESS = path self ./modules/subprocess.nu
const SYNC_STATE = path self ./modules/sync-state.nu
use $SUBPROCESS [run-command command-failure-message]
use $SYNC_STATE [sync-state-file read-sync-state]
const LATEST = path self ./modules/sync-latest.nu
const PROVIDER = path self ./modules/sync-provider.nu
use $LATEST [local-components]
use $PROVIDER [load-provider]

const TOOLS_ROOT = path self ..

def conflict-file [] {
    (nu-home)
    | path join ".config" "dotfiles" "SYNC-CONFLICT.txt"
}

def log [
    level: string
    message: string
] {
    let script = ($TOOLS_ROOT | path join "scripts" "log-event.nu")
    let args = [
        $script
        "--level"
        $level
        "--message"
        $message
    ]

    let result = (run-command $nu.current-exe (["--no-config-file"] | append $args))
    if not $result.ok {
        print --stderr ("[warn] Event logging failed: " + (command-failure-message "log-event" $result))
    }
}

def fingerprint [kind: string] {
    let script = ($TOOLS_ROOT | path join "scripts" "sync-fingerprint.nu")
    let result = (run-command $nu.current-exe ["--no-config-file" $script "--kind" $kind])
    if not $result.ok { error make { msg: ((command-failure-message ("Fingerprint " + $kind) $result) + (char nl) + "Synchronization baseline was not advanced.") } }
    let value = ($result.stdout | str trim)
    if not ($value =~ '^[a-f0-9]{64}$') and not ($kind == "cloud" and ($value | is-empty)) {
        error make { msg: "Invalid fingerprint result." }
    }
    $value
}

def run-script [name: string] {
    let script = ($TOOLS_ROOT | path join "scripts" $name)
    let result = (run-command $nu.current-exe ["--no-config-file" $script])
    if not $result.ok and not ($result.diagnostic | str trim | is-empty) { print --stderr $result.diagnostic }
    if $result.exit_code == null { 1 } else { $result.exit_code }
}

def wait-stable [seconds: int] {
    let delay = ($seconds | into duration --unit sec)
    sleep $delay
}

def write-conflict [
    context: record
    reason: string
    baseline_local: string
    current_local: string
    baseline_cloud: string
    current_cloud: string
] {
    let file = (conflict-file)
    mkdir ($file | path dirname)

    let timestamp = (date now | format date "%Y-%m-%d %H:%M:%S %z")

    [
        "DOTFILES SYNC CONFLICT"
        ""
        ("Machine: " + $context.machine.name)
        ("Time: " + $timestamp)
        ("Reason: " + $reason)
        ""
        ("Baseline local: " + $baseline_local)
        ("Current local:  " + $current_local)
        ""
        ("Baseline cloud: " + $baseline_cloud)
        ("Current cloud:  " + $current_cloud)
        ""
        "Automatic overwrite was stopped."
        ""
        "Resolve explicitly:"
        "  dotresolve -> review/merge protected or conflicting files"
        "  dotpush    -> local configuration wins"
        "  dotpull    -> cloud configuration wins when no protected conflict remains"
        ""
    ]
    | str join (char nl)
    | save --force $file

    log "CONFLICT" $reason
    print "[conflict] Local and cloud configuration both changed."
    print ("[conflict] " + ($file | into string))
}

def resolve-both-changed [
    context: record
    state: record
    current_local: string
    current_cloud: string
] {
    let policy = $context.sync.conflict_policy

    if $policy == "prefer_local" {
        log "WARN" "Both sides changed; prefer_local policy selected."

        if not $context.sync.auto_push {
            print "[skip] auto_push is disabled"
            return
        }

        let exit_code = (run-script "sync-up.nu")
        if $exit_code != 0 {
            write-conflict $context "Automatic prefer_local push was rejected by the transport/baseline guard." $state.local_hash $current_local $state.cloud_hash $current_cloud
        }
        return
    }

    if $policy == "prefer_cloud" {
        log "WARN" "Both sides changed; prefer_cloud policy selected."

        if not $context.sync.auto_pull {
            print "[skip] auto_pull is disabled"
            return
        }

        let exit_code = (run-script "sync-down.nu")
        if $exit_code != 0 {
            write-conflict $context "Automatic prefer_cloud pull failed or was blocked by protected-file policy." $state.local_hash $current_local $state.cloud_hash $current_cloud
        }
        return
    }

    write-conflict $context "Local and cloud changed since the last successful sync." $state.local_hash $current_local $state.cloud_hash $current_cloud
}

def main [] {
    if (cloud-mode-active) { return }
    let context = (try-machine-context)

    if $context == null {
        return
    }

    if not $context.sync.enabled {
        return
    }

    if (encrypted-sync-configured) {
        if not ($context.sync.auto_push? | default false) { return }
        let script = ($TOOLS_ROOT | path join "scripts" "sealed-sync.py")
        let result = (run-command "python3" [$script "--policy" (encrypted-sync-policy) "scheduled"])
        if not $result.ok { error make {msg: "Encrypted scheduled backup stopped; run dotctl encrypted status. No legacy sync was attempted."} }
        return
    }

    let data_root = ($context.data_root | path expand)

    if not ($data_root | path exists) {
        log "WARN" "Private data root is unavailable."
        return
    }

    let state_path = (sync-state-file)

    if not ($state_path | path exists) {
        log "WARN" "Sync baseline is missing."
        print "[skip] Sync baseline is missing."
        return
    }

    let state = (read-sync-state $state_path)
    if $state.latest? != null and (load-provider).kind == 'directory' {
        let components = (local-components)
        let cloud = (fingerprint 'cloud')
        if $components == $state.latest.local and $cloud == $state.cloud_hash {return}
        wait-stable $context.sync.stability_delay_seconds
        let script = ($TOOLS_ROOT | path join scripts sync-transport.nu)
        let result = (run-command $nu.current-exe ['--no-config-file' $script 'sync'])
        if not $result.ok {
            let reason = ('Latest-setting reconciliation stopped: ' + ($result.diagnostic? | default 'Review independent changes with dotresolve.'))
            if $reason =~ 'LATEST_CONFLICT|SSH key choice required|Both local and incoming SSH' {
                write-conflict $context $reason $state.local_hash (fingerprint 'local') $state.cloud_hash (fingerprint 'cloud')
            } else {log 'WARN' $reason}
        } else if ($result.stdout | str contains 'LATEST_DIRECTION_DISABLED') {log 'INFO' 'Latest direction is disabled; no synchronization or baseline update was performed.'} else {log 'INFO' 'Latest setting changes synchronized or converged baseline adopted.'}
        return
    }
    let current_local = (fingerprint "local")
    let current_cloud = (fingerprint "cloud")
    let local_changed = ($current_local != $state.local_hash) or ($state.latest?.local? != null and (local-components) != $state.latest.local)
    let cloud_changed = ($current_cloud != $state.cloud_hash)

    if not $local_changed and not $cloud_changed {
        return
    }

    if $local_changed and $cloud_changed {
        resolve-both-changed $context $state $current_local $current_cloud
        return
    }

    let delay = $context.sync.stability_delay_seconds

    if $local_changed {
        if not $context.sync.auto_push {
            log "INFO" "Local change detected but auto_push is disabled."
            return
        }

        wait-stable $delay

        let cloud_after_delay = (fingerprint "cloud")

        if $cloud_after_delay != $current_cloud {
            write-conflict $context "Cloud changed while a local update was waiting to publish." $state.local_hash $current_local $state.cloud_hash $cloud_after_delay
            return
        }

        log "INFO" "Local configuration changed; starting automatic push."

        let exit_code = (run-script "sync-up.nu")

        if $exit_code != 0 {
            log "ERROR" "Automatic sync-up failed."
            print "[warn] Automatic sync-up failed."
        } else {
            log "INFO" "Automatic sync-up completed."
        }

        return
    }

    if $cloud_changed {
        if not $context.sync.auto_pull {
            log "INFO" "Cloud change detected but auto_pull is disabled."
            return
        }

        wait-stable $delay

        let cloud_after_delay = (fingerprint "cloud")

        if $cloud_after_delay != $current_cloud {
            log "INFO" "Cloud source is still changing; retry next cycle."
            return
        }

        let local_after_delay = (fingerprint "local")

        if $local_after_delay != $current_local {
            write-conflict $context "Local changed while a cloud update was waiting to apply." $state.local_hash $local_after_delay $state.cloud_hash $current_cloud
            return
        }

        log "INFO" "Cloud configuration changed; starting automatic pull."

        let exit_code = (run-script "sync-down.nu")

        if $exit_code != 0 {
            log "ERROR" "Automatic sync-down failed."
            write-conflict $context "Automatic pull failed or was blocked by protected-file policy." $state.local_hash $current_local $state.cloud_hash $current_cloud
            print "[warn] Automatic sync-down failed; run dotresolve."
        } else {
            log "INFO" "Automatic sync-down completed."
        }
    }
}
