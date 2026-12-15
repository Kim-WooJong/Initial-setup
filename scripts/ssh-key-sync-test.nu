#!/usr/bin/env nu
# Age-encrypted SSH key sync: enroll + capture on machine A, restore on a fresh
# machine B sharing the same identity + private source. Requires age/age-keygen;
# skips cleanly otherwise. No real cloud, no user HOME, synthetic keys only.
const ROOT = path self ..
const SSH = path self ./modules/ssh-key-sync.nu
const PROVIDER = path self ./modules/sync-provider.nu
use $PROVIDER [audit-export workspace-manifest load-provider provider-head record-provider-state]
use $SSH [ssh-key-add ssh-key-add-all scan-local-private-keys ssh-key-list enrolled-keys capture-ssh-keys prepare-ssh-restore commit-prepared-ssh ssh-keys-verify ssh-key-add-selected ssh-key-candidates ssh-local-components classify-ssh-key]

def check [ok: bool message: string] {
    if not $ok { error make {msg: ("[ssh-key-sync-test] " + $message)} }
    print ("[pass] " + $message)
}

# Minimal vault + machine config for a given HOME, reusing one shared identity.
def setup-machine [home: path identity: path recipient: string data_root: path] {
    let state = ($home | path join ".config" "dotfiles")
    mkdir $state ($state | path join "age")
    cp $identity ($state | path join "age" "identity.txt")
    {schema_version: 5 tools_root: ($ROOT | into string) data_root: ($data_root | into string) machine: {name: ($home | path basename)}} | to nuon | save --force ($state | path join "config.nuon")
    {schema_version: 2 identity: (($state | path join "age" "identity.txt") | into string) recipients: [$recipient] entries: []} | to nuon | save --force ($state | path join "vault.nuon")
}

def env-for [home: path] {
    {INITIAL_SETUP_TEST_MODE: "1" INITIAL_SETUP_HOME_OVERRIDE: ($home | into string) HOME: ($home | into string) USERPROFILE: ($home | into string)}
}

