# Canonical access layer for the local machine configuration.
# Normal production writers should use this module instead of writing
# ~/.config/dotfiles/config.nuon directly.
const ROOT = path self ../..
const CORE = path self ./core.nu
const SAFETY = path self ./safety.nu
use $CORE [machine-config-path]
use $SAFETY [atomic-record operation-lease release-lease]


def current-machine-schema [] {
    open --raw ($ROOT | path join "SCHEMA_VERSION")
    | str trim
    | into int
}


def validate-machine-config-record [value: record --allow-legacy] {
    let schema = (try { $value.schema_version? | default 0 | into int } catch {
        error make {msg: "Machine config schema_version must be integer-compatible."}
    })
    if $schema < 0 {
        error make {msg: "Machine config has an invalid negative schema version."}
    }
    let current = (current-machine-schema)
    if $schema > $current {
        error make {msg: ("Machine config schema " + ($schema | into string) + " is newer than supported " + ($current | into string) + ".")}
    }
    if (not $allow_legacy) and $schema != $current {
        error make {msg: ("Refusing to write non-current machine config schema " + ($schema | into string) + "; expected " + ($current | into string) + ".")}
    }
    for key in ["data_root" "tools_root"] {
        let field = ($value | get --optional $key)
        if ($field | describe) != "string" or ($field | str trim | is-empty) {
            error make {msg: ("Machine config requires a non-empty string field: " + $key)}
        }
    }
    $value
}


export def read-machine-config [--allow-legacy] {
    let file = (machine-config-path)
    if not ($file | path exists) {
        error make {msg: ("Machine config not found: " + ($file | into string))}
    }
    if ($file | path type) != "file" {
        error make {msg: ("Machine config is not a regular file: " + ($file | into string))}
    }
    let value = (try { open --raw $file | from nuon } catch {|err|
        error make {msg: ("Unable to parse machine config as NUON: " + ($err.msg? | default ($err | into string)))}
    })
    if not (($value | describe) | str starts-with "record") {
        error make {msg: "Machine config must contain a NUON record."}
    }
    validate-machine-config-record $value --allow-legacy=$allow_legacy | ignore
    $value
}


export def write-machine-config [value: record] {
    validate-machine-config-record $value | ignore
    let file = (machine-config-path)
    atomic-record $file $value
    let saved = (read-machine-config)
    if $saved != $value {
        error make {msg: "Machine config verification failed after atomic write."}
    }
    $file
}

# The existing machine-local config owns paths, not the shared source.
def checked-folder-name [name: string] {
    if not ($name =~ '^[a-z][a-z0-9_-]{0,39}$') { error make {msg: "Use a lower-case work-folder name (letters, digits, underscore or hyphen)."} }
}

def folder-map [value: any] {
    if not (($value | describe) | str starts-with "record") { error make {msg: "Work folders must be a record of named paths."} }
    $value
}

def resolved-folder-path [value: any] {
    if ($value | describe) != "string" or ($value | str trim | is-empty) {
        error make {msg: "A named work folder must be a nonempty path."}
    }
    $value | path expand
}

export def work-folder [name: string = "default"] {
    checked-folder-name $name
    let file = (machine-config-path)
    let config = if ($file | path exists) { read-machine-config --allow-legacy } else { {} }
    let local = (folder-map ($config.local? | default {}))
    let folders = (folder-map ($local.work_folders? | default {}))
    let specific = ($folders | get --optional $name)
    if $specific != null { return (resolved-folder-path $specific) }
    let defaults = ($env.INITIAL_SETUP_WORK_FOLDERS? | default "")
    if not ($defaults | is-empty) {
        let shared = (folder-map (try { $defaults | from json } catch { error make {msg: "INITIAL_SETUP_WORK_FOLDERS must be a JSON object of shared defaults."} }))
        let fallback = ($shared | get --optional $name)
        if $fallback != null { return (resolved-folder-path $fallback) }
    }
    null
}

export def set-work-folder [name: string value: string] {
    checked-folder-name $name
    let expanded = (resolved-folder-path $value)
    let lease = (operation-lease)
    let saved = (try {
        let config = (read-machine-config)
        let local = (folder-map ($config.local? | default {}))
        let folders = (folder-map ($local.work_folders? | default {}))
        let updated = ($folders | upsert $name $expanded)
        write-machine-config ($config | upsert local ($local | upsert work_folders $updated)) | ignore
        true
    } catch { false })
    release-lease $lease
    if not $saved { error make {msg: "Unable to write the local work-folder setting."} }
    {status: "stored-locally", name: $name}
}
