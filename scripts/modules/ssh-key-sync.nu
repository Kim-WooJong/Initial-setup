# Age-encrypted synchronization of selected SSH private keys.
#
# Enrollment is explicit per key, or per device with `dotctl config ssh --enable-auto`. Each
# enrolled private key is encrypted to the vault recipients at
# <data_root>/secrets/ssh/<name>.age. The set of those .age files IS the
# manifest, so no extra metadata file is published. dotpush re-encrypts changed
# enrolled keys; dotpull decrypts them back into ~/.ssh/<name> with owner-only
# permissions, backing up any existing local key first. Public keys are not
# stored (they derive from the private key); plaintext private keys never enter
# the chezmoi tree and are never printed.
const CORE = path self ./core.nu
const VAULT = path self ./vault.nu
const SAFETY = path self ./safety.nu
const CONSOLE = path self ./console.nu
use $CORE [nu-home error-message try-machine-context encrypted-sync-configured]
use $VAULT [vault-configured load-vault identity-recipient-status]
const PROVIDER = path self ./sync-provider.nu
use $PROVIDER [load-provider provider-id]
const MACHINE_CONFIG = path self ./machine-config.nu
use $MACHINE_CONFIG [read-machine-config write-machine-config]
const TEXT_CASE = path self ./text-case.nu
use $TEXT_CASE [text-lower]
use $SAFETY [state-root checked private-directory private-file disjoint-paths operation-lease release-lease]
const SUBPROCESS = path self ./subprocess.nu
use $SUBPROCESS [run-command]
use $CONSOLE [print-status print-warn print-key-value]

const PRIVATE_MARKER = "PRIVATE KEY-----"

def file-sha256 [file: path] {
    let target = ($file | path expand)
    if not ($target | path exists) { error make {msg: ("Expected file is missing: " + ($target | into string))} }
    if ($target | path type) != "file" { error make {msg: ("Expected a regular file: " + ($target | into string))} }
    open --raw $target | hash sha256
}

# Key basenames may include dots (e.g. "ssh-key.key") but not path separators.
export def ssh-key-name-valid [name: string] {
    $name =~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$'
}

def require-name [name: string] {
    if not (ssh-key-name-valid $name) {
        error make {msg: ("Invalid SSH key name: " + $name + ". Use the key's basename under ~/.ssh (letters, digits, '.', '_', '-'), not a path.")}
    }
}

export def ssh-dir [] { (nu-home) | path join ".ssh" }
export def local-key-path [name: string] { (ssh-dir) | path join $name }

def secrets-dir [root: path] { ($root | path expand) | path join "secrets" "ssh" }
def cipher-path [root: path name: string] { (secrets-dir $root) | path join ($name + ".age") }

# Enrolled key basenames = the published .age files under secrets/ssh.
export def enrolled-keys [root: path] {
    let dir = (secrets-dir $root)
    if not ($dir | path exists) or (($dir | path type) != "dir") { return [] }
    ls $dir
    | where type == "file"
    | get name
    | each {|f| $f | path basename }
    | where {|n| $n | str ends-with ".age" }
    | each {|n| $n | str substring 0..(($n | str length) - 5) }
    | where {|n| ssh-key-name-valid $n }
    | uniq
    | sort
}

def looks-private [file: path] {
    let bytes = (open --raw $file)
    let text = (try { $bytes | into string } catch { "" })
    $text | str contains $PRIVATE_MARKER
}

def recipients [] {
    let list = ((load-vault).recipients? | default [])
    if ($list | is-empty) { error make {msg: "The age vault has no recipients; run `dotvault init` first."} }
    $list
}

# Encrypt one local key into the source. Returns the ciphertext sha256.
def encrypt-key [root: path name: string --expect-plaintext: string = '' --expect-cipher: string = 'UNSPECIFIED' --automatic] {
    let local = if $automatic {plain-auto-path (local-key-path $name)} else {local-key-path $name}
    let dir = (secrets-dir $root)
    private-directory $dir
    let dest = (cipher-path $root $name)
    let temp = (($dest | into string) + ".tmp-" + (random uuid))
    mut args = ["--encrypt" "--output" $temp]
    let targets = if $automatic { recipients | each {|r| $r | str trim } } else { recipients }
    if $automatic and ($targets | sort | uniq | to json --raw | hash sha256) != (auto-policy).recipients_hash {
        error make {msg: 'Age recipients changed during SSH capture. Reapprove the scope before retrying.'}
    }
    for r in $targets { $args = ($args | append ["--recipient" $r]) }
    $args = ($args | append ($local | into string))
    let before = (file-sha256 $local)
    if $expect_plaintext != '' and $before != $expect_plaintext {error make {msg: 'Local SSH key changed after selection; nothing was encrypted.'}}
    try {
        if $automatic { plain-auto-path $local | ignore }
        checked "age" $args "Encrypt SSH key" | ignore
        if $automatic {
            plain-auto-path $local | ignore
            let identity = ((load-vault).identity | path expand)
            let opened = (run-command age ['--decrypt' '--identity' ($identity | into string) $temp] --sensitive --raw-stdout)
            if not $opened.ok or ($opened.stdout | hash sha256) != $before {
                error make {msg: 'The new SSH ciphertext did not pass local verification. Nothing was published for this key.'}
            }
        }
        if (file-sha256 $local) != $before { error make {msg: "SSH key changed during encryption; capture was not committed."} }
        let observed_cipher = if ($dest | path exists) {file-sha256 $dest} else {''}
        if $expect_cipher != 'UNSPECIFIED' and $observed_cipher != $expect_cipher {error make {msg: 'Published SSH key changed after selection; nothing was replaced.'}}
        private-file $temp
        if $automatic and $expect_cipher == '' {
            let staged = (file-sha256 $temp)
            mv --no-clobber $temp $dest
            if ($temp | path exists) or (file-sha256 $dest) != $staged {
                error make {msg: 'A same-name SSH ciphertext appeared; automatic enrollment did not replace it.'}
            }
        } else { mv --force $temp $dest }
    } catch {|err|
        if ($temp | path exists) { rm --force $temp }
        error make {msg: (error-message $err "SSH key encryption failed.")}
    }
    file-sha256 $dest
}

