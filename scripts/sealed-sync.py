#!/usr/bin/env python3
"""Opt-in age-encrypted, append-only settings snapshots. No live apply."""
import argparse
import base64
import binascii
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
if os.name == "posix":
    import fcntl
    import resource
import stat
import subprocess
import sys
import unicodedata
import uuid

FORMAT = b"initial-setup-sealed-v1\n"
MARKER = ".initial-setup-sealed"
EMPTY = {"shared": {}, "devices": {}}
LIMIT = 24 * 1024 * 1024
FILE_LIMIT = 6 * 1024 * 1024
MAX_OBJECTS = 128
MAX_FILES = 4096
ID = re.compile(r"[0-9a-f]{64}\Z")
DEVICE = re.compile(r"[a-z0-9][a-z0-9_-]{0,39}\Z")
RECIPIENT = re.compile(r"age1[023456789acdefghjklmnpqrstuvwxyz]{58}\Z")
SETTINGS_DIRS = {"home", "vscode", "toolchains", "secrets"}
SETTINGS_FILES = {".chezmoiroot", ".dotfiles-sync-meta.nuon", "rpool/config/portable-config.json",
                  "rpool/portable-config.json", "rpool/secrets/rclone.age"}
AGE_SECRET = b"AGE-SECRET-KEY-1"
KEY_HEADER = re.compile(rb"^-----BEGIN (?:OPENSSH |RSA |DSA |EC |ENCRYPTED )?PRIVATE KEY-----\r?\n")
TMP = re.compile(r"\.pending-[0-9a-f]{32}\Z")


EXCLUDED = {".git", "identity.txt", "vault.nuon", "provider-state.nuon", "sync-provider.nuon", ".ds_store",
            ".mozilla", "firefox", "chrome", "chromium", "brave-browser", "keychains", ".gnupg",
            "login data", "cookies", "sessionstore.jsonlz4"}


LOCAL_NAME = re.compile(
    r"(?i)^(?:(?:dot|private|readonly|empty|exact|create|modify|remove|symlink|encrypted|executable)_)*"
    r"\.?((?:gitconfig\.)?local\.nu|config\.local(?:\.nuon)?|gitconfig\.local|local\.nuon|config\.nuon|sealed-sync\.json(?:\.required)?)(?:\.tmpl)?$"
)


def excluded(name):
    return name.casefold() in EXCLUDED or LOCAL_NAME.fullmatch(name) is not None


class Failure(Exception):
    pass


class SafeParser(argparse.ArgumentParser):
    def error(self, _message):
        raise Failure("Invalid arguments; use --help for the command syntax.")


def require(ok, msg):
    if not ok:
        raise Failure(msg)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def absolute(value):
    return Path(os.path.abspath(os.path.expanduser(value)))


def overlaps(left, right):
    return left == right or left in right.parents or right in left.parents


def portable(part):
    return (0 < len(part.encode("utf-8")) <= 240 and part not in (".", "..") and
            not part.endswith((" ", ".")) and not re.search(r'[\\/:*?"<>|\x00-\x1f\x7f]', part) and
            not re.fullmatch(r"(?i:CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])", part.split(".")[0]))


def folded(parts):
    return tuple(unicodedata.normalize("NFC", p).casefold() for p in parts)


def acceptable_relative(rel):
    pieces = rel.split("/")
    return 0 < len(pieces) <= 24 and all(portable(p) for p in pieces)


@contextmanager
def directory(path):
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open("/", flags)
    try:
        for component in path.parts[1:]:
            child = os.open(component, flags, dir_fd=fd)
            os.close(fd)
            fd = child
        yield fd
    finally:
        os.close(fd)


def owner(info, private=False):
    require(info.st_uid == os.getuid() and not (info.st_mode & (0o077 if private else 0o022)),
            "Unsafe ownership or permissions on an approved path.")