def tests [base: path] {
    let data_root = ($base | path join "private")
    let home_a = ($base | path join "A")
    let home_b = ($base | path join "B")
    mkdir $data_root
    let identity = ($base | path join "identity.txt")
    ^age-keygen -o $identity err> ($base | path join "k.log")
    let recipient = (^age-keygen -y $identity | str trim)

    setup-machine $home_a $identity $recipient $data_root
    mkdir ($home_a | path join ".ssh")
    let key_a = ($home_a | path join ".ssh" "id_test")
    "-----BEGIN OPENSSH PRIVATE KEY-----\nFIXTURE-A-NOT-A-REAL-KEY\n-----END OPENSSH PRIVATE KEY-----\n" | save $key_a
    "ssh-ed25519 AAAAFIXTUREpub test\n" | save ($key_a + ".pub")

    # Enroll on A.
    with-env (env-for $home_a) { ssh-key-add $data_root "id_test" }
    check ((enrolled-keys $data_root) == ["id_test"]) "Key is enrolled (published .age)"
    let cipher = ($data_root | path join "secrets" "ssh" "id_test.age")
    check ($cipher | path exists) "Encrypted key published to the private source"
    check (((open --raw $cipher | into binary | bytes at 0..<21 | decode utf-8) == "age-encryption.org/v1")) "Published file is an age ciphertext, not plaintext"

    # Bulk enrollment: several keys plus noise files in ~/.ssh.
    "-----BEGIN OPENSSH PRIVATE KEY-----\nFIXTURE-K2\n-----END OPENSSH PRIVATE KEY-----\n" | save ($home_a | path join ".ssh" "id_second")
    "-----BEGIN OPENSSH PRIVATE KEY-----\nFIXTURE-K3\n-----END OPENSSH PRIVATE KEY-----\n" | save ($home_a | path join ".ssh" "work.key")
    "ssh-ed25519 AAAApub\n" | save ($home_a | path join ".ssh" "id_second.pub")
    "Host *\n  AddKeysToAgent yes\n" | save ($home_a | path join ".ssh" "config")
    "fixture known hosts\n" | save ($home_a | path join ".ssh" "known_hosts")
    "PuTTY-User-Key-File-3: ssh-ed25519\nPrivate-Lines: 1\nfixture\n" | save ($home_a | path join ".ssh" "legacy.ppk")
    let scanned = (with-env (env-for $home_a) { scan-local-private-keys })
    check (($scanned | sort) == ["id_second" "id_test" "work.key"]) "Scanner finds only real private keys (skips .pub/config/known_hosts/.ppk)"
    with-env (env-for $home_a) { ssh-key-add-all $data_root }
    check ((enrolled-keys $data_root) == ["id_second" "id_test" "work.key"]) "add-all enrolls every private key, no duplicates"
    check ((($data_root | path join "secrets" "ssh" "work.key.age") | path exists) and (($data_root | path join "secrets" "ssh" "id_second.age") | path exists)) "add-all published all new keys"
    # Idempotent: running again adds nothing.
    with-env (env-for $home_a) { ssh-key-add-all $data_root }
    check (((enrolled-keys $data_root) | length) == 3) "add-all is idempotent"

    # The published secrets/ssh/<name>.age layout must pass the dotpush audit
    # (this is the exact gate that previously rejected the SSH payload).
    "home" | save ($data_root | path join ".chezmoiroot")
    mkdir ($data_root | path join "home")
    audit-export $data_root
    check (((workspace-manifest $data_root) | get path | where {|p| $p | str starts-with "secrets/ssh/" } | sort) == ["secrets/ssh/id_second.age" "secrets/ssh/id_test.age" "secrets/ssh/work.key.age"]) "Enrolled keys appear in the publish manifest under secrets/ssh"
    # A cloud conflict copy next to the keys must not break the audit.
    "{}" | save ($data_root | path join "secrets" "ssh" "id_test (# Edit conflict 2026-10-06 z #).age")
    audit-export $data_root
    check (((workspace-manifest $data_root) | get path | where {|p| $p | str contains "# Edit conflict" } | is-empty)) "A conflict copy under secrets/ssh is ignored by the publish audit"
    rm ($data_root | path join "secrets" "ssh" "id_test (# Edit conflict 2026-10-06 z #).age")

    # Capture is idempotent when unchanged.
    # Capture is idempotent when unchanged.
    let before = (open --raw $cipher | hash sha256)
    with-env (env-for $home_a) { capture-ssh-keys $data_root }
    check ((open --raw $cipher | hash sha256) == $before) "Unchanged key is not re-encrypted"

    # A real change re-encrypts.
    "-----BEGIN OPENSSH PRIVATE KEY-----\nFIXTURE-A-EDITED\n-----END OPENSSH PRIVATE KEY-----\n" | save --force $key_a
    with-env (env-for $home_a) { capture-ssh-keys $data_root }
    check ((open --raw $cipher | hash sha256) != $before) "Edited key is re-encrypted"

    # Fresh machine B restores the key.
    setup-machine $home_b $identity $recipient $data_root
    mkdir ($home_b | path join ".ssh")
    let key_b = ($home_b | path join ".ssh" "id_test")
    with-env (env-for $home_b) {
        let plan = (prepare-ssh-restore $data_root)
        check ($plan.status == "prepared") "B prepares the restore"
        commit-prepared-ssh $plan | ignore
    }
    check ($key_b | path exists) "B restored the private key"
    check ((open --raw $key_b) == (open --raw $key_a)) "Restored key content matches A"
    let mode = (ls -l $key_b | get 0.mode | into string)
    check ($mode | str ends-with "------") "Restored private key is owner-only"

    # Second pull is a no-op.
    with-env (env-for $home_b) {
        let plan2 = (prepare-ssh-restore $data_root)
        check ($plan2.status == "current") "Repeated pull restores nothing (unchanged)"
    }
    with-env (env-for $home_b) {
        let v = (ssh-keys-verify $data_root)
        check ($v.status == "match") "verify reports match on B"
    }

    # Local divergence on B is detected and backed up on next restore.
    "-----BEGIN OPENSSH PRIVATE KEY-----\nB-LOCAL-DIVERGED\n-----END OPENSSH PRIVATE KEY-----\n" | save --force $key_b
    with-env (env-for $home_b) {
        let v = (ssh-keys-verify $data_root)
        check ($v.status == "differ") "verify detects a diverged local key"
    }
    # A new published version (edit A again, capture) should restore onto B with a backup.
    "-----BEGIN OPENSSH PRIVATE KEY-----\nFIXTURE-A-V3\n-----END OPENSSH PRIVATE KEY-----\n" | save --force $key_a
    with-env (env-for $home_a) { capture-ssh-keys $data_root }
    with-env (env-for $home_b) {
        let blocked = (try {prepare-ssh-restore $data_root | ignore; false} catch {true})
        check $blocked 'Independent local and incoming rotations require explicit choice'
        let plan3 = (prepare-ssh-restore $data_root --discard-local)
        check ($plan3.status == "prepared") "B restores the newer published key"
        let committed = (commit-prepared-ssh $plan3)
        check (($committed.restored | first | get recovery) != null) "Existing local key was backed up before overwrite"
    }
    check ((open --raw $key_b) == (open --raw $key_a)) "B now matches the newest published key"

    # No-vault machine refuses restore (fail closed).
    let home_c = ($base | path join "C")
    mkdir ($home_c | path join ".config" "dotfiles")
    {schema_version: 5 tools_root: "/tmp/x" data_root: ($data_root | into string)} | to nuon | save ($home_c | path join ".config" "dotfiles" "config.nuon")
    let refused = (with-env (env-for $home_c) { try { prepare-ssh-restore $data_root | ignore; false } catch { true } })
    check $refused "A machine without the vault refuses SSH restore (fail closed)"
}