# --- sync state (machine-local, not published) ---
def ssh-state-path [] { (state-root) | path join "ssh-key-sync-state.nuon" }
def read-ssh-state [] { if ((ssh-state-path) | path exists) { (open (ssh-state-path)).keys? | default {} } else { {} } }
def write-ssh-state [keys: record] {
    let file = (ssh-state-path)
    {schema_version: 1 keys: $keys} | to nuon | save --force $file
    private-file $file
}

# Compare authenticated plaintext in memory. raw stdout bypasses diagnostic
# decoding (including BOM stripping); private-key bytes never leave this module.
def published-key-hash [root: path name: string] {
    if not (vault-configured) or (which age | is-empty) {return null}
    let identity = ((load-vault).identity | path expand)
    if not ($identity | path exists) {return null}
    let result = (run-command age ['--decrypt' '--identity' ($identity | into string) (cipher-path $root $name)] --sensitive --raw-stdout)
    if not $result.ok {return null}
    $result.stdout | hash sha256
}

export def classify-ssh-key [root: path name: string state: record] {
    require-name $name
    let local = (local-key-path $name)
    let cipher = (cipher-path $root $name)
    let enrolled = ($cipher | path exists)
    if not ($local | path exists) {return {name: $name status: 'missing-locally'}}
    if ($local | path type) != 'file' or not (looks-private $local) {return {name: $name status: 'not-private'}}
    let p = (file-sha256 $local)
    if not $enrolled {return {name: $name status: 'not-enrolled' plaintext_sha256: $p ciphertext_sha256: ''}}
    let c = (file-sha256 $cipher)
    let k = ($state | get --optional $name)
    let base = {name: $name plaintext_sha256: $p ciphertext_sha256: $c}
    if $k != null and ($k.ciphertext_sha256? | default '') == $c {
        return ($base | merge {status: (if ($k.plaintext_sha256? | default '') == $p {'unchanged'} else {'local-rotated'})})
    }
    let remote = (published-key-hash $root $name)
    let status = if $remote == $p {'same-content'} else if $remote == null {'unverifiable'} else if $k == null {'collision'} else if $k.plaintext_sha256 == $p {'remote-newer'} else {'both-changed'}
    $base | merge {status: $status}
}

def require-ready [root: path] {
    disjoint-paths (state-root) $root
    if not (vault-configured) {error make {msg: 'Enrolled SSH keys require the matching age vault before capture.'}}
    if (which age | is-empty) {error make {msg: 'age is required to authenticate SSH key changes.'}}
}

def backup-published [root: path rows: list] {
    let existing = ($rows | where {|r| $r.ciphertext_sha256 != '' and $r.status not-in ['unchanged' 'same-content'] })
    if ($existing | is-empty) {return null}
    let dir = ((state-root) | path join 'ssh-publish-backups' (random uuid))
    private-directory $dir
    for row in $existing {
        let source = (cipher-path $root $row.name)
        let backup = ($dir | path join ($row.name + '.age'))
        cp $source $backup
        private-file $backup
        if (file-sha256 $backup) != $row.ciphertext_sha256 or (file-sha256 $source) != $row.ciphertext_sha256 {error make {msg: 'SSH ciphertext backup verification failed; no replacement started.'}}
    }
    $dir
}

