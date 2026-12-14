#!/usr/bin/env nu
const CORE = path self ./modules/core.nu
use $CORE [nu-home machine-context]
# ============================================================
# Write shared synchronization metadata.
# This file is stored at the private data root and is not part
# of the chezmoi source fingerprint.
# ============================================================

const SAFETY = path self ./modules/safety.nu
use $SAFETY [atomic-record]
const LATEST = path self ./modules/sync-latest.nu
use $LATEST [read-content-head next-content-meta]

def main [
    --action: string = "push"
] {
    let context = (
        machine-context
    )

    let data_root = (
        $context.data_root
        | path expand
    )

    let file = (
        $data_root
        | path join ".dotfiles-sync-meta.nuon"
    )

    let parent = (try { $env.INITIAL_SETUP_PARENT_META | from nuon } catch { read-content-head $data_root })
    atomic-record $file (next-content-meta $data_root $parent $context.machine.name $action)

    print (
        "[meta] Last writer: " + $context.machine.name
    )
}