@contextmanager
def regular(fd, name, private=False):
    child = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    try:
        info = os.fstat(child)
        require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, "A selected entry is not a regular, unlinked file.")
        owner(info, private)
        yield child, info
    finally:
        os.close(child)


def signature(info):
    return (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns)


def read_at(fd, name, limit=FILE_LIMIT, private=False):
    with regular(fd, name, private) as (child, before):
        require(before.st_size <= limit, "A selected file exceeds the size limit.")
        with os.fdopen(os.dup(child), "rb") as f:
            data = f.read(limit + 1)
        require(len(data) <= limit and len(data) == before.st_size and
                signature(before) == signature(os.fstat(child)), "A file changed while being read; retry the preview.")
        return data


def publish(fd, name, data, replace=False):
    temp = ".pending-" + uuid.uuid4().hex
    try:
        child = os.open(temp, os.O_WRONLY | os.O_NOFOLLOW | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=fd)
        with os.fdopen(child, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        if replace:
            os.replace(temp, name, src_dir_fd=fd, dst_dir_fd=fd)
        else:
            # Same-directory atomic no-replace. Unsupported providers fail closed.
            os.link(temp, name, src_dir_fd=fd, dst_dir_fd=fd, follow_symlinks=False)
    finally:
        try:
            os.unlink(temp, dir_fd=fd)
        except FileNotFoundError:
            pass


def exclusive_file(fd, name, data):
    child = os.open(name, os.O_WRONLY | os.O_NOFOLLOW | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=fd)
    with os.fdopen(child, "wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())


def strict_pairs(items):
    result = {}
    for key, value in items:
        require(key not in result, "Duplicate key in encrypted snapshot or policy.")
        result[key] = value
    return result


def decode_json(data):
    return json.loads(data, object_pairs_hook=strict_pairs)


def encode_json(value):
    return json.dumps(value, ensure_ascii=True, sort_keys=True, separators=(",", ":")).encode("ascii")


def offline(command, payload=None, fd=None):
    result = subprocess.run(command, input=payload, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            pass_fds=() if fd is None else (fd,), timeout=65, check=False,
                            stdin=subprocess.DEVNULL if payload is None else None)
    require(result.returncode == 0, "age operation failed; check the identity, recipient, and tool installation.")
    return result.stdout


def identity_operation(policy, command, payload=None):
    path = absolute(policy["identity"])
    with directory(path.parent) as parent:
        owner(os.fstat(parent), private=True)
        with regular(parent, path.name, private=True) as (fd, opened):
            require(opened.st_size <= 8192, "Expected a small, machine-local age identity file.")
            keys = [line.strip() for line in os.read(fd, 8193).splitlines()
                    if line.strip() and not line.lstrip().startswith(b"#")]
            require(len(keys) == 1 and re.fullmatch(rb"AGE-SECRET-KEY-1[023456789ACDEFGHJKLMNPQRSTUVWXYZ]{58}", keys[0]),
                    "Only one native X25519 age identity is supported; plugins and passphrase prompts are not used.")
            os.lseek(fd, 0, os.SEEK_SET)
            return offline(command + ["/dev/fd/" + str(fd)], payload, fd)


def confirm_identity(policy):
    recipients = identity_operation(policy, ["age-keygen", "-y"]).decode("ascii").splitlines()
    require(recipients == [policy["recipient"]], "Configured recipient does not match the local identity.")


def decrypt(policy, blob):
    return identity_operation(policy, ["age", "--decrypt", "--identity"], blob)


def checked_file_map(entries, shared=False):
    require(isinstance(entries, dict) and len(entries) <= MAX_FILES, "Invalid snapshot file inventory.")
    keys, prefixes = set(), {}
    for path, value in entries.items():
        require(acceptable_relative(path) and isinstance(value, str) and len(value) <= (FILE_LIMIT + 2) // 3 * 4,
                "Invalid file name or size in snapshot.")
        pieces = path.split("/")
        scope = (pieces[0] in SETTINGS_DIRS and len(pieces) > 1) or path in SETTINGS_FILES if shared else (
            len(pieces) == 2 and pieces[0] == "ssh" and ssh_name(pieces[1]) or path == "rclone/rclone.conf")
        require(scope and not any(excluded(p) for p in pieces),
                "A snapshot entry is outside the allowed restore scope.")
        for i in range(1, len(pieces) + 1):
            prefix = tuple(pieces[:i]); key = folded(prefix)
            require(key not in prefixes or prefixes[key] == prefix, "Case or Unicode collision in snapshot paths.")
            prefixes[key] = prefix
        key = folded(pieces)
        require(key not in keys, "Duplicate name in snapshot.")
        keys.add(key)
    require(not any(key[:i] in keys for key in keys for i in range(1, len(key))), "File/directory collision in snapshot.")


def validate_content(content):
    require(isinstance(content, dict) and set(content) == {"shared", "devices"}, "Invalid snapshot content.")
    checked_file_map(content["shared"], shared=True)
    devices = content["devices"]
    require(isinstance(devices, dict) and len(devices) <= 64, "Invalid device inventory.")
    for name, part in devices.items():
        require(DEVICE.fullmatch(name) and isinstance(part, dict) and set(part) == {"owner", "files"} and
                isinstance(part["owner"], str) and ID.fullmatch(part["owner"]), "Invalid device owner record.")
        checked_file_map(part["files"])


def object_names(fd):
    names = os.listdir(fd)
    require(all(TMP.fullmatch(n) or (n.endswith(".age") and ID.fullmatch(n[:-4])) for n in names),
            "Unexpected object in encrypted store; concurrent sync conflict or foreign files.")
    result = sorted(n[:-4] for n in names if n.endswith(".age"))
    require(len(result) <= MAX_OBJECTS, "Snapshot retention limit reached; create a new store after verified recovery.")
    return result


def load_object(fd, policy, name):
    blob = read_at(fd, name + ".age", LIMIT)
    require(digest(blob) == name and blob.startswith(b"age-encryption.org/v1\n"), "Encrypted revision is damaged.")
    body = decrypt(policy, blob)
    require(len(body) <= LIMIT, "Encrypted revision exceeds the size limit.")
    doc = decode_json(body)
    require(isinstance(doc, dict) and set(doc) == {"schema", "parent", "content"} and doc["schema"] == 1 and
            (doc["parent"] is None or isinstance(doc["parent"], str) and ID.fullmatch(doc["parent"])),
            "Unrecognized encrypted revision format.")
    validate_content(doc["content"])
    return doc


def read_history(fd, policy):
    names = object_names(fd)
    parents = {name: load_object(fd, policy, name)["parent"] for name in names}
    if not names:
        return None, {}, EMPTY
    require(list(parents.values()).count(None) == 1 and all(v is None or v in parents for v in parents.values()),
            "Encrypted history is incomplete or divergent; wait for the provider and do not overwrite.")
    heads = set(names) - set(parents.values())
    require(len(heads) == 1, "Concurrent encrypted revisions diverged; no files were overwritten. Reconcile manually.")
    head = next(iter(heads)); chain = set(); cursor = head
    while cursor is not None and cursor not in chain:
        chain.add(cursor); cursor = parents[cursor]
    require(cursor is None and chain == set(names) and names == object_names(fd), "Encrypted history changed while reading.")
    return head, parents, load_object(fd, policy, head)["content"]


@contextmanager
def open_store(policy):
    with directory(absolute(policy["store"])) as root:
        owner(os.fstat(root))
        names = set(os.listdir(root))
        require(names == {MARKER, "objects"}, "Not an isolated encrypted store, or store contains unexpected files.")
        require(read_at(root, MARKER, 100) == FORMAT, "Unsupported encrypted store format.")
        fd = os.open("objects", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=root)
        try:
            owner(os.fstat(fd))
            yield fd
        finally:
            os.close(fd)


def ssh_name(name):
    low = name.casefold()
    return (portable(name) and not excluded(name) and not name.startswith(".") and low not in
            {"known_hosts", "known_hosts.old", "authorized_keys", "authorized_keys2", "rc", "environment"} and
            not low.endswith((".old", ".bak", ".tmp", ".ppk")))


def bytes_allowed(raw, shared):
    require(AGE_SECRET not in raw.upper(), "An age recovery identity was found in an approved scope; exclude it before backup.")
    if shared:
        require(not KEY_HEADER.match(raw), "An SSH private key was found under shared settings; use the device SSH scope.")


def add_blob(output, key, raw, shared=False):
    bytes_allowed(raw, shared)
    output[key] = base64.b64encode(raw).decode("ascii")
    require(len(output) <= MAX_FILES and sum(map(len, output.values())) <= LIMIT, "The approved payload exceeds the size limit.")


def capture_device(policy):
    output = {}; observed = set(); home = absolute(policy["home"])
    if policy["ssh"]:
        try:
            with directory(home / ".ssh") as fd:
                owner(os.fstat(fd), private=True)
                names = set(os.listdir(fd))
                observed.add("ssh")
                require(len(names) <= MAX_FILES, "SSH scope has too many top-level entries.")
                for name in sorted(names):
                    if not ssh_name(name) or name.endswith(".pub"):
                        continue
                    info = os.stat(name, dir_fd=fd, follow_symlinks=False)
                    require(not stat.S_ISLNK(info.st_mode), "An SSH scope entry is a symlink; review the approved root.")
                    if not stat.S_ISREG(info.st_mode):
                        continue
                    with regular(fd, name) as (source_fd, opened):
                        prefix = os.read(source_fd, 256)
                        selected = name == "config" or KEY_HEADER.match(prefix)
                        if selected:
                            owner(opened, private=True)
                    if selected:
                        raw = read_at(fd, name, private=True)
                        require(signature(opened) == signature(os.stat(name, dir_fd=fd, follow_symlinks=False)), "SSH file changed during capture.")
                        add_blob(output, "ssh/" + name, raw)
                        if name != "config" and name + ".pub" in names:
                            require(ssh_name(name + ".pub"), "Public key name is not portable.")
                            add_blob(output, "ssh/" + name + ".pub", read_at(fd, name + ".pub"))
        except FileNotFoundError:
            # Absence means no entries only when the root itself is absent.
            require(not os.path.lexists(home / ".ssh"), "SSH scope changed during capture.")
    if policy["rclone"]:
        path = home / ".config" / "rclone" / "rclone.conf"
        if os.environ.get("XDG_CONFIG_HOME"):
            require(absolute(os.environ["XDG_CONFIG_HOME"]) == home / ".config", "Custom XDG_CONFIG_HOME is outside the approved default rclone path.")
        if os.environ.get("RCLONE_CONFIG"):
            require(absolute(os.environ["RCLONE_CONFIG"]) == path, "Custom RCLONE_CONFIG is outside the approved default path.")
        try:
            with directory(path.parent) as fd:
                owner(os.fstat(fd), private=True)
                observed.add("rclone")
                try:
                    raw = read_at(fd, path.name, private=True)
                except FileNotFoundError:
                    raw = None
                if raw is not None:
                    add_blob(output, "rclone/rclone.conf", raw)
        except FileNotFoundError:
            require(not os.path.lexists(path.parent), "rclone scope changed during capture.")
    return output, observed


def collect_shared(fd, entries, prefix, device, depth=0):
    require(depth <= 22, "Approved settings exceed maximum path depth.")
    names = sorted(os.listdir(fd))
    require(len(names) <= MAX_FILES, "Approved settings directory has too many entries.")
    for name in names:
        if excluded(name):
            continue
        require(portable(name), "A selected settings file has a nonportable name.")
        rel = prefix + "/" + name
        info = os.stat(name, dir_fd=fd, follow_symlinks=False)
        if stat.S_ISDIR(info.st_mode):
            require(info.st_dev == device, "An approved settings path crosses a mount boundary.")
            child = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            try:
                owner(os.fstat(child))
                collect_shared(child, entries, rel, device, depth + 1)
            finally:
                os.close(child)
        else:
            add_blob(entries, rel, read_at(fd, name), shared=True)


def capture_shared(policy):
    entries = {}
    if policy["settings"] is None:
        return entries
    root = absolute(policy["settings"])
    with directory(root) as fd:
        owner(os.fstat(fd))
        names = set(os.listdir(fd))
        for name in sorted(SETTINGS_DIRS & names):
            child = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            try:
                info = os.fstat(child)
                owner(info)
                require(info.st_dev == os.fstat(fd).st_dev, "An approved settings path crosses a mount boundary.")
                collect_shared(child, entries, name, info.st_dev)
            finally:
                os.close(child)
        for rel in sorted(SETTINGS_FILES):
            parts = rel.split("/")
            try:
                with directory(root.joinpath(*parts[:-1])) as parent:
                    owner(os.fstat(parent))
                    raw = read_at(parent, parts[-1])
            except FileNotFoundError:
                continue
            add_blob(entries, rel, raw, shared=True)
    return entries



def checked_policy(policy, path):
    fields = {"schema", "store", "identity", "recipient", "device", "owner", "ssh", "rclone", "settings", "home", "pinned", "automatic", "verified_backup"}
    require(isinstance(policy, dict) and set(policy) == fields and policy["schema"] == 1 and
            DEVICE.fullmatch(policy["device"]) and ID.fullmatch(policy["owner"]) and RECIPIENT.fullmatch(policy["recipient"]) and
            type(policy["ssh"]) is bool and type(policy["rclone"]) is bool and type(policy["automatic"]) is bool and type(policy["verified_backup"]) is bool and
            (policy["pinned"] is None or ID.fullmatch(policy["pinned"])), "Invalid local encrypted-sync policy.")
    home = absolute(policy["home"])
    if os.environ.get("INITIAL_SETUP_TEST_MODE") != "1":
        require(home == absolute(str(Path.home())), "Policy HOME does not match the current account.")
    ssh, rclone = home / ".ssh", home / ".config" / "rclone"
    store, identity = absolute(policy["store"]), absolute(policy["identity"])
    locations = [store, identity, path]
    if policy["settings"] is not None:
        root = absolute(policy["settings"])
        require(root != home and root not in home.parents, "Settings root may not be the entire home or an ancestor.")
        locations.append(root)
    require(all(p != home and p not in home.parents for p in locations), "Whole-home paths are not allowed.")
    require(not any(overlaps(a, b) for i, a in enumerate(locations) for b in locations[i+1:]) and
            not any(overlaps(a, b) for a in locations for b in (ssh, rclone)),
            "Encrypted store, settings source, local policy and recovery identity must be separate from one another and from key scopes.")
    require(not any(part.casefold() == ".git" for p in locations for part in p.parts), "Git metadata is out of scope.")
    return policy


def initialize_store(policy):
    store = absolute(policy["store"])
    with directory(store.parent) as parent:
        owner(os.fstat(parent))
        try:
            os.mkdir(store.name, 0o700, dir_fd=parent)
        except FileExistsError:
            pass
    with directory(store) as fd:
        owner(os.fstat(fd))
        if not os.listdir(fd):
            os.mkdir("objects", 0o700, dir_fd=fd)
            publish(fd, MARKER, FORMAT)


def configure(args, folder, path):
    require(path.name not in os.listdir(folder), "Policy already exists; preserve it and use a separate local policy to change scope.")
    require(args.home is None or os.environ.get("INITIAL_SETUP_TEST_MODE") == "1", "HOME override is restricted to synthetic tests.")
    policy = dict(schema=1, store=str(absolute(args.store)), identity=str(absolute(args.identity)),
                  recipient=args.recipient, device=args.device, owner=uuid.uuid4().hex + uuid.uuid4().hex,
                  ssh=args.ssh, rclone=args.rclone, settings=str(absolute(args.settings)) if args.settings else None,
                  home=str(absolute(args.home or str(Path.home()))), pinned=None, automatic=False, verified_backup=False)
    checked_policy(policy, path)
    if policy["settings"] is not None:
        with directory(absolute(policy["settings"])) as fd:
            owner(os.fstat(fd))
            require(".git" not in os.listdir(fd), "Select the private settings tree, not a project repository root.")
    confirm_identity(policy)
    initialize_store(policy)
    with open_store(policy) as fd:
        head, _, content = read_history(fd, policy)
        require(policy["device"] not in content["devices"], "Device ID already belongs to another policy; choose a unique ID.")
    marker = path.name + ".required"
    if marker not in os.listdir(folder):
        publish(folder, marker, FORMAT)
    else:
        require(read_at(folder, marker, 100, private=True) == FORMAT, "Invalid encrypted-mode requirement marker.")
    publish(folder, path.name, encode_json(policy))
    return {"status": "configured", "head": head, "scope": scope(policy), "pinned": None}


def scope(policy):
    return {"shared_settings": policy["settings"] is not None, "device_ssh": policy["ssh"], "device_rclone": policy["rclone"]}


def local_status(policy, head, content):
    return {"head": head, "pinned": policy["pinned"], "scope": scope(policy),
            "devices": sorted(content["devices"]), "shared_count": len(content["shared"]), "automatic": policy["automatic"],
            "needs_adoption": head != policy["pinned"]}


def files_for_restore(args, policy, content):
    device = args.device if args.device is not None else policy["device"]
    require(DEVICE.fullmatch(device), "Invalid device name.")
    stored = content["devices"].get(device)
    require(args.device is None or stored is not None, "Requested device is not in this snapshot.")
    if args.device is None and stored is not None:
        require(stored["owner"] == policy["owner"], "Device ID belongs to another policy; select it explicitly for recovery.")
    portable_files = {}
    for key, value in content["shared"].items():
        archive = key.startswith(("secrets/", "rpool/secrets/"))
        if not archive or args.legacy_secrets:
            portable_files[("legacy/" if archive else "shared/") + key] = value
    return portable_files | {
        "device/" + k: v for k, v in (stored["files"] if stored else {}).items()}


def restore_files(args, policy, path, content):
    destination = absolute(args.destination)
    locations = [absolute(policy["store"]), absolute(policy["identity"]), path,
                 absolute(policy["home"]) / ".ssh", absolute(policy["home"]) / ".config" / "rclone"]
    if policy["settings"] is not None:
        locations.append(absolute(policy["settings"]))
    require(not any(overlaps(destination, p) for p in locations) and
            not any(p.casefold() == ".git" for p in destination.parts),
            "Restore destination must be separate from approved roots, the policy, identity and encrypted store.")
    decoded = {}
    for name, value in files_for_restore(args, policy, content).items():
        raw = base64.b64decode(value, validate=True)
        require(len(raw) <= FILE_LIMIT, "A restored entry exceeds its size limit.")
        bytes_allowed(raw, not name.startswith("device/"))
        decoded[name] = raw
    require(not any(os.path.lexists(p / ".git") for p in destination.parents), "Restore destinations inside Git worktrees are not allowed.")
    with directory(destination.parent) as parent:
        owner(os.fstat(parent), private=True)
        require(destination.name not in os.listdir(parent), "Restore destination already exists; nothing was overwritten.")
        if args.execute:
            os.mkdir(destination.name, 0o700, dir_fd=parent)
            root = os.open(destination.name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
            try:
                exclusive_file(root, ".restore-incomplete", b"Do not apply this directory until this marker is gone.\n")
                for name, raw in sorted(decoded.items()):
                    steps = name.split("/"); fd = os.dup(root)
                    try:
                        for component in steps[:-1]:
                            try:
                                os.mkdir(component, 0o700, dir_fd=fd)
                            except FileExistsError:
                                pass
                            child = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                            os.close(fd); fd = child
                        exclusive_file(fd, steps[-1], raw)
                    finally:
                        os.close(fd)
                os.unlink(".restore-incomplete", dir_fd=root)
            finally:
                os.close(root)
    return {"status": "restored" if args.execute else "restore-preview", "count": len(decoded)}


def backup(args, folder, path, policy, fd, head, parents, content):
    require(args.action != "migrate" or policy["settings"] is not None, "Migration needs an explicitly selected settings root.")
    device = policy["device"]; stored = content["devices"].get(device)
    require(stored is None or stored["owner"] == policy["owner"], "Device ID already belongs to another policy; choose a unique ID.")
    shared = capture_shared(policy); device_files, observed = capture_device(policy)
    summary = local_status(policy, head, content)
    summary.update(status="preview", count=len(shared) + len(device_files))
    if getattr(args, "names", False):
        summary["targets"] = ["shared/" + x for x in sorted(shared)] + ["device/" + x for x in sorted(device_files)]
    if not getattr(args, "execute", False):
        return summary
    require(policy["pinned"] == head, "Encrypted head differs from this policy's baseline; review it before explicitly adopting it.")
    require(shared or device_files or (stored and observed), "No approved files to back up.")
    next_content = {"shared": {**content["shared"], **shared}, "devices": dict(content["devices"])}
    if device_files or (stored and observed):
        retained = {k: v for k, v in (stored["files"] if stored else {}).items() if k.split("/", 1)[0] not in observed}
        next_content["devices"][device] = {"owner": policy["owner"], "files": {**retained, **device_files}}
    validate_content(next_content)
    if next_content == content:
        if not policy["verified_backup"]:
            policy["verified_backup"] = True
            publish(folder, path.name, encode_json(policy), replace=True)
        summary["status"] = "unchanged"
        return summary
    require(len(parents) < MAX_OBJECTS, "Snapshot store reached its retention limit; no old snapshots were removed.")
    plain = encode_json({"schema": 1, "parent": head, "content": next_content})
    require(len(plain) < LIMIT - 65536, "The combined encrypted payload exceeds the size limit.")
    blob = offline(["age", "--encrypt", "--recipient", policy["recipient"]], plain)
    require(blob.startswith(b"age-encryption.org/v1\n") and len(blob) <= LIMIT and decrypt(policy, blob) == plain,
            "Local encrypt/decrypt verification failed; nothing was published.")
    require(capture_shared(policy) == shared and capture_device(policy) == (device_files, observed),
            "Approved files changed during preparation; nothing was published.")
    require(object_names(fd) == sorted(parents), "The encrypted store changed during preparation; retry after review.")
    new_id = digest(blob)
    publish(fd, new_id + ".age", blob)
    require(object_names(fd) == sorted([*parents, new_id]), "Concurrent encrypted objects arrived; the new encrypted revision is retained but was not adopted.")
    policy["pinned"] = new_id
    policy["verified_backup"] = True
    publish(folder, path.name, encode_json(policy), replace=True)
    summary.update(head=new_id, pinned=new_id, needs_adoption=False, status="backed-up")
    return summary


def execute(args):
    path = absolute(args.policy)
    require(portable(path.name), "Invalid policy name.")
    with directory(path.parent) as folder:
        owner(os.fstat(folder), private=True)
        # Coordinate only processes using this policy, not asynchronous cloud replicas.
        # Read-only commands do not create a lock file.
        fcntl.flock(folder, fcntl.LOCK_EX if args.action in ("configure", "adopt", "scheduled", "automation") or
                    getattr(args, "execute", False) else fcntl.LOCK_SH)
        if args.action == "configure":
            return configure(args, folder, path)
        policy = checked_policy(decode_json(read_at(folder, path.name, 16384, private=True)), path)
        if args.action == "scheduled" and not policy["automatic"]:
            return {"status": "scheduled-backup-disabled"}
        if args.action == "automation" and args.mode == "disable":
            policy["automatic"] = False
            publish(folder, path.name, encode_json(policy), replace=True)
            return {"status": "scheduled-backup-disabled"}
        confirm_identity(policy)
        with open_store(policy) as fd:
            head, parents, content = read_history(fd, policy)
            require(policy["pinned"] is None or policy["pinned"] in parents,
                    "The encrypted store no longer contains the pinned revision; possible rollback or incomplete provider sync.")
            if args.action == "status":
                return local_status(policy, head, content)
            if args.action == "automation":
                require(policy["verified_backup"] and head is not None and head == policy["pinned"], "Complete a verified backup and review the current head before enabling scheduled backup.")
                policy["automatic"] = True
                publish(folder, path.name, encode_json(policy), replace=True)
                return {"status": "scheduled-backup-enabled", "head": head}
            if args.action == "scheduled":
                args.execute = True
            if args.action == "adopt":
                require(head is not None and args.head == head, "The explicitly reviewed revision is no longer current.")
                stored = content["devices"].get(policy["device"])
                require(stored is None or stored["owner"] == policy["owner"], "Device ID belongs to another policy.")
                require(object_names(fd) == sorted(parents), "The encrypted store changed; adoption aborted.")
                policy["pinned"] = head
                publish(folder, path.name, encode_json(policy), replace=True)
                return {"status": "adopted", "head": head}
            if args.action == "restore":
                require(head is not None, "There is no encrypted snapshot to restore.")
                revision = args.revision or head
                require(revision in parents, "Requested revision is not in the verified history.")
                if revision != head:
                    content = load_object(fd, policy, revision)["content"]
                require(object_names(fd) == sorted(parents), "The encrypted store changed; restore aborted.")
                return {**restore_files(args, policy, path, content), "head": head, "revision": revision}
            return backup(args, folder, path, policy, fd, head, parents, content)


def parser():
    p = SafeParser(description=__doc__)
    p.add_argument("--policy", required=True)
    s = p.add_subparsers(dest="action", required=True)
    c = s.add_parser("configure")
    for field in ("store", "identity", "recipient", "device"):
        c.add_argument("--" + field, required=True)
    c.add_argument("--home", help=argparse.SUPPRESS)
    c.add_argument("--settings")
    c.add_argument("--ssh", action="store_true")
    c.add_argument("--rclone", action="store_true")
    s.add_parser("status")
    s.add_parser("scheduled")
    s.add_parser("automation").add_argument("mode", choices=("enable", "disable"))
    s.add_parser("preview").add_argument("--names", action="store_true")
    for command in ("backup", "migrate"):
        s.add_parser(command).add_argument("--execute", action="store_true")
    s.add_parser("adopt").add_argument("--head", required=True)
    r = s.add_parser("restore")
    r.add_argument("--destination", required=True)
    r.add_argument("--device")
    r.add_argument("--revision")
    r.add_argument("--legacy-secrets", action="store_true")
    r.add_argument("--execute", action="store_true")
    return p


def main():
    try:
        require(sys.platform == "darwin" or sys.platform.startswith("linux"),
                "Encrypted sync is disabled on this OS; native owner-only file handling is not implemented.")
        os.umask(0o077)
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        print(json.dumps(execute(parser().parse_args()), ensure_ascii=True, sort_keys=True))
        return 0
    except Failure as err:
        print(json.dumps({"error": str(err)}), file=sys.stderr)
    except (OSError, ValueError, TypeError, KeyError, AttributeError, UnicodeError,
            binascii.Error, RecursionError, subprocess.SubprocessError):
        # Do not echo paths, buffer contents, tool stderr, or chained exceptions.
        print(json.dumps({"error": "Encrypted sync stopped: unsafe or inaccessible path, invalid data, or unavailable local tool. No live settings were applied."}), file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