def publish-plans [root: path rows: list] {
    let previous = (read-ssh-state)
    let backup = (backup-published $root $rows)
    mut state = $previous
    mut changed = []
    let result = (try {
        for row in $rows {
            let hash = if $row.status in ['unchanged' 'same-content'] {$row.ciphertext_sha256} else {
                let committed = (encrypt-key $root $row.name --expect-plaintext $row.plaintext_sha256 --expect-cipher $row.ciphertext_sha256 --automatic=($row.automatic? | default false))
                $changed = ($changed | append ($row | merge {committed_cipher: $committed}))
                $committed
            }
            $state = ($state | upsert $row.name {plaintext_sha256: $row.plaintext_sha256 ciphertext_sha256: $hash})
        }
        write-ssh-state $state
        null
    } catch {|err| $err })
    if $result != null {
        for row in $changed {
            let dest = (cipher-path $root $row.name)
            if not ($dest | path exists) or (file-sha256 $dest) != $row.committed_cipher {error make {msg: 'Published ciphertext changed during rollback; a newer file was preserved. Inspect the encrypted backup.'}}
            if $row.ciphertext_sha256 == '' {
                if ($dest | path exists) {rm --force $dest}
            } else if $backup != null {cp --force ($backup | path join ($row.name + '.age')) $dest}
        }
        write-ssh-state $previous
        error make {msg: (error-message $result 'SSH enrollment failed; inspect the retained ciphertext backup before retrying.')}
    }
    if $backup != null {print-key-value '  previous encrypted keys backup' ($backup | into string)}
}

export def ssh-key-add-selected [root: path names: list<string> --overwrite --dry-run] {
    if ($names | is-empty) {return}
    require-ready $root
    let state = (read-ssh-state)
    let rows = ($names | uniq | each {|n| classify-ssh-key $root $n $state })
    if ($rows | any {|r| $r.status in ['missing-locally' 'not-private'] }) {error make {msg: 'Selection contains a missing or invalid private key. Nothing was enrolled.'}}
    let collisions = ($rows | where status in ['remote-newer' 'collision' 'both-changed' 'unverifiable'])
    if not $overwrite and not ($collisions | is-empty) {error make {msg: ('SSH key choice required: ' + ($collisions.name | str join ', ') + '. Keep the published keys with dotpull, or add only the chosen names with --overwrite (encrypted backup retained).')}}
    if $dry_run {print ($rows | select name status); return}
    publish-plans $root $rows
    print-status 'ok' 'ssh-key' ('Selected ' + ($rows | length | into string) + ' key(s); unselected keys were not enrolled. Run dotpush to publish.')
}

def enroll-one [root: path name: string] {ssh-key-add-selected $root [$name]}

# Automatic discovery is scoped, machine-local, and off on existing installs.
# It never enrolls or writes from a fingerprint/preview call.
def auto-policy [] {
    let ctx = (try-machine-context)
    let policy = ($ctx.local?.ssh_auto_scope? | default null)
    if $policy == null { return null }
    if not (($policy | describe) | str starts-with 'record') or $policy.version? != 1 or ($policy.root? | default '') == '' or ($policy.provider? | default '') == '' or ($policy.recipients_hash? | default '') == '' {
        error make {msg: 'Invalid machine-local SSH scope policy; disable and approve the scope again.'}
    }
    $policy
}

def auto-exclusions [] {
    (try-machine-context).local?.ssh_auto_excluded? | default [] | each {|n| $n | text-lower } | uniq
}

# Shared enrollment is unchanged; an explicit local exclusion opts this device
# out of capture, restore and component decisions for the name.
export def ssh-excluded-components [] {
    auto-exclusions | each {|n| 'ssh:' + $n }
}

def synchronized-keys [root: path] {
    let excluded = (auto-exclusions)
    enrolled-keys $root | where {|n| ($n | text-lower) not-in $excluded }
}

def write-ssh-exclusion [name: string exclude: bool] {
    require-name $name
    let ctx = (read-machine-config)
    let local = ($ctx.local? | default {})
    let key = ($name | text-lower)
    let old = (auto-exclusions)
    let next = if $exclude { $old | append $key | uniq } else { $old | where {|n| $n != $key } }
    write-machine-config ($ctx | upsert local ($local | upsert ssh_auto_excluded $next)) | ignore
}

export def set-ssh-exclusion [name: string exclude: bool] {
    let lease = (operation-lease)
    let outcome = (try { write-ssh-exclusion $name $exclude; null } catch {|err| $err })
    release-lease $lease
    if $outcome != null { error make {msg: (error-message $outcome 'Could not change the local SSH exclusion.')} }
    ssh-auto-summary
}

def auto-name [name: string] {
    (ssh-key-name-valid $name) and not ($name =~ '(?i)(\.pub|\.ppk|\.bak|\.old|\.)$') and not ($name =~ '(?i)\.(initial-setup-ssh|ssh-recover|tmp)([-_.]|$)') and not ($name =~ '(?i)^(config(\.local)?|authorized_keys[^/]*|known_hosts[^/]*|environment|rc|identity\.txt)$') and not ($name =~ '(?i)^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)')
}