def selection-tests [base: path] {
    let root = ($base | path join selected-private)
    let a = ($base | path join SA)
    let b = ($base | path join SB)
    let c = ($base | path join SC)
    let identity = ($base | path join identity.txt)
    let recipient = (^age-keygen -y $identity | str trim)
    mkdir $root
    for h in [$a $b $c] {setup-machine $h $identity $recipient $root; mkdir ($h | path join '.ssh')}
    let ka = ($a | path join '.ssh' id_dup)
    let kb = ($b | path join '.ssh' id_dup)
    "-----BEGIN OPENSSH PRIVATE KEY-----
A-FIXTURE
-----END OPENSSH PRIVATE KEY-----
" | save $ka
    "-----BEGIN OPENSSH PRIVATE KEY-----
B-FIXTURE
-----END OPENSSH PRIVATE KEY-----
" | save $kb
    with-env (env-for $a) {ssh-key-add $root id_dup}
    let cipher = ($root | path join secrets ssh id_dup.age)
    let original = (open --raw $cipher | hash sha256)
    let refused = (with-env (env-for $b) {try {capture-ssh-keys $root; false} catch {true}})
    check ($refused and (open --raw $cipher | hash sha256) == $original) 'First capture cannot replace another PCs same-name key'
    check ((with-env (env-for $b) {classify-ssh-key $root id_dup {}}).status == 'collision') 'Same-name different key is a collision, not a rotation'
    "-----BEGIN OPENSSH PRIVATE KEY-----
NEW-SELECTED
-----END OPENSSH PRIVATE KEY-----
" | save ($b | path join '.ssh' new_selected)
    let batch = (with-env (env-for $b) {try {ssh-key-add-selected $root [new_selected id_dup]; false} catch {true}})
    check ($batch and not ($root | path join secrets ssh new_selected.age | path exists)) 'One conflicting name rejects the entire selection before writing'
    with-env (env-for $b) {ssh-key-add-selected $root [new_selected] --dry-run}
    check (not ($root | path join secrets ssh new_selected.age | path exists)) 'Selection preview writes no ciphertext'
    with-env (env-for $b) {ssh-key-add-selected $root [id_dup] --overwrite}
    let backups = (glob ($b | path join '.config' dotfiles ssh-publish-backups '*' id_dup.age | into glob))
    check (($backups | length) == 1 and (open --raw ($backups | first) | hash sha256) == $original) 'Explicit overwrite retains the exact replaced ciphertext'
    check (not ($root | path join secrets ssh new_selected.age | path exists)) 'Unselected candidate was not enrolled'
    let current = (open --raw $cipher | hash sha256)
    let stale = (with-env (env-for $a) {try {capture-ssh-keys $root; false} catch {true}})
    check ($stale and (open --raw $cipher | hash sha256) == $current) 'Stale peer capture cannot undo the newer published key'
    with-env (env-for $a) {commit-prepared-ssh (prepare-ssh-restore $root) | ignore}
    check ((open --raw $ka) == (open --raw $kb)) 'Peer receives the intentionally replaced key'
    cp $kb ($c | path join '.ssh' id_dup)
    with-env (env-for $c) {capture-ssh-keys $root}
    check ((open --raw $cipher | hash sha256) == $current) 'Fresh peer adopts identical bytes without re-encryption'
    check ((with-env (env-for $c) {ssh-keys-verify $root}).status == 'match') 'Memory comparison preserves CRLF private-key bytes'
    let fp = (with-env (env-for $b) {ssh-local-components})
    "-----BEGIN OPENSSH PRIVATE KEY-----
REGISTERED-ROTATION
-----END OPENSSH PRIVATE KEY-----
" | save --force $kb
    let fp2 = (with-env (env-for $b) {ssh-local-components})
    check ($fp != $fp2) 'Registered rotation changes local components'
    "-----BEGIN OPENSSH PRIVATE KEY-----
LOCAL-ONLY
-----END OPENSSH PRIVATE KEY-----
" | save ($b | path join '.ssh' never_selected)
    check ((with-env (env-for $b) {ssh-local-components}) == $fp2) 'Unregistered key does not change synchronized components'
    with-env (env-for $b) {capture-ssh-keys $root}
    check ((open --raw $cipher | hash sha256) != $current) 'Ordinary registered key rotation is still allowed'
    let candidates = (with-env (env-for $b) {ssh-key-candidates $root})
    check (($candidates | where name == never_selected | first).status == 'not-enrolled') 'Candidates include unregistered names without enrolling them'
    check ($candidates | all {|row| ($row | columns) == [name status enrolled public_key]}) 'Candidate output exposes no private content or digests'
    ((char --unicode feff) + '-----BEGIN OPENSSH PRIVATE KEY-----' + (char nl) + 'BOM-FIXTURE' + (char nl) + '-----END OPENSSH PRIVATE KEY-----') | save ($b | path join '.ssh' bom_key)
    with-env (env-for $b) {ssh-key-add $root bom_key}
    check ((with-env (env-for $b) {ssh-keys-verify $root}).status == 'match') 'Exact secret comparison preserves a UTF-8 BOM instead of diagnostic normalization'
    let fresh = ($base | path join FreshCollision)
    setup-machine $fresh $identity $recipient $root
    mkdir ($fresh | path join '.ssh')
    "-----BEGIN OPENSSH PRIVATE KEY-----
UNREGISTERED-FRESH-KEY
-----END OPENSSH PRIVATE KEY-----
" | save ($fresh | path join '.ssh' id_dup)
    let blocked_pull = (with-env (env-for $fresh) {try {prepare-ssh-restore $root | ignore; false} catch {true}})
    check $blocked_pull 'Fresh receiver with a different unregistered same-name key requires an explicit incoming choice'
    check ((open --raw ($fresh | path join '.ssh' id_dup)) | str contains UNREGISTERED-FRESH-KEY) 'Refused first pull preserves the unregistered local key'
    with-env (env-for $fresh) {commit-prepared-ssh (prepare-ssh-restore $root --discard-local) | ignore}
    check ((with-env (env-for $fresh) {ssh-keys-verify $root}).status == 'match') 'Explicit incoming choice restores and backs up a fresh same-name collision'
    let plan = (with-env (env-for $a) {prepare-ssh-restore $root})
    'new concurrent local file' | save --force $ka
    let race = (with-env (env-for $a) {try {commit-prepared-ssh $plan | ignore; false} catch {true}})
    check $race 'A key edited after preparation is never overwritten'
    check ((open --raw $ka) == 'new concurrent local file') 'Concurrent local edit is retained'
}

