#!/usr/bin/env python3
"""Synthetic CLI integration tests; fixtures never use the caller's home.

Run: python3 scripts/tests/sealed-sync-test.py -v
Requires real age/age-keygen. Temporary fixtures live under project evidence.
"""

import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest


PROJECT = Path(__file__).resolve().parents[2]
SCRIPT = PROJECT / "scripts" / "sealed-sync.py"
EVIDENCE = PROJECT.parent / (PROJECT.name + "-evidence")


class SealedSyncIntegration(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not SCRIPT.is_file():
            raise unittest.SkipTest("sealed-sync.py is not implemented yet")
        for executable in ("age", "age-keygen"):
            if not shutil.which(executable):
                raise unittest.SkipTest(executable + " is required (no mock fallback)")
        EVIDENCE.mkdir(mode=0o700, exist_ok=True)

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="sealed-sync-test-", dir=EVIDENCE)
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.home = self.root / "home-a"
        self.home.mkdir(mode=0o700)
        self.settings = self.root / "settings"
        self.settings.mkdir(mode=0o700)
        self.store = self.root / "sealed-store"
        self.policy = self.root / "policy-a.json"
        self.env = os.environ.copy()
        self.env.update(HOME=str(self.home),
                        INITIAL_SETUP_TEST_MODE="1",
                        PYTHONDONTWRITEBYTECODE="1",
                        TMPDIR=str(self.root))
        # Keep host SSH/agent/config state out of all subprocesses.
        for name in ("SSH_AUTH_SOCK", "SSH_AGENT_PID", "AGE_PLUGIN_PATH",
                     "RCLONE_CONFIG", "RCLONE_CONFIG_PASS", "XDG_CONFIG_HOME",
                     "AGE_IDENTITIES", "AGE_IDENTITY"):
            self.env.pop(name, None)
        self.identity, self.recipient = self.make_identity("a")
        self.other_identity, self.other_recipient = self.make_identity("b")
        self.secret = b"SYNTHETIC-PRIVATE-PAYLOAD-sealed-sync-12635\n"
        self.put(self.settings / "home/dot_example", self.secret + b"setting-a\n")
        self.put(self.home / ".ssh/config", b"Host synthetic.invalid\n  User fixture\n")
        self.private_key = (b"-----BEGIN OPENSSH PRIVATE KEY-----\n"
                            b"c3ludGhldGljLW9ubHktbm90LWEtdXNhYmxlLWtleQ==\n"
                            b"-----END OPENSSH PRIVATE KEY-----\n")
        self.put(self.home / ".ssh/id_fixture", self.private_key)
        self.put(self.home / ".ssh/id_fixture.pub",
                 b"ssh-ed25519 c3ludGhldGlj fixture@invalid\n")
        self.put(self.home / ".ssh/id_legacy",
                 b"-----BEGIN RSA PRIVATE KEY-----\n"
                 b"c3ludGhldGljLXBpbS1maXh0dXJl\n"
                 b"-----END RSA PRIVATE KEY-----\n")
        self.put(self.home / ".ssh/id_legacy.pub",
                 b"ssh-rsa c3ludGhldGlj legacy@invalid\n")
        self.put(self.home / ".ssh/orphan.pub",
                 b"ssh-ed25519 b3JwaGFu orphan@invalid\n")
        self.put(self.home / ".ssh/known_hosts", b"UNRELATED-KNOWN-HOSTS\n")
        self.put(self.home / ".ssh/notes.txt", b"UNRELATED-SSH-NOTES\n")
        self.put(self.home / ".ssh/age-identity.txt", self.identity.read_bytes())
        self.put(self.home / ".config/rclone/rclone.conf",
                 b"[synthetic]\ntype = local\npassword = SYNTHETIC-RCLONE-SECRET\n")
        self.put(self.home / ".config/rclone/unrelated.txt", b"UNRELATED-RCLONE\n")

    def put(self, path, content):
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        path.write_bytes(content)
        path.chmod(0o600)

    def raw(self, args, env=None):
        return subprocess.run([sys.executable, str(SCRIPT), *map(str, args)],
                              cwd=self.root, env=env or self.env,
                              text=True, capture_output=True, timeout=30)

    def make_identity(self, label):
        path = self.root / ("identity-" + label + ".agekey")
        result = subprocess.run(["age-keygen", "-o", str(path)], env=self.env,
                                capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, "real age-keygen failed")
        path.chmod(0o600)
        public = subprocess.run(["age-keygen", "-y", str(path)], env=self.env,
                                capture_output=True, text=True, timeout=15)
        self.assertEqual(public.returncode, 0)
        self.assertTrue(public.stdout.strip().startswith("age1"))
        return path, public.stdout.strip()

    def call(self, *args, policy=None, ok=True, env=None):
        result = self.raw(["--policy", policy or self.policy, *args], env=env)
        # Do not echo captured output: a regression could contain private keys.
        if ok:
            self.assertEqual(result.returncode, 0,
                             "CLI failed for %s (exit %s; output suppressed)" %
                             (args[0], result.returncode))
        else:
            self.assertNotEqual(result.returncode, 0, "unsafe operation was accepted")
        try:
            payload = json.loads(result.stdout)
        except (ValueError, TypeError):
            # Failures may be emitted as JSON on stderr instead.
            try:
                payload = json.loads(result.stderr)
            except (ValueError, TypeError):
                self.fail("CLI output is not JSON (content suppressed)")
        self.assertIsInstance(payload, dict)
        return payload

    def configure(self, policy=None, home=None, device="device-a",
                  identity=None, recipient=None, settings=True, ok=True):
        args = ["configure", "--store", self.store,
                "--identity", identity or self.identity,
                "--recipient", recipient or self.recipient,
                "--device", device, "--ssh", "--rclone",
                "--home", home or self.home]
        if settings:
            args += ["--settings", self.settings]
        return self.call(*args, policy=policy, ok=ok)

    def head(self, policy=None):
        payload = self.call("status", policy=policy)
        self.assertIn("head", payload)
        value = payload["head"]
        if value is not None:
            self.assertIsInstance(value, str)
            self.assertRegex(value, r"^[0-9a-fA-F]{64}$")
        return value

    def backup(self, policy=None):
        self.call("backup", "--execute", policy=policy)
        head = self.head(policy)
        self.assertIsNotNone(head)
        return head

    def restore(self, name, policy=None, device=None):
        destination = self.root / name
        args = ["restore", "--destination", destination]
        if device is not None:
            args += ["--device", device]
        self.call(*args, "--execute", policy=policy)
        self.assertTrue(destination.is_dir())
        return destination

    def snapshot(self, root):
        if not root.exists():
            return None
        result = {}
        for path in sorted(root.rglob("*")):
            relative = str(path.relative_to(root))
            if path.is_symlink():
                result[relative] = ("link", os.readlink(path))
            elif path.is_file():
                result[relative] = ("file", hashlib.sha256(path.read_bytes()).hexdigest(),
                                    stat.S_IMODE(path.stat().st_mode),
                                    path.stat().st_mtime_ns)
            else:
                result[relative] = ("directory", stat.S_IMODE(path.stat().st_mode))
        return result

    def assert_bundle(self, destination, ssh=True):
        self.assertEqual((destination / "shared/home/dot_example").read_bytes(),
                         (self.settings / "home/dot_example").read_bytes())
        if ssh:
            for filename in ("config", "id_fixture", "id_fixture.pub",
                             "id_legacy", "id_legacy.pub"):
                self.assertEqual((destination / "device/ssh" / filename).read_bytes(),
                                 (self.home / ".ssh" / filename).read_bytes())
            self.assertEqual((destination / "device/rclone/rclone.conf").read_bytes(),
                             (self.home / ".config/rclone/rclone.conf").read_bytes())
        forbidden = {"known_hosts", "notes.txt", "age-identity.txt",
                     "unrelated.txt", "orphan.pub"}
        self.assertFalse(any(p.name in forbidden for p in destination.rglob("*")))
        for path in [destination, *destination.rglob("*")]:
            if path.is_file() or path.is_dir():
                self.assertEqual(stat.S_IMODE(path.stat().st_mode) & 0o077, 0,
                                 "restored material must be owner-only")

    def test_preview_and_default_backup_do_not_generate_revision(self):
        self.configure()
        self.assertIsNone(self.head())
        before = self.snapshot(self.store)
        self.call("preview")
        self.call("backup")
        self.assertEqual(before, self.snapshot(self.store))
        self.assertIsNone(self.head())
        self.backup()
        self.assertEqual(stat.S_IMODE(self.policy.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.store.stat().st_mode), 0o700)
        self.assert_bundle(self.restore("restored-a"))

    def test_payload_is_real_age_ciphertext_and_no_plaintext_in_store(self):
        self.configure()
        self.backup()
        objects = list((self.store / "objects").glob("*.age"))
        self.assertTrue(objects, "executed backup must produce an age object")
        private_identity = next(line for line in self.identity.read_bytes().splitlines()
                                if line.startswith(b"AGE-SECRET-KEY-"))
        for path in self.store.rglob("*"):
            if path.is_file():
                data = path.read_bytes()
                for forbidden in (self.secret.strip(), self.private_key, private_identity,
                                  b"SYNTHETIC-RCLONE-SECRET"):
                    self.assertFalse(forbidden in data, "plaintext leaked into sealed store")
        for path in objects:
            result = subprocess.run(["age", "--decrypt", "-i", str(self.identity), str(path)],
                                    env=self.env, capture_output=True, timeout=15)
            self.assertEqual(result.returncode, 0, "object is not decryptable real age data")
            self.assertTrue(result.stdout, "decrypted revision is empty")
            self.assertEqual(stat.S_IMODE(path.stat().st_mode) & 0o077, 0)

    def test_migrate_previews_and_never_modifies_sources(self):
        self.configure()
        before_home = self.snapshot(self.home)
        before_settings = self.snapshot(self.settings)
        before_store = self.snapshot(self.store)
        self.call("migrate")
        self.assertEqual(before_store, self.snapshot(self.store))
        self.call("migrate", "--execute")
        self.assertIsNotNone(self.head())
        self.assertEqual(before_home, self.snapshot(self.home))
        self.assertEqual(before_settings, self.snapshot(self.settings))
        self.assert_bundle(self.restore("migrated"))

    def test_schedule_requires_explicit_opt_in_and_can_be_paused(self):
        self.configure()
        self.call("automation", "enable", ok=False)
        self.call("scheduled")
        self.assertIsNone(self.head())
        first = self.backup()
        self.call("automation", "enable")
        self.put(self.home / ".ssh/approved_later", self.private_key)
        self.call("scheduled")
        second = self.head()
        self.assertNotEqual(first, second)
        self.call("automation", "disable")
        self.put(self.home / ".ssh/disabled_later", self.private_key)
        self.call("scheduled")
        self.assertEqual(second, self.head())

    def test_divergent_valid_ciphertexts_refuse_backup_and_restore(self):
        self.configure()
        first = self.backup()
        self.put(self.settings / "home/dot_example", b"new source\n")
        self.backup()
        body = json.dumps({"schema": 1, "parent": first, "content": {"shared": {}, "devices": {}}}).encode()
        sibling = subprocess.run(["age", "-r", self.recipient], input=body, env=self.env,
                                 capture_output=True, check=True).stdout
        self.put(self.store / "objects" / (hashlib.sha256(sibling).hexdigest() + ".age"), sibling)
        before = self.snapshot(self.store)
        dest = self.root / "divergent-restore"
        self.call("restore", "--destination", dest, "--execute", ok=False)
        self.call("backup", "--execute", ok=False)
        self.assertFalse(dest.exists())
        self.assertEqual(before, self.snapshot(self.store))

    def test_dotctl_and_worker_route_enrolled_device_without_legacy_writes(self):
        nu = shutil.which("nu")
        if not nu:
            self.skipTest("Nushell required for facade routing test")
        state = self.home / ".config/dotfiles"
        state.mkdir(mode=0o700)
        legacy = self.root / "legacy-separate"
        legacy.mkdir(mode=0o700)
        self.put(legacy / "sentinel", b"legacy source must be untouched")
        machine = {"tools_root": str(PROJECT), "data_root": str(legacy),
                   "sync": {"enabled": True, "auto_push": True}}
        self.put(state / "config.nuon", json.dumps(machine).encode())
        policy = state / "sealed-sync.json"
        self.configure(policy=policy)
        fixture_env = dict(self.env, INITIAL_SETUP_HOME_OVERRIDE=str(self.home))
        before = self.snapshot(legacy)

        def run_nu(*args, expect=True):
            completed = subprocess.run([nu, "--no-config-file", *args], cwd=PROJECT,
                                       env=fixture_env, text=True, capture_output=True, timeout=35)
            if expect:
                self.assertEqual(completed.returncode, 0, "isolated Nushell command failed (output suppressed)")
            else:
                self.assertNotEqual(completed.returncode, 0)
            return completed

        run_nu("scripts/auto-sync-worker.nu")
        self.assertIsNone(self.head(policy))
        run_nu("scripts/sync-transport-main.nu", "push", expect=False)
        result = run_nu("-c", "use scripts/modules/dotfiles.nu *; dotctl sync")
        self.assertEqual(json.loads(result.stdout)["status"], "backed-up")
        one = self.head(policy)
        self.call("automation", "enable", policy=policy)
        self.put(self.home / ".ssh/id_new_scheduled", self.private_key)
        run_nu("scripts/auto-sync-worker.nu")
        self.assertNotEqual(one, self.head(policy))
        self.assertEqual(before, self.snapshot(legacy))

    def test_work_folders_remain_own_device_only_across_both_directions(self):
        nu = shutil.which("nu")
        if not nu:
            self.skipTest("Nushell required for machine-local work-folder test")
        home_b = self.root / "work-home-b"
        home_b.mkdir(mode=0o700)
        actual_a = self.root / "only-on-device-a"
        actual_b = self.root / "only-on-device-b"
        shared_fallback = str(self.root / "portable-fallback")
        configs = []
        for home, actual in ((self.home, actual_a), (home_b, actual_b)):
            file = home / ".config/dotfiles/config.nuon"
            self.put(file, json.dumps({"schema_version": int((PROJECT / "SCHEMA_VERSION").read_text()),
                                       "tools_root": str(PROJECT), "data_root": str(self.settings),
                                       "maintenance": {"snapshot_keep": 20}, "local": {"keep": "unrelated"}}).encode())
            env = dict(self.env, HOME=str(home), INITIAL_SETUP_HOME_OVERRIDE=str(home),
                       INITIAL_SETUP_WORK_FOLDERS=json.dumps({"default": shared_fallback, "other": shared_fallback}))
            def invoke(code, env=env):
                r = subprocess.run([nu, "--no-config-file", "-c", code], cwd=PROJECT,
                                   env=env, capture_output=True, text=True, timeout=30)
                self.assertEqual(r.returncode, 0, "isolated local path command failed; output suppressed")
                return r.stdout.strip()
            invoke("use scripts/modules/dotfiles.nu *; dotctl config local work-folder default --set " + json.dumps(str(actual)))
            lookup = "use scripts/modules/dotfiles.nu *; dotctl config local work-folder "
            self.assertEqual(invoke(lookup + "default"), str(actual))
            self.assertEqual(invoke(lookup + "other"), shared_fallback)
            # The existing CLI alias consumes the resolved default, not the peer's work folder.
            invoke("use scripts/modules/dotfiles.nu *; newproj generic example")
            self.assertTrue((actual / "example/README.md").exists())
            configs.append((file, file.read_bytes(), invoke, actual))

        self.put(self.settings / "home/private_dot_config/dotfiles/private_config.nuon.tmpl", configs[0][1])
        self.put(self.settings / "home/dot_ssh/private_config.local", b"UNAPPROVED-LOCAL-CONFIG\n")
        self.put(self.home / ".ssh/config.local", self.private_key)
        self.configure()
        first = self.backup()
        second_policy = self.root / "work-b.json"
        self.configure(policy=second_policy, home=home_b, device="device-b", settings=False)
        restored_b = self.restore("a-to-b", second_policy, "device-a")
        self.call("adopt", "--head", first, policy=second_policy)
        self.put(home_b / ".ssh/config", b"Host second.invalid\n")
        self.backup(second_policy)
        restored_a = self.restore("b-to-a", self.policy, "device-b")
        for restored in (restored_a, restored_b):
            self.assertTrue((restored / "shared/home/dot_example").exists())
            self.assertFalse(any(p.name.endswith(("config.local", "config.nuon.tmpl")) for p in restored.rglob("*")))
            self.assertFalse(any(str(actual_a).encode() in p.read_bytes() or str(actual_b).encode() in p.read_bytes()
                                 for p in restored.rglob("*") if p.is_file()))
        for file, expected, invoke, actual in configs:
            self.assertEqual(file.read_bytes(), expected)
            self.assertEqual(invoke(lookup + "default"), str(actual))

        # Existing local rollback copies must also leave config.local untouched.
        file, _, invoke, actual = configs[0]
        def run_local_backup(*args):
            env = dict(self.env, INITIAL_SETUP_HOME_OVERRIDE=str(self.home))
            r = subprocess.run([nu, "--no-config-file", "scripts/backup-local-config.nu", *args],
                               cwd=PROJECT, env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(r.returncode, 0, "synthetic backup CLI failed; diagnostic code: " +
                             (r.stderr.splitlines()[0] if r.stderr.startswith("Error: nu::") else "unknown"))

        run_local_backup("--label", "fixture-local", "--quiet")
        backups = self.home / ".config/dotfiles/local-backups"
        stored = next(backups.glob("*/files/machine-config.nuon"))
        self.assertNotIn(str(actual).encode(), stored.read_bytes())
        new_path = self.root / "local-changed-after-backup"
        invoke("use scripts/modules/dotfiles.nu *; dotctl config local work-folder default --set " + json.dumps(str(new_path)))
        run_local_backup("--restore-latest", "--force")
        self.assertEqual(invoke(lookup + "default"), str(new_path))
        self.assertFalse(any(str(new_path).encode() in p.read_bytes() for p in backups.rglob("machine-config.nuon")))

        # Simulate a supported old backup that still contains a peer's local record.
        stored.write_bytes(configs[1][1])
        manifest = stored.parents[1] / "manifest.nuon"
        fixture_env = dict(self.env, INITIAL_SETUP_HOME_OVERRIDE=str(self.home))
        rewrite = ('let p = ' + json.dumps(str(manifest)) + '; open --raw $p | from nuon | '
                   'upsert version 2 | to nuon | save --force $p')
        subprocess.run([nu, "--no-config-file", "-c", rewrite], cwd=PROJECT, env=fixture_env,
                       capture_output=True, check=True, timeout=30)
        run_local_backup("--restore-latest", "--force")
        self.assertEqual(invoke(lookup + "default"), str(new_path))
        self.assertNotIn(str(actual_b).encode(), file.read_bytes())

    def test_device_deletion_updates_latest_but_retains_historical_revision(self):
        self.configure()
        old = self.backup()
        (self.home / ".ssh/id_fixture").unlink()
        (self.home / ".ssh/id_fixture.pub").unlink()
        self.assertNotEqual(old, self.backup())
        latest = self.restore("after-delete")
        self.assertFalse((latest / "device/ssh/id_fixture").exists())
        prior = self.root / "before-delete"
        self.call("restore", "--destination", prior, "--revision", old, "--execute")
        self.assertTrue((prior / "device/ssh/id_fixture").exists())

    def test_rclone_config_requires_default_approved_xdg(self):
        self.configure()
        custom = dict(self.env, XDG_CONFIG_HOME=str(self.root / "custom-xdg"))
        self.call("backup", "--execute", env=custom, ok=False)
        self.assertIsNone(self.head())

    def test_insecure_approved_secret_prevents_publish(self):
        self.configure()
        (self.home / ".ssh/id_fixture").chmod(0o644)
        self.call("backup", "--execute", ok=False)
        self.assertIsNone(self.head())

    def test_migrate_requires_explicit_settings_scope(self):
        self.configure(settings=False)
        before = self.snapshot(self.store)
        self.call("migrate", "--execute", ok=False)
        self.assertEqual(before, self.snapshot(self.store))

    def test_new_unregistered_keys_in_approved_scope_are_automatically_included(self):
        self.configure()
        original_head = self.backup()
        new_key = self.private_key + b"UNREGISTERED\n"
        self.put(self.home / ".ssh/id_unregistered", new_key)
        self.put(self.home / ".ssh/id_unregistered.pub", b"ssh-ed25519 bmV3 new@invalid\n")
        self.put(self.home / "outside/id_not_approved", new_key)
        self.call("backup")
        self.assertEqual(original_head, self.head())
        self.assertNotEqual(original_head, self.backup())
        restored = self.restore("new-keys")
        self.assertEqual((restored / "device/ssh/id_unregistered").read_bytes(), new_key)
        self.assertTrue((restored / "device/ssh/id_unregistered.pub").exists())
        self.assertFalse(any(restored.rglob("id_not_approved")))

    def test_new_device_restore_explicit_selection_and_stale_adopt(self):
        self.configure()
        first = self.backup()
        home_b = self.root / "home-b"
        home_b.mkdir(mode=0o700)
        self.put(home_b / ".ssh/config", b"Host b.invalid\n  User device-b\n")
        self.put(home_b / ".config/rclone/rclone.conf", b"[b]\ntype = local\n")
        policy_b = self.root / "policy-b.json"
        self.configure(policy=policy_b, home=home_b, device="device-b")
        self.assertEqual(self.head(policy_b), first)
        # A joined device can explicitly recover A before it has a revision of its own.
        self.assert_bundle(self.restore("from-new-device", policy_b, "device-a"))
        self.call("backup", "--execute", policy=policy_b, ok=False)
        self.call("adopt", "--head", first, policy=policy_b)
        second = self.backup(policy_b)
        self.assertNotEqual(first, second)
        b_restore = self.restore("own-device-b", policy_b)
        self.assertEqual((b_restore / "device/ssh/config").read_bytes(),
                         (home_b / ".ssh/config").read_bytes())
        self.assertFalse((b_restore / "device/ssh/id_fixture").exists())
        self.assert_bundle(self.restore("explicit-a", policy_b, "device-a"))
        before = self.snapshot(self.store)
        self.call("backup", "--execute", ok=False)
        self.assertEqual(before, self.snapshot(self.store))
        self.call("adopt", "--head", second)
        self.backup()

    def test_reused_device_identifier_is_rejected(self):
        self.configure()
        self.backup()
        second_home = self.root / "home-impostor"
        second_home.mkdir(mode=0o700)
        self.put(second_home / ".ssh/config", b"Host impostor.invalid\n")
        before = self.snapshot(self.store)
        self.configure(policy=self.root / "impostor.json", home=second_home, ok=False)
        self.assertEqual(before, self.snapshot(self.store))

    def test_wrong_identity_cannot_read_or_restore_and_creates_no_output(self):
        self.configure()
        self.backup()
        bad_policy = self.root / "wrong-identity.json"
        before = self.snapshot(self.store)
        args = ["--policy", bad_policy, "configure", "--store", self.store,
                "--identity", self.other_identity, "--recipient", self.other_recipient,
                "--device", "wrong-device", "--home", self.home, "--settings", self.settings]
        configured = self.raw(args)
        destination = self.root / "wrong-identity-output"
        if configured.returncode == 0:
            self.call("status", policy=bad_policy, ok=False)
            self.call("restore", "--destination", destination, "--execute",
                      policy=bad_policy, ok=False)
        self.assertFalse(destination.exists())
        self.assertEqual(before, self.snapshot(self.store))

    def test_identity_and_recipient_mismatch_refuses_initialization(self):
        self.configure(recipient=self.other_recipient, ok=False)
        self.assertFalse(self.policy.exists())
        self.assertFalse(self.store.exists(), "invalid identity must not initialize a store")

    def test_restore_preview_existing_destination_and_unknown_devices(self):
        self.configure()
        self.backup()
        destination = self.root / "preview-output"
        self.call("restore", "--destination", destination)
        self.assertFalse(destination.exists())
        existing = self.root / "existing-output"
        self.put(existing / "sentinel", b"DO-NOT-OVERWRITE\n")
        before = self.snapshot(existing)
        self.call("restore", "--destination", existing, "--execute", ok=False)
        self.assertEqual(before, self.snapshot(existing))
        empty = self.root / "existing-empty"
        empty.mkdir(mode=0o700)
        self.call("restore", "--destination", empty, "--execute", ok=False)
        existing_file = self.root / "existing-file"
        self.put(existing_file, b"FILE-SENTINEL\n")
        self.call("restore", "--destination", existing_file, "--execute", ok=False)
        self.assertEqual(existing_file.read_bytes(), b"FILE-SENTINEL\n")
        for index, device in enumerate(("unknown-device", "../device-a", "/tmp/escape")):
            target = self.root / ("unknown-output-%d" % index)
            self.call("restore", "--destination", target, "--device", device,
                      "--execute", ok=False)
            self.assertFalse(target.exists())

    def test_source_directory_symlink_escape_is_not_followed(self):
        self.configure()
        self.backup()
        outside = self.root / "outside-authorized-root"
        self.put(outside / "dot_escape", b"ESCAPED-SYNTHETIC-SECRET\n")
        shutil.rmtree(self.settings / "home")
        (self.settings / "home").symlink_to(outside, target_is_directory=True)
        before = self.snapshot(self.store)
        result = self.raw(["--policy", self.policy, "backup", "--execute"])
        if result.returncode:
            self.assertEqual(before, self.snapshot(self.store))
        else:
            restored = self.restore("symlink-safe")
            self.assertFalse((restored / "shared/home/dot_escape").exists())
            for path in restored.rglob("*"):
                if path.is_file():
                    self.assertFalse(b"ESCAPED-SYNTHETIC-SECRET" in path.read_bytes())

    def test_home_override_is_test_mode_only(self):
        env = self.env.copy()
        env.pop("INITIAL_SETUP_TEST_MODE", None)
        args = ["configure", "--store", self.store, "--identity", self.identity,
                "--recipient", self.recipient, "--device", "device-a",
                "--home", self.home, "--settings", self.settings]
        self.call(*args, env=env, ok=False)
        self.assertFalse(self.store.exists())
        self.assertFalse(self.policy.exists())


if __name__ == "__main__":
    unittest.main()