def plain-auto-path [target: path] {
    let literal = ($target | path expand --no-symlink)
    if ($target | path type) != 'file' or ($target | path expand) != $literal {
        error make {msg: 'An automatically selected SSH key is no longer a regular in-scope file.'}
    }
    let meta = (ls -l $literal | first)
    if ($meta.type != 'file') or (($meta.num_links? | default 1) != 1) or ($meta.size > 1mib) {
        error make {msg: 'An automatically selected SSH key is linked, oversized, or no longer safe to read.'}
    }
    $literal
}

def approved-key-permissions [file: path] {
    let path = (plain-auto-path $file)
    if $nu.os-info.name != 'windows' {
        let meta = (ls -l $path | first)
        let home_owner = (ls -l --directory (nu-home) | first | get user)
        if $meta.user != $home_owner or not (($meta.mode? | default '') =~ '^r[w-][x-]------$') {
            error make {msg: 'A scoped SSH private key must be owned by this device user and have owner-only permissions.'}
        }
    }
    $path
}

def scan-auto-keys [] {
    let dir = (ssh-dir | path expand --no-symlink)
    let kind = (try { $dir | path type } catch { null })
    if $kind == null { return [] }
    if $kind != 'dir' or ($dir | path expand) != $dir {
        error make {msg: 'SSH auto-discovery requires a real, non-symlink ~/.ssh directory.'}
    }
    let items = (ls -l $dir | where type == 'file')
    let excluded = (auto-exclusions)
    $items | where {|i|
        let name = ($i.name | path basename)
        (auto-name $name) and (($name | text-lower) not-in $excluded) and (($i.num_links? | default 1) == 1) and $i.size <= 1mib
    } | each {|row|
        let name = ($row.name | path basename)
        let path = (plain-auto-path (local-key-path $name))
        let header = (try { open --raw $path | into binary | bytes at 0..<128 | decode utf-8 } catch { '' })
        if ($header =~ '^-----BEGIN (OPENSSH |RSA |DSA |EC |ENCRYPTED )?PRIVATE KEY-----\r?\n') { approved-key-permissions $path | ignore; $name } else { null }
    } | compact | sort
}

def approved-auto-names [] {
    let policy = (auto-policy)
    if $policy == null { return [] }
    let config = (load-provider)
    if $config.kind != 'directory' or (provider-id $config) != $policy.provider or (ssh-dir | path expand --no-symlink) != $policy.root {
        error make {msg: 'The SSH root or shared provider changed after approval. Reapprove using dotctl config ssh.'}
    }
    scan-auto-keys
}

def checked-auto-vault [] {
    let result = (identity-recipient-status)
    if $result.status != 'match' {
        error make {msg: 'SSH automatic enrollment needs an age identity matching the configured vault recipients. No SSH key was published.'}
    }
    $result.recipients | sort | uniq | to json --raw | hash sha256
}

export def ssh-auto-summary [--preview] {
    let enabled = ((auto-policy) != null)
    let summary = {enabled: $enabled scope: '~/.ssh top-level supported private keys' locally_excluded: (auto-exclusions | length) follows_symlinks: false automatic_overwrite: false}
    if $preview { $summary | insert eligible_count (scan-auto-keys | length) } else { $summary }
}

export def set-ssh-auto [enable: bool] {
    let lease = (operation-lease)
    let result = (try {
        let ctx = (read-machine-config)
        let local = ($ctx.local? | default {})
        let updated = if $enable {
            if (encrypted-sync-configured) { error make {msg: 'This option is for selective encryption with the shared directory, not whole-payload mode.'} }
            let config = (load-provider)
            if $config.kind != 'directory' { error make {msg: 'SSH auto-discovery is supported only with the directory provider.'} }
            # Check directory metadata only; approval itself never opens local key files.
            let root = (ssh-dir | path expand --no-symlink)
            let kind = (try { $root | path type } catch { null })
            if $kind != null and ($kind != 'dir' or ($root | path expand) != $root) { error make {msg: 'Approve only a real, non-symlink ~/.ssh directory.'} }
            let recipient_binding = (checked-auto-vault)
            $local | upsert ssh_auto_scope {version: 1 root: $root provider: (provider-id $config) recipients_hash: $recipient_binding}
        } else { $local | reject --optional ssh_auto_scope }
        write-machine-config ($ctx | upsert local $updated) | ignore
        null
    } catch {|err| $err })
    release-lease $lease
    if $result != null { error make {msg: (error-message $result 'Could not update the local SSH scope policy.')} }
    ssh-auto-summary
}

export def ssh-auto-fingerprint-entries [] {
    approved-auto-names | each {|n| 'ssh-auto|' + $n + '|' + (file-sha256 (plain-auto-path (local-key-path $n))) }
}

# Local state plus explicitly approved local candidates defines tracking.
export def ssh-local-components [] {
    let approved = (approved-auto-names)
    let excluded = (auto-exclusions)
    let known = (read-ssh-state | columns | where {|n| (ssh-key-name-valid $n) and (($n | text-lower) not-in $excluded) })
    ($known | append $approved | uniq | sort) | reduce --fold {} {|name, acc|
        let p = if $name in $approved {plain-auto-path (local-key-path $name)} else {local-key-path $name}
        let hash = if ($p | path exists) and ($p | path type) == 'file' {file-sha256 $p} else {'MISSING' | hash sha256}
        $acc | upsert ('ssh:' + $name) $hash
    }
}

