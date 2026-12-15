# Content-based synchronization history. Wall-clock timestamps are display only.
# Keep provider tree hashes and legacy local fingerprints unchanged.
const PROVIDER = path self ./sync-provider.nu
const SAFETY = path self ./safety.nu
const SUBPROCESS = path self ./subprocess.nu
const CORE = path self ./core.nu
const RPOOL = path self ./rpool-sync.nu
const SSH = path self ./ssh-key-sync.nu
use $PROVIDER [workspace-manifest]
use $SAFETY [manifest-hash]
use $SUBPROCESS [run-command command-failure-message]
use $CORE [machine-context]
use $RPOOL [rpool-verify]
use $SSH [ssh-keys-verify ssh-excluded-components]
const TEXT_CASE = path self ./text-case.nu
use $TEXT_CASE [text-lower]
const PROTECTED = path self ./conflicts.nu
use $PROTECTED [target-path]
const ROOT = path self ../..

export def payload-components [root: path] {
    let rows = (workspace-manifest $root | where path != '.dotfiles-sync-meta.nuon')
    mut groups = {}
    for row in $rows {
        let group = if ($row.path | str starts-with 'rpool/') { 'rpool' } else if ($row.path | str starts-with 'secrets/ssh/') {
            'ssh:' + ($row.path | path basename | str replace --regex '\.age$' '')
        } else if $row.path == 'secrets/rclone.age' { 'rclone' } else if ($row.path | str starts-with 'secrets/wireguard-') { 'wireguard' } else if ($row.path | str starts-with 'secrets/') {'vault'} else if ($row.path | str starts-with 'vscode/') { 'vscode' } else if ($row.path | str starts-with 'home/') or $row.path == '.chezmoiroot' {'files'} else {'other'}
        $groups = ($groups | upsert $group (($groups | get --optional $group | default []) | append $row))
    }
    $groups | transpose name rows | each {|g| {name: $g.name hash: (manifest-hash $g.rows)} } | reduce --fold {} {|g, acc| $acc | upsert $g.name $g.hash }
}

export def content-hash [root: path] {
    workspace-manifest $root | where path != '.dotfiles-sync-meta.nuon' | manifest-hash $in
}

export def read-content-head [root: path] {
    let content = (content-hash $root)
    let file = ($root | path join '.dotfiles-sync-meta.nuon')
    let meta = (try {open $file} catch { {} })
    let ancestors = ($meta.ancestors? | default [])
    let valid = (try {
        ($meta.version? == '2') and ($meta.content_hash? == $content) and (($meta.revision_id? | default '') =~ '^[a-f0-9]{64}$') and (($ancestors | length) <= 64) and ($ancestors | all {|id| ($id | describe) == 'string' and ($id =~ '^[a-f0-9]{64}$') })
    } catch { false })
    {content_hash: $content components: (payload-components $root) trusted: $valid revision_id: (if $valid {$meta.revision_id} else {''}) ancestors: (if $valid {$ancestors} else {[]})}
}

export def next-content-meta [root: path parent: record writer: string action: string] {
    let content = (content-hash $root)
    let history = if ($parent.trusted? | default false) {
        if $parent.content_hash == $content { $parent.ancestors } else { [$parent.revision_id] | append $parent.ancestors | uniq | first 64 }
    } else { [] }
    let revision = if ($parent.trusted? | default false) and $parent.content_hash == $content {$parent.revision_id} else { [($parent.revision_id? | default '') $content $writer (random uuid)] | to json --raw | hash sha256 }
    {version: '2' revision_id: $revision content_hash: $content ancestors: $history last_writer: $writer last_action: $action updated_at: (date now | format date '%Y-%m-%d %H:%M:%S %z')}
}

export def local-components [] {
    let result = (run-command $nu.current-exe ['--no-config-file' ($ROOT | path join scripts sync-fingerprint.nu) '--kind' 'local-components'])
    if not $result.ok {error make {msg: (command-failure-message 'Tracked local settings' $result)}}
    let parsed = ($result.stdout | from json)
    if not (($parsed | describe) | str starts-with 'record') {error make {msg: 'Tracked-settings fingerprint did not return a JSON record; baseline was not advanced.'}}
    $parsed
}

export def changed-components [before: record after: record] {
    $before | columns | append ($after | columns) | uniq | sort | where {|k| ($before | get --optional $k) != ($after | get --optional $k) }
}

