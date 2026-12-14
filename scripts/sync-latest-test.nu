#!/usr/bin/env nu
# Pure ordering + real local payload observations; no HOME/config/cloud access.
const LATEST = path self ./modules/sync-latest.nu
use $LATEST [latest-plan read-content-head next-content-meta content-hash payload-components changed-components]
def check [ok: bool message: string] {if not $ok {error make {msg: $message}}; print ('[pass] ' + $message)}
def digest [s: string] {$s | hash sha256}
def tests [root: path] {
    let a = (digest A)
    let b = (digest B)
    let c = (digest C)
    let base = {version: 1 local: {rpool: $a files: $a} payload: {rpool: $b files: $b} content_hash: $a revision_id: $a}
    let same = {content_hash: $a trusted: true revision_id: $a ancestors: [] components: $base.payload}
    let next = {content_hash: $b trusted: true revision_id: $b ancestors: [$a] components: {rpool: $c files: $b}}
    check ((latest-plan null $same $base.local).action == 'legacy') 'Old state requires conservative bootstrap, not blind overwrite'
    check ((latest-plan $base $same $base.local).action == 'adopt') 'Unchanged content only advances local observation'
    check ((latest-plan $base $same {rpool: $c files: $a}).action == 'push') 'Only local actual changes select push'
    check ((latest-plan $base $next $base.local).action == 'pull') 'Descendant with only incoming changes selects pull'
    check ((latest-plan $base $next {rpool: $c files: $a}).action == 'conflict') 'Independent edits to same component require choice'
    check ((latest-plan $base $next {rpool: $a files: $c}).action == 'conflict') 'Independent cross-component edits never recapture each other'
    check ((latest-plan $base $next {rpool: $c files: $a} ['rpool']).action == 'adopt') 'Exact convergence avoids false both-changed conflicts'
    check ((latest-plan $base ($next | upsert ancestors []) $base.local).action == 'conflict') 'An unrelated or older snapshot is not called latest'
    check ((latest-plan $base ($next | upsert trusted false) $base.local).action == 'conflict') 'Incomplete payload metadata cannot authorize a pull'
    let future = ($next | merge {updated_at: '2099-01-01' last_sync: '1990-01-01'})
    check ((latest-plan $base $future $base.local).action == 'pull') 'Display clock changes do not affect ordering'
    check ((latest-plan $base $next {rpool: 'UNVERIFIABLE' files: $a}).action == 'legacy') 'Unverifiable exports never authorize a latest operation'
    check ((latest-plan ($base | upsert local.rpool 'UNVERIFIABLE') $same $base.local).action == 'legacy') 'Unverifiable previous local baseline never authorizes a new automatic push'
    check ((latest-plan ($base | upsert payload.rpool 'UNVERIFIABLE') $next $base.local).action == 'legacy') 'Malformed previous payload baseline fails closed'
    check ((changed-components {a: $a} {a: $a 'ssh:key': $b}) == ['ssh:key']) 'Enrolling a key adds exactly one tracked component'
    mkdir ($root | path join home)
    'setting one' | save ($root | path join home dot_test)
    let initial = (read-content-head $root)
    check (not $initial.trusted) 'Missing revision metadata is untrusted'
    let first = (next-content-meta $root $initial A push)
    $first | to nuon | save ($root | path join '.dotfiles-sync-meta.nuon')
    let head = (read-content-head $root)
    check $head.trusted 'Content-bound metadata validates'
    check ($head.content_hash == $initial.content_hash) 'Metadata does not change the settings content hash'
    let noop = (next-content-meta $root $head B push)
    check ($noop.revision_id == $head.revision_id and $noop.ancestors == []) 'No-op push does not invent a change revision'
    'setting two' | save --force ($root | path join home dot_test)
    check (not (read-content-head $root).trusted) 'Partially delivered changed file invalidates old metadata'
    let second = (next-content-meta $root $head A push)
    $second | to nuon | save --force ($root | path join '.dotfiles-sync-meta.nuon')
    let later = (read-content-head $root)
    check ($later.trusted and $head.revision_id in $later.ancestors) 'A real content edit retains its parent revision'
    check ((payload-components $root | columns) == ['files']) 'Payload component map excludes synchronization metadata'
    'setting one' | save --force ($root | path join home dot_test)
    next-content-meta $root $later A rollback | to nuon | save --force ($root | path join '.dotfiles-sync-meta.nuon')
    let reverted = (read-content-head $root)
    check ($reverted.content_hash == $head.content_hash and $reverted.revision_id != $head.revision_id) 'A to B to A creates a distinct revision despite identical content'
    'stale peer branch' | save --force ($root | path join home dot_test)
    next-content-meta $root $head W push | to nuon | save --force ($root | path join '.dotfiles-sync-meta.nuon')
    let stale = (read-content-head $root)
    let latest_base = {version: 1 local: {files: $a} payload: $reverted.components content_hash: $reverted.content_hash revision_id: $reverted.revision_id}
    check ((latest-plan $latest_base $stale {files: $a}).action == 'conflict') 'An older same-content ancestor cannot authorize a stale branch over a later revert'
    mkdir ($root | path join secrets)
    'encrypted-fixture' | save ($root | path join secrets wireguard-device.age)
    'encrypted-fixture' | save ($root | path join secrets custom.age)
    let groups = (payload-components $root | columns)
    check ('wireguard' in $groups and 'vault' in $groups) 'WireGuard device ciphertext and generic vault secrets never share the home-files convergence group'
}
def main [] {
    let base = (($env.TMPDIR? | default '/tmp') | path join ('sync-latest-test-' + (random uuid)))
    mkdir $base
    try {tests $base} catch {|err| print --stderr ('[kept] ' + $base); error make $err}
    rm --recursive --force $base
    print '[ok] Latest content history regressions passed.'
}