export def ssh-key-candidates [root: path] {
    let names = (scan-local-private-keys | append (enrolled-keys $root) | uniq | sort)
    let state = (read-ssh-state)
    $names | each {|name|
        let row = (classify-ssh-key $root $name $state)
        {name: $name status: $row.status enrolled: ($name in (enrolled-keys $root)) public_key: ((local-key-path $name) + '.pub' | path exists)}
    }
}

# Basenames of files in ~/.ssh that are real private keys (contain the private
# marker). Excludes .pub, certs, config, known_hosts, PuTTY .ppk, and any name
# with unsupported characters.
export def scan-local-private-keys [] {
    let dir = (ssh-dir)
    if not ($dir | path exists) or (($dir | path type) != "dir") { return [] }
    ls $dir
    | where type == "file"
    | get name
    | each {|f| $f | path basename }
    | where {|n| (ssh-key-name-valid $n) and not ($n | str ends-with ".pub") }
    | where {|n| looks-private (local-key-path $n) }
    | uniq
    | sort
}

export def ssh-key-add [root: path name: string --overwrite] {
    ssh-key-add-selected $root [$name] --overwrite=$overwrite
}

# Enroll every private key found in ~/.ssh that is not already enrolled.
export def ssh-key-add-all [root: path] {
    if not (vault-configured) { error make {msg: "Enroll SSH keys only after `dotvault init`. Keys are encrypted to the vault recipients."} }
    if (which age | is-empty) { error make {msg: "age is required to encrypt SSH keys."} }
    let found = (scan-local-private-keys)
    if ($found | is-empty) {
        print-status "warn" "ssh-key" ("No private keys found in " + ((ssh-dir) | into string) + " (looked for files containing '" + $PRIVATE_MARKER + "').")
        return
    }
    let existing = (enrolled-keys $root)
    let to_add = ($found | where {|n| $n not-in $existing })
    ssh-key-add-selected $root $to_add
    let already = ($found | where {|n| $n in $existing } | length)
    if ($to_add | is-empty) {
        print-status "ok" "ssh-key" ("All " + ($found | length | into string) + " private key(s) in ~/.ssh were already enrolled; nothing to add.")
    } else {
        print-status "ok" "ssh-key" ("Enrolled " + ($to_add | length | into string) + " key(s): " + ($to_add | str join ", ") + ". Already enrolled: " + ($already | into string) + ". Run dotpush to publish.")
    }
}

export def ssh-key-remove [root: path name: string] {
    require-name $name
    let cipher = (cipher-path $root $name)
    if not ($cipher | path exists) {
        print-status "warn" "ssh-key" ($name + " is not enrolled; nothing changed.")
        return
    }
    # Explicit removal must not be undone by the next local discovery cycle.
    if (auto-policy) != null { write-ssh-exclusion $name true }
    rm --force $cipher
    let state = (read-ssh-state)
    if ($name in ($state | columns)) { write-ssh-state ($state | reject $name) }
    print-status "ok" "ssh-key" ("Removed from sync: " + $name + " (the local key in ~/.ssh was kept). Run dotpush.")
}

export def ssh-key-list [root: path] {
    enrolled-keys $root | each {|name|
        {name: $name encrypted: ((cipher-path $root $name) | path exists) local: ((local-key-path $name) | path exists)}
    }
}

# --- Capture (dotpush) ---

export def assert-auto-ssh-ready [root: path] {
    let automatic = (approved-auto-names)
    if ($automatic | is-empty) { return }
    require-ready $root
    let policy = (auto-policy)
    if (checked-auto-vault) != $policy.recipients_hash {
        error make {msg: 'The age recipients changed after approval. Review the vault and reapprove the SSH scope.'}
    }
    let existing = (enrolled-keys $root)
    let combined = ($existing | append $automatic | uniq)
    if ($combined | each {|n| $n | text-lower } | uniq | length) != ($combined | length) {
        error make {msg: 'SSH scope has a case-insensitive filename collision; no automatic key was published.'}
    }
    let state = (read-ssh-state)
    if ($automatic | any {|n| (classify-ssh-key $root $n $state).status in ['collision' 'remote-newer' 'both-changed' 'unverifiable'] }) {
        error make {msg: 'SSH key choice required: an approved name conflicts with a published key. Use dotctl config ssh --exclude NAME on this device to keep both copies and continue.'}
    }
}