# Pure three-way decision. No timestamp or mtime can establish authority.
export def latest-plan [baseline: any head: record local: record converged: list = []] {
    let valid = (try {
        $baseline.version == 1 and ($baseline.local | describe | str starts-with 'record') and ($baseline.payload | describe | str starts-with 'record') and ($baseline.content_hash =~ '^[a-f0-9]{64}$') and (($baseline.local | values) | all {|h| ($h | describe) == 'string' and ($h =~ '^[a-f0-9]{64}$') }) and (($baseline.payload | values) | all {|h| ($h | describe) == 'string' and ($h =~ '^[a-f0-9]{64}$') }) and (($local | values) | all {|h| ($h | describe) == 'string' and ($h =~ '^[a-f0-9]{64}$') })
    } catch { false })
    if not $valid {return {action: 'legacy' local: [] cloud: [] reason: 'No compatible content baseline; retain conservative conflict protection.'}}
    let lc = (changed-components $baseline.local $local | where {|k| $k not-in $converged })
    let cc = (changed-components $baseline.payload $head.components | where {|k| $k not-in $converged })
    let descendant = ($head.trusted? | default false) and ($baseline.revision_id? | default '') != '' and ($head.revision_id == $baseline.revision_id or $baseline.revision_id in $head.ancestors)
    let identical_observation = $head.content_hash == $baseline.content_hash and ($lc | is-empty)
    if not $descendant and not $identical_observation {return {action: 'conflict' local: $lc cloud: $cc reason: 'Incoming history is missing, divergent, incomplete, or older than this baseline.'}}
    let action = if ($lc | is-empty) and ($cc | is-empty) {'adopt'} else if ($lc | is-empty) {'pull'} else if ($cc | is-empty) {'push'} else {'conflict'}
    {action: $action local: $lc cloud: $cc reason: (if $action == 'conflict' {'Both sides contain independent edits; choose an explicit direction.'} else {'Content history establishes a safe forward operation.'})}
}

# Exact content matches can recover after an interrupted baseline update.
# Unsupported components remain conflicts, never assumed equal.
export def converged-components [source: path keys: list] {
    mut same = []
    if 'rpool' in $keys {
        let r = (try {rpool-verify $source} catch { {} })
        if ($r.status? | default '') == 'match' { $same = ($same | append 'rpool') }
    }
    if ($keys | any {|k| $k | str starts-with 'ssh:' }) {
        let r = (ssh-keys-verify $source)
        for row in ($r.keys? | default []) {
            if ($row | describe | str starts-with 'record') and ($row.status? == 'match') { $same = ($same | append ('ssh:' + $row.name)) }
        }
    }
    for key in ($keys | where {|k| $k | str starts-with 'protected:'}) {
        let entry = ($key | str substring 10..)
        let target = (target-path $entry)
        let managed = (run-command chezmoi ['--source' ($source | into string) 'source-path' ($target | into string)])
        if $managed.ok and not ($managed.stdout | str trim | is-empty) {
            let status = (run-command chezmoi ['--source' ($source | into string) 'status' ($target | into string)])
            if $status.ok and ($status.stdout | str trim | is-empty) {$same = ($same | append $key)}
        }
    }
    if 'files' in $keys {
        let status = (run-command chezmoi ['--source' ($source | into string) 'status'])
        if $status.ok and ($status.stdout | str trim | is-empty) { $same = ($same | append 'files') }
    }
    $same
}

export def assess-latest [state: record source: path] {
    let local = (local-components)
    let head = (read-content-head $source)
    let base = ($state.latest? | default null)
    let initial = (latest-plan $base $head $local)
    if $initial.action == 'legacy' {return ($initial | merge {head: $head components: $local})}
    let changed = ($initial.local | append $initial.cloud | uniq)
    let absent_keys = ($changed | where {|k| ($k | str starts-with 'ssh:') and ($local | get --optional $k) == null and ($head.components | get --optional $k) == null })
    let local_only_ssh = (ssh-excluded-components)
    let skipped = ($changed | where {|k| ($k | text-lower) in $local_only_ssh })
    let relevant = ($changed | where {|k| $k not-in $skipped })
    let same = (converged-components $source $relevant | append $absent_keys | append $skipped | uniq)
    latest-plan $base $head $local $same | merge {head: $head components: $local}
}