def cli-call [home: path line: string] {
    let shim = ($home | path join '.config' nushell modules dotfiles.nu)
    with-env (env-for $home) {do {^$nu.current-exe --no-config-file -c ('use ' + ($shim | to nuon) + ' *' + (char nl) + $line)} | complete}
}

def cli-tests [base: path] {
    let root = ($base | path join cli-private)
    let home = ($base | path join CLI)
    let identity = ($base | path join identity.txt)
    let recipient = (^age-keygen -y $identity | str trim)
    setup-machine $home $identity $recipient $root
    mkdir ($home | path join '.ssh') ($root | path join home)
    'home' | save ($root | path join '.chezmoiroot')
    for name in [first_key second_key] {"-----BEGIN OPENSSH PRIVATE KEY-----
CLI-FIXTURE
-----END OPENSSH PRIVATE KEY-----
" | save ($home | path join '.ssh' $name)}
    with-env (env-for $home) {
        record-provider-state (load-provider) (provider-head (load-provider))
        let refresh = (do {^$nu.current-exe --no-config-file ($ROOT | path join scripts refresh-commands.nu)} | complete)
        if $refresh.exit_code != 0 {print --stderr $refresh.stderr}
        check ($refresh.exit_code == 0) 'Selected-key CLI fixture installs the real command shim'
    }
    let list = (cli-call $home 'dotctl advanced dotvault ssh-key candidates')
    check ($list.exit_code == 0 and ($list.stdout | str contains first_key) and not ($list.stdout | str contains 'PRIVATE KEY')) 'Candidate command works through shim without plaintext'
    let preview = (cli-call $home 'dotctl advanced dotvault ssh-key select --names first_key --dry-run')
    if $preview.exit_code != 0 {print --stderr $preview.stderr}
    check ($preview.exit_code == 0 and not ($root | path join secrets ssh first_key.age | path exists)) 'Real selection CLI preview enrolls nothing'
    let selected = (cli-call $home 'dotctl advanced dotvault ssh-key select --names first_key')
    if $selected.exit_code != 0 {print --stderr $selected.stderr}
    check ($selected.exit_code == 0 and (enrolled-keys $root) == [first_key]) 'Real shim enrolls only the named subset'
    let snapshot = (workspace-manifest $root)
    let invalid = (cli-call $home 'dotctl advanced dotvault ssh-key select --names ../unsafe')
    check ($invalid.exit_code != 0 and (workspace-manifest $root) == $snapshot) 'Invalid selected names cannot mutate payloads'
    let tty = (cli-call $home 'dotctl advanced dotvault ssh-key select')
    check ($tty.exit_code != 0 and (workspace-manifest $root) == $snapshot) 'Headless selection fails without waiting or enrolling all'
    check (not ($home | path join '.config' dotfiles locks operation.lock | path exists)) 'Refused selection releases operation lock'
    let multiple = (cli-call $home "dotctl advanced dotvault ssh-key select --names 'first_key,second_key'")
    check ($multiple.exit_code == 0 and (enrolled-keys $root) == [first_key second_key]) 'Real CLI accepts a quoted multi-name selection without a variadic parser mismatch'
    if not (which ssh-keygen | is-empty) {
        let real = ($home | path join '.ssh' generated)
        let made = (do {^ssh-keygen -q -t ed25519 -N '' -f $real} | complete)
        check ($made.exit_code == 0) 'Generated isolated disposable SSH fixture'
        with-env (env-for $home) {ssh-key-add $root generated}
        let receiver = ($base | path join CLIReceiver)
        setup-machine $receiver $identity $recipient $root
        mkdir ($receiver | path join '.ssh')
        'stale public half' | save ($receiver | path join '.ssh' generated.pub)
        with-env (env-for $receiver) {commit-prepared-ssh (prepare-ssh-restore $root) | ignore}
        let pub = (open --raw ($receiver | path join '.ssh' generated.pub) | split row ' ' | first 2 | str join ' ')
        let expected = (open --raw ($real + '.pub') | split row ' ' | first 2 | str join ' ')
        check ($pub == $expected) 'Real restored private/public pair matches; stale public half replaced'
    }
}

def rollback-tests [base: path] {
    if (which ssh-keygen | is-empty) {return}
    let root = ($base | path join rollback-private)
    let a = ($base | path join RA)
    let b = ($base | path join RB)
    let identity = ($base | path join identity.txt)
    let recipient = (^age-keygen -y $identity | str trim)
    for home in [$a $b] {setup-machine $home $identity $recipient $root; mkdir ($home | path join '.ssh')}
    for name in [one two] {let path = ($a | path join '.ssh' $name); ^ssh-keygen -q -t ed25519 -N '' -f $path}
    with-env (env-for $a) {ssh-key-add-selected $root [one two]}
    with-env (env-for $b) {commit-prepared-ssh (prepare-ssh-restore $root) | ignore}
    let before = ([one one.pub two two.pub] | each {|n| {name: $n hash: (open --raw ($b | path join '.ssh' $n) | hash sha256)} })
    let state_file = ($b | path join '.config' dotfiles ssh-key-sync-state.nuon)
    let state_before = (open --raw $state_file | hash sha256)
    for name in [one two] {
        let fresh = ($a | path join '.ssh' ($name + '-fresh'))
        ^ssh-keygen -q -t ed25519 -N '' -f $fresh
        mv --force $fresh ($a | path join '.ssh' $name)
        mv --force ($fresh + '.pub') ($a | path join '.ssh' ($name + '.pub'))
    }
    with-env (env-for $a) {capture-ssh-keys $root}
    let failed = (with-env ((env-for $b) | upsert INITIAL_SETUP_SSH_FAIL_AFTER_KEY two) {
        try {commit-prepared-ssh (prepare-ssh-restore $root) | ignore; false} catch {true}
    })
    let after = ([one one.pub two two.pub] | each {|n| {name: $n hash: (open --raw ($b | path join '.ssh' $n) | hash sha256)} })
    check ($failed and $after == $before) 'Failure after the second private-key rename restores every old private/public pair'
    check ((open --raw $state_file | hash sha256) == $state_before) 'Failed restore batch preserves its old synchronization state'
    check ((glob ($b | path join '.ssh' '*.initial-setup-ssh-*' | into glob) | is-empty)) 'Failed restore removes all plaintext transaction files'
    with-env (env-for $b) {commit-prepared-ssh (prepare-ssh-restore $root) | ignore}
    check ((with-env (env-for $b) {ssh-keys-verify $root}).status == 'match') 'Retry after batch rollback restores the chosen newest keys'
    let pub_a = (open --raw ($a | path join '.ssh' one.pub) | split row ' ' | first 2)
    let pub_b = (open --raw ($b | path join '.ssh' one.pub) | split row ' ' | first 2)
    check ($pub_a == $pub_b) 'Retry leaves the public half paired with the restored private key'
    'stale public half with unchanged private key' | save --force ($b | path join '.ssh' one.pub)
    let cipher = ($root | path join secrets ssh one.age)
    let fresh_cipher = ($root | path join secrets ssh one.new.age)
    ^age --encrypt --recipient $recipient --output $fresh_cipher ($a | path join '.ssh' one)
    mv --force $fresh_cipher $cipher
    with-env (env-for $b) {commit-prepared-ssh (prepare-ssh-restore $root) | ignore}
    let repaired = (open --raw ($b | path join '.ssh' one.pub) | split row ' ' | first 2)
    check ($repaired == $pub_a) 'Unchanged private-key content still repairs a stale public half on incoming update'
    # A passphrase-protected key cannot be regenerated with the empty-passphrase
    # noninteractive command, but its existing same-private public half is valid.
    let locked = ($a | path join '.ssh' locked)
    ^ssh-keygen -q -t ed25519 -N synthetic-passphrase -f $locked
    with-env (env-for $a) {ssh-key-add $root locked}
    let receiver = ($base | path join SameLocked)
    setup-machine $receiver $identity $recipient $root
    mkdir ($receiver | path join '.ssh')
    cp $locked ($receiver | path join '.ssh' locked)
    cp ($locked + '.pub') ($receiver | path join '.ssh' locked.pub)
    let public_before = (open --raw ($receiver | path join '.ssh' locked.pub) | hash sha256)
    with-env (env-for $receiver) {commit-prepared-ssh (prepare-ssh-restore $root) | ignore}
    check ((open --raw ($receiver | path join '.ssh' locked.pub) | hash sha256) == $public_before) 'Same private key preserves its valid public half when passphrase-free regeneration fails'
    check ((with-env (env-for $receiver) {ssh-keys-verify $root}).status == 'match') 'Same protected-key first receipt records synchronized key state'
}

def main [] {
    if $nu.os-info.name == "windows" { print "[skip] POSIX permission test only."; return }
    let missing = (["age" "age-keygen"] | where {|t| which $t | where type == "external" | is-empty })
    if not ($missing | is-empty) { print $"[skip] ssh-key-sync test needs: ($missing | str join ', ')"; return }
    let created = (($env.TEMP? | default ($env.TMPDIR? | default "/tmp")) | path join ("initial-setup-sshkey-" + (random uuid)))
    mkdir $created
    let base = ($created | path expand)
    try { tests $base; selection-tests $base; cli-tests $base; rollback-tests $base } catch {|err| print --stderr ("[kept] " + $base); error make {msg: $err.msg} }
    rm --recursive --force $base
    print "[ok] ssh-key-sync regressions passed."
}