# Avoid letting the legacy chezmoi re-add write an opted-in private key plaintext.
# Managed target inspection is read-only and prints no key content or paths.
export def assert-auto-ssh-not-managed [root: path] {
    let automatic = (approved-auto-names)
    if ($automatic | is-empty) { return }
    let result = (run-command 'chezmoi' ['--source' ($root | into string) '--destination' ((nu-home) | into string) 'managed' '--path-style' 'absolute'] --sensitive)
    if not $result.ok { error make {msg: 'Cannot verify that SSH keys are excluded from plaintext chezmoi targets; sync stopped.'} }
    let targets = ($result.stdout | lines | each {|p| $p | str replace --all (char -i 92) "/" | text-lower })
    let key_paths = ($automatic | each {|n| (local-key-path $n) | path expand --no-symlink | into string | str replace --all (char -i 92) "/" | text-lower })
    if ($key_paths | any {|p| $p in $targets }) { error make {msg: 'An approved private key is also managed as a chezmoi target. Sync stopped before plaintext re-add.'} }
}

export def capture-ssh-keys [root: path] {
    assert-auto-ssh-ready $root
    let automatic = (approved-auto-names)
    let keys = (synchronized-keys $root | append $automatic | uniq | sort)
    if ($keys | is-empty) {return}
    require-ready $root
    let state = (read-ssh-state)
    let rows = ($keys | each {|n| (classify-ssh-key $root $n $state) | insert automatic ($n in $automatic) })
    let collisions = ($rows | where status in ['remote-newer' 'collision' 'both-changed' 'unverifiable'])
    let local_wins = ($env.INITIAL_SETUP_LOCAL_WINS? | default '') == '1'
    if ($collisions | any {|r| $r.automatic }) or (not $local_wins and not ($collisions | is-empty)) {error make {msg: 'SSH key choice required: a published name conflicts with a local key. Automatic capture did not replace it.'}}
    let usable = ($rows | where status not-in ['missing-locally' 'not-private'])
    for row in ($rows | where status in ['missing-locally' 'not-private']) {print-warn ('Keeping published SSH key; local key unavailable: ' + $row.name)}
    publish-plans $root $usable
    let added = ($usable | where {|r| $r.automatic and $r.status == 'not-enrolled' } | length)
    if $added > 0 { print-status 'ok' 'ssh-key' ('Automatically enrolled ' + ($added | into string) + ' approved SSH key(s).') }
}

# --- Restore (dotpull): prepare / commit / discard ---

def ssh-backups-root [] { (state-root) | path join "ssh-restore-backups" }

export def discard-prepared-ssh [prepared: record] {
    if ($prepared.status? | default "") != "prepared" { return }
    let stage = ($prepared.stage_root? | default "" | str trim)
    if ($stage | is-empty) { return }
    let path = ($stage | path expand)
    if ($path | path exists) {
        try { rm --recursive --force $path } catch {
            print-warn ("Restricted prepared SSH plaintext remains at: " + ($path | into string))
        }
    }
}

export def prepare-ssh-restore [root: path --discard-local] {
    let keys = (synchronized-keys $root)
    if ($keys | is-empty) { return {status: 'disabled' keys: []} }
    if not (vault-configured) {
        error make {msg: "The pulled source enrolls SSH keys, but this machine has no age vault identity. Restore the matching offline identity, then retry dotpull. No live configuration was changed."}
    }
    let config = (load-vault)
    let identity = ($config.identity | path expand)
    if not ($identity | path exists) or (($identity | path type) != "file") {
        error make {msg: "The age identity for SSH key restore is missing. Recover it from your offline backup, then retry dotpull."}
    }
    if (which age | is-empty) { error make {msg: "age is required to restore SSH keys before dotpull can change local files."} }

    let state = (read-ssh-state)
    let stage_root = ((state-root) | path join "ssh-pull-staging" (random uuid))
    private-directory $stage_root --strict
    mut items = []
    let prepared = (try {
        for name in $keys {
            let cipher = (cipher-path $root $name)
            if ($cipher | path type) != "file" { error make {msg: ("Pulled SSH ciphertext is not a regular file: " + $name)} }
            let cipher_hash = (file-sha256 $cipher)
            let dest = (local-key-path $name)
            let local_hash = if ($dest | path exists) and (($dest | path type) == "file") { file-sha256 $dest } else { "" }
            let known = ($state | get --optional $name)
            if not $discard_local and not ($local_hash | is-empty) and $known != null and ($known.ciphertext_sha256? | default "") == $cipher_hash {
                continue
            }
            if not $discard_local and $known != null and $local_hash != '' and $local_hash != ($known.plaintext_sha256? | default '') and $cipher_hash != ($known.ciphertext_sha256? | default '') {
                error make {msg: 'Both local and incoming SSH keys changed. Choose dotpush --local-wins or dotpull --discard-local explicitly.'}
            }
            let plaintext = ($stage_root | path join $name)
            checked "age" ["--decrypt" "--identity" ($identity | into string) "--output" $plaintext $cipher] ("Decrypt SSH key " + $name) | ignore
            private-file $plaintext --strict
            if not (looks-private $plaintext) {error make {msg: 'The authenticated SSH payload is not a private-key file.'}}
            if not $discard_local and $known == null and $local_hash != '' and $local_hash != (file-sha256 $plaintext) {error make {msg: ('SSH key choice required: a different unregistered local key already exists: ' + $name + '. Use dotpull --discard-local only to explicitly choose the incoming key with backup.')}}
            if (file-sha256 $cipher) != $cipher_hash { error make {msg: ("Pulled SSH ciphertext changed while decrypting: " + $name)} }
            $items = ($items | append {
                name: $name
                plaintext: ($plaintext | into string)
                destination: ($dest | into string)
                previous_sha256: $local_hash
                plaintext_sha256: (file-sha256 $plaintext)
                ciphertext_sha256: $cipher_hash
            })
        }
        {status: (if ($items | is-empty) { "current" } else { "prepared" }) stage_root: ($stage_root | into string) keys: $keys items: $items}
    } catch {|err|
        if ($stage_root | path exists) { try { rm --recursive --force $stage_root } catch { } }
        error make {msg: (error-message $err "Incoming SSH key authentication failed before local apply. No live configuration was changed.")}
    })
    if ($prepared.status == 'current') {rm --recursive --force $stage_root; return {status: 'current' keys: $keys}}
    print-status "ok" "ssh-key" (($items | length | into string) + " SSH key(s) authenticated; local apply may proceed.")
    $prepared
}

def backup-existing-key [name: string destination: path] {
    let pub = (($destination | into string) + '.pub')
    if not ($destination | path exists) and not ($pub | path exists) {return null}
    let root = ((ssh-backups-root) | path join (random uuid))
    private-directory $root --strict
    for source in [$destination $pub] {
        if not ($source | path exists) {continue}
        if ($source | path type) != 'file' {error make {msg: 'SSH key or public-key destination is not a regular file.'}}
        let target = ($root | path join ($source | path basename))
        cp $source $target
        private-file $target --strict
        if (file-sha256 $source) != (file-sha256 $target) {error make {msg: 'SSH key backup verification failed; nothing was restored.'}}
    }
    $root
}

# Paths are checked optimistically. The caller serializes cooperating writers
# with operation.lock; this is not a cross-machine/filesystem compare-and-swap.
def optional-file-hash [file: path] {
    if not ($file | path exists) {return ''}
    file-sha256 $file
}

def restore-owned-path [target: path before: string installed: string backup: any] {
    let current = (optional-file-hash $target)
    if $current == $before {return}
    if $current != $installed {error make {msg: 'A concurrent change was preserved during SSH rollback; use the retained recovery backup.'}}
    if $before == '' {
        if ($target | path exists) {rm --force $target}
        return
    }
    let transaction = (($target | into string) + '.ssh-recover-' + (random uuid))
    let result = (try {
        cp $backup $transaction
        private-file $transaction --strict
        if (file-sha256 $transaction) != $before {error make {msg: 'SSH recovery copy failed verification.'}}
        if (optional-file-hash $target) != $installed {error make {msg: 'A concurrent SSH change appeared during recovery.'}}
        mv --force $transaction $target
        null
    } catch {|err| $err })
    if ($transaction | path exists) {rm --force $transaction}
    if $result != null {error make {msg: (error-message $result 'SSH rollback requires manual recovery.')}}
}

export def commit-prepared-ssh [prepared: record] {
    let previous = (read-ssh-state)
    if ($prepared.status? | default '') != 'prepared' {
        if $prepared.keys? != null and not ($previous | is-empty) {
            let retained = ($prepared.keys | reduce --fold {} {|name, acc| let old = ($previous | get --optional $name); if $old == null {$acc} else {$acc | upsert $name $old} })
            write-ssh-state $retained
        }
        return null
    }
    mut journal = []
    mut applied = []
    mut state = $previous
    mut restored = []
    # Prepare every key/public-half and verify every backup before replacing any.
    let result = (try {
        for item in $prepared.items {
            let plaintext = ($item.plaintext | path expand)
            if (file-sha256 $plaintext) != $item.plaintext_sha256 {error make {msg: 'Prepared SSH key changed before commit.'}}
            let dest = ($item.destination | path expand)
            if (optional-file-hash $dest) != $item.previous_sha256 {error make {msg: 'Local SSH key changed after preparation; batch was not started.'}}
            private-directory ($dest | path dirname) --strict
            let tx = (($dest | into string) + '.initial-setup-ssh-' + (random uuid))
            # Register cleanup paths before creation, including partial-copy failures.
            let pubtx = ($tx + '.pub')
            $journal = ($journal | append {item: $item tx: $tx pubtx: $pubtx recovery: null before_pub: '' new_pub: ''})
            cp $plaintext $tx
            private-file $tx --strict
            let generated = (run-command ssh-keygen ['-y' '-P' '' '-f' $tx] --sensitive --raw-stdout)
            if $generated.ok {($generated.stdout | into string | str trim | $in + (char nl)) | save $pubtx}
            let recovery = (backup-existing-key $item.name $dest)
            let pub = (($dest | into string) + '.pub')
            let before_pub = (optional-file-hash $pub)
            if (optional-file-hash $dest) != $item.previous_sha256 {error make {msg: 'SSH key changed while backing up; batch was not started.'}}
            if $before_pub != '' and (file-sha256 ($recovery | path join ($item.name + '.pub'))) != $before_pub {error make {msg: 'SSH public half changed while backing up; batch was not started.'}}
            let row = {item: $item tx: $tx pubtx: $pubtx recovery: $recovery before_pub: $before_pub new_pub: (optional-file-hash $pubtx)}
            $journal = ($journal | drop | append $row)
        }
        let ready = $journal
        for row in $ready {
            let item = $row.item
            let dest = ($item.destination | path expand)
            let pub = (($dest | into string) + '.pub')
            if (optional-file-hash $dest) != $item.previous_sha256 or (optional-file-hash $pub) != $row.before_pub {error make {msg: 'A local SSH pair changed before replacement; batch recovery is required.'}}
            $applied = ($applied | append $row)
            if $item.previous_sha256 != $item.plaintext_sha256 {mv --force $row.tx $dest}
            # The same-directory transaction was protected before rename. No
            # permission weakening or fallible post-rename ACL reapplication.
            if ($env.INITIAL_SETUP_TEST_MODE? | default '') == '1' and ($env.INITIAL_SETUP_SSH_FAIL_AFTER_KEY? | default '') == $item.name {error make {msg: 'Injected SSH commit failure.'}}
            if $row.new_pub != '' {mv --force $row.pubtx $pub} else if $row.before_pub != '' and $item.previous_sha256 != $item.plaintext_sha256 {rm --force $pub}
            if (file-sha256 $dest) != $item.plaintext_sha256 {error make {msg: 'Committed SSH key failed content verification.'}}
            $state = ($state | upsert $item.name {plaintext_sha256: $item.plaintext_sha256 ciphertext_sha256: $item.ciphertext_sha256})
            $restored = ($restored | append {name: $item.name recovery: $row.recovery})
        }
        let completed = $state
        let selected = ($prepared.keys | reduce --fold {} {|name, acc| let old = ($completed | get --optional $name); if $old == null {$acc} else {$acc | upsert $name $old} })
        write-ssh-state $selected
        null
    } catch {|err| $err })
    mut recovery_failed = false
    if $result != null {
        let committed = ($applied | reverse)
        for row in $committed {
            let dest = $row.item.destination
            let backup_key = if $row.recovery == null {null} else {$row.recovery | path join $row.item.name}
            let backup_pub = if $row.recovery == null {null} else {$row.recovery | path join ($row.item.name + '.pub')}
            let key_error = (try {restore-owned-path $dest $row.item.previous_sha256 $row.item.plaintext_sha256 $backup_key; false} catch {true})
            let pub_error = (try {restore-owned-path (($dest | into string) + '.pub') $row.before_pub $row.new_pub $backup_pub; false} catch {true})
            if $key_error or $pub_error {$recovery_failed = true}
        }
        if not $recovery_failed {write-ssh-state $previous}
    }
    for row in $journal {
        for path in [$row.tx $row.pubtx] {if ($path | path exists) {rm --force $path}}
    }
    discard-prepared-ssh $prepared
    if $result != null {
        if $recovery_failed {error make {msg: 'SSH batch stopped; concurrent changes or a recovery failure were preserved. Inspect ssh-restore-backups before retrying.'}}
        error make {msg: (error-message $result 'SSH batch failed; all committed private/public pairs were restored.')}
    }
    for row in $journal {
        print-status 'ok' 'ssh-key' ('Restored SSH key: ' + $row.item.name)
        if $row.new_pub == '' {
            if $row.item.previous_sha256 == $row.item.plaintext_sha256 {print-warn 'Public-key generation was unavailable; the existing public half was preserved because the private key is unchanged.'} else {print-warn 'Public-key generation needs manual verification; an old public half was retained in the recovery backup, not used with a different key.'}
        }
    }
    {changed: (not ($restored | is-empty)) restored: $restored}
}

# --- Read-only verification for dotctl verify ---

export def ssh-keys-verify [root: path] {
    let keys = (synchronized-keys $root)
    if ($keys | is-empty) {return {status: 'none' keys: []}}
    if not (vault-configured) {return {status: 'no-vault' keys: $keys}}
    let rows = ($keys | each {|name|
        let local = (local-key-path $name)
        let status = if not ($local | path exists) {'missing-locally'} else {
            let hash = (published-key-hash $root $name)
            if $hash == null {'decrypt-failed'} else if $hash == (file-sha256 $local) {'match'} else {'differ'}
        }
        {name: $name status: $status}
    })
    {status: (if ($rows | all {|r| $r.status == 'match'}) {'match'} else {'differ'}) keys: $rows}
}
