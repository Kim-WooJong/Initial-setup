#!/usr/bin/env python3
"""Offline SSH auto-scope regression tests (python3 scripts/tests/ssh-auto-scope-test.py -v)."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import unittest


PROJECT = Path(__file__).resolve().parents[2]
DOTFILES = 'use scripts/modules/dotfiles.nu *; '
SSH = 'use scripts/modules/ssh-key-sync.nu *; '
CONFIG = 'dotctl config ssh'


def snapshot(root):
    """Compare paths, modes and file bytes/mtimes without dumping any contents."""
    result = {}
    for path in sorted(root.rglob('*')):
        info = path.lstat()
        if path.is_symlink():
            value = ('link', os.readlink(path))
        elif path.is_file():
            value = ('file', hashlib.sha256(path.read_bytes()).hexdigest(), info.st_mtime_ns)
        else:
            value = ('directory',)
        result[str(path.relative_to(root))] = (stat.S_IMODE(info.st_mode), value)
    return result


class SSHAutoScope(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tools = {}
        for tool in ('nu', 'age', 'age-keygen', 'ssh-keygen'):
            found = shutil.which(tool)
            if found is None:
                raise unittest.SkipTest(f'{tool} is required (no mocked fallback)')
            cls.tools[tool] = os.path.abspath(found)

    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='ssh-auto-scope-')
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        self.source = self.base / 'legacy source'
        self.source.mkdir(mode=0o700)
        self.put(self.source / '.chezmoiroot', b'home\n')
        (self.source / 'home').mkdir(mode=0o700)
        self.homes = {name: self.base / name for name in ('machine-a', 'machine-b')}
        self.secrets = [b'SYNTHETIC-UNRELATED-SSH-CONFIG-CANARY']
        for home in self.homes.values():
            (home / '.ssh').mkdir(parents=True, mode=0o700)
        self.identity = self.state('machine-a') / 'age/identity.txt'
        self.identity.parent.mkdir(parents=True, mode=0o700)
        self.command('machine-a', 'age-keygen', '-o', self.identity)
        self.identity.chmod(0o600)
        self.secrets.extend(line for line in self.identity.read_bytes().splitlines()
                            if line.startswith(b'AGE-SECRET-KEY-'))
        self.recipient = self.command('machine-a', 'age-keygen', '-y', self.identity).stdout.decode().strip()
        self.assertTrue(self.recipient.startswith('age1'))
        for machine, home in self.homes.items():
            state = self.state(machine)
            identity = state / 'age/identity.txt'
            if identity != self.identity:
                self.put(identity, self.identity.read_bytes())
            self.record(state / 'config.nuon', {
                'schema_version': int((PROJECT / 'SCHEMA_VERSION').read_text()),
                'app_version': (PROJECT / 'VERSION').read_text().strip(),
                'tools_root': str(PROJECT), 'data_root': str(self.source),
                'machine': {'name': home.name},
                'local': {'unrelated_fixture': 'leave-me-alone'},
            })
            self.record(state / 'vault.nuon', {
                'schema_version': 2, 'identity': str(identity),
                'recipients': [self.recipient], 'entries': [],
            })

    def state(self, machine):
        return self.homes[machine] / '.config/dotfiles'

    @staticmethod
    def put(path, contents):
        path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        path.write_bytes(contents)
        path.chmod(0o600)

    def record(self, path, value):
        # JSON records of these types are also valid NUON.
        self.put(path, json.dumps(value).encode())

    def environment(self, machine):
        home = str(self.homes[machine])
        # Allowlist: no inherited shell configuration, cloud/provider overrides,
        # SSH agent, age plugins, proxy configuration, or live XDG paths.
        path = os.pathsep.join(dict.fromkeys(
            [*(str(Path(p).parent) for p in self.tools.values()), os.defpath]
        ))
        return {
            'PATH': path, 'HOME': home, 'USERPROFILE': home,
            'XDG_CONFIG_HOME': home + '/.config', 'XDG_DATA_HOME': home + '/.local/share',
            'XDG_CACHE_HOME': home + '/.cache', 'TMPDIR': str(self.base),
            'INITIAL_SETUP_TEST_MODE': '1', 'INITIAL_SETUP_HOME_OVERRIDE': home,
            'NO_COLOR': '1', 'LC_ALL': 'C',
        }

    def command(self, machine, tool, *args, check=True, label=None):
        result = subprocess.run([self.tools[tool], *map(str, args)], cwd=PROJECT,
                                env=self.environment(machine), capture_output=True, timeout=20)
        if check:
            self.assertEqual(result.returncode, 0, f'{label or tool} failed; output suppressed')
        return result

    def nu(self, machine, code, *, check=True, label):
        result = self.command(machine, 'nu', '--no-config-file', '-c', code,
                              check=False, label=label)
        for stream in (result.stdout, result.stderr):
            for token in self.secrets:
                # Do not put private data into assertion diagnostics.
                self.assertFalse(token in stream, f'{label} leaked secret material')
        if check:
            self.assertEqual(result.returncode, 0, f'{label} failed; output suppressed')
        return result

    def config(self, machine, flags=''):
        result = self.nu(machine, DOTFILES + CONFIG + flags + ' | to json --raw',
                         label=CONFIG + flags)
        return self.parse_record(result.stdout, CONFIG + flags)

    def machine_config(self, machine):
        result = self.nu(machine, 'open ' + json.dumps(str(self.state(machine) / 'config.nuon'))
                         + ' | to json --raw', label='read machine config')
        return self.parse_record(result.stdout, 'machine config')

    def parse_record(self, data, label):
        try:
            payload = json.loads(data)
        except ValueError:
            self.fail(f'{label} did not return JSON; output suppressed')
        self.assertIsInstance(payload, dict)
        return payload

    def components(self, machine):
        result = self.nu(machine, SSH + 'ssh-local-components | to json --raw',
                         label='ssh-local-components')
        return self.parse_record(result.stdout, 'ssh-local-components')

    def capture(self, machine, *, check=True):
        return self.nu(machine, SSH + 'capture-ssh-keys ' + json.dumps(str(self.source)),
                       check=check, label='capture-ssh-keys')

    def key(self, machine, name):
        target = self.homes[machine] / '.ssh' / name
        target.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.command(machine, 'ssh-keygen', '-q', '-t', 'ed25519', '-N', '',
                     '-C', 'synthetic-fixture', '-f', target)
        # Track all base64 body lines, even if only part of the file is leaked.
        self.secrets.extend(target.read_bytes().splitlines()[1:-1])
        return target

    def assert_cipher(self, name, key):
        path = self.source / 'secrets/ssh' / (name + '.age')
        self.assertTrue(path.is_file() and not path.is_symlink())
        self.assertTrue(path.read_bytes().startswith(b'age-encryption.org/v1\n'))
        result = self.command('machine-a', 'age', '--decrypt', '--identity', self.identity, path)
        self.assertTrue(result.stdout == key.read_bytes(), 'decrypted key differs from fixture')

    def assert_source_files(self, *names):
        self.assertEqual(
            {str(p.relative_to(self.source)) for p in self.source.rglob('*')
             if p.is_file() or p.is_symlink()},
            {'.chezmoiroot', *(f'secrets/ssh/{name}.age' for name in names)},
        )

    def test_opt_in_preview_capture_and_disable(self):
        machine = 'machine-a'
        home = self.homes[machine]
        first = self.key(machine, 'fixture_initial')
        second = self.key(machine, 'fixture_second')
        self.key(machine, 'id.initial-setup-ssh-stale')
        self.key(machine, 'id.ssh-recover-stale')
        self.key(machine, 'fixture.tmp-stale')
        nested = self.key(machine, 'nested/fixture_nested')
        (home / '.ssh/fixture_symlink').symlink_to(nested)
        (home / '.ssh/fixture_alias').symlink_to(first)
        os.link(nested, home / '.ssh/fixture_hardlink')
        self.put(home / '.ssh/config.local', b'# ' + self.secrets[0] + b'\nHost fixture.invalid\n')
        self.put(home / '.ssh/known_hosts', b'# Synthetic known_hosts\n')
        original_config = self.machine_config(machine)
        initial_home = snapshot(home)
        initial_source = snapshot(self.source)

        status = self.config(machine)
        self.assertIs(status.get('enabled'), False)
        self.assertNotIn('eligible_count', status, 'status must not scan for keys')
        self.assertEqual(self.components(machine), {}, 'default must not discover unregistered keys')
        preview = self.config(machine, ' --preview')
        self.assertIs(preview.get('enabled'), False)
        self.assertEqual(preview.get('eligible_count'), 2)
        for name in ('fixture_initial', 'fixture_second', 'fixture_nested', 'fixture_symlink',
                     'fixture_alias', 'fixture_hardlink'):
            self.assertFalse(name in json.dumps(preview), 'preview disclosed a filename')
        self.capture(machine)
        self.assertEqual(snapshot(home), initial_home, 'default/status/preview changed local files')
        self.assertEqual(snapshot(self.source), initial_source, 'default/status/preview changed the source')

        peer = snapshot(self.homes['machine-b'])
        self.assertIs(self.config(machine, ' --enable-auto').get('enabled'), True)
        self.assertEqual(snapshot(self.homes['machine-b']), peer, 'opt-in modified the peer')
        self.assertEqual(snapshot(self.source), initial_source, 'opt-in must not capture or publish')
        enabled_config = self.machine_config(machine)
        self.assertIsInstance(enabled_config.get('local', {}).pop('ssh_auto_scope', None), dict,
                              'opt-in must persist policy under config.local')
        self.assertEqual(enabled_config, original_config, 'opt-in changed unrelated config')
        self.assertEqual(set(self.components(machine)), {'ssh:fixture_initial', 'ssh:fixture_second'})
        self.capture(machine)
        self.assert_source_files('fixture_initial', 'fixture_second')
        self.assert_cipher('fixture_initial', first)
        self.assert_cipher('fixture_second', second)

        later = self.key(machine, 'fixture_later')
        before_later = snapshot(self.source)
        self.assertEqual(set(self.components(machine)),
                         {'ssh:fixture_initial', 'ssh:fixture_second', 'ssh:fixture_later'})
        self.capture(machine)
        self.assert_source_files('fixture_initial', 'fixture_second', 'fixture_later')
        self.assert_cipher('fixture_later', later)
        captured = snapshot(self.source)
        for old in ('fixture_initial', 'fixture_second'):
            name = f'secrets/ssh/{old}.age'
            self.assertEqual(captured[name], before_later[name], 'unchanged key was re-encrypted')
        self.capture(machine)
        self.assertEqual(snapshot(self.source), captured, 'unchanged capture rewrote the source')

        self.assertIs(self.config(machine, ' --disable-auto').get('enabled'), False)
        self.assertIs(self.config(machine).get('enabled'), False)
        self.assertEqual(snapshot(self.source), captured, 'disable must not remove captured keys')
        self.assertEqual(self.machine_config(machine), original_config, 'disable changed unrelated config')
        self.key(machine, 'fixture_after_disable')
        self.assertNotIn('ssh:fixture_after_disable', self.components(machine))
        self.capture(machine)
        self.assertEqual(snapshot(self.source), captured, 'disable did not stop new admissions')

    @unittest.skipIf(os.name == 'nt', 'POSIX mode fixture does not validate Windows ACLs')
    def test_publicly_readable_private_key_cannot_be_auto_published(self):
        machine = 'machine-a'
        path = self.key(machine, 'id_bad_mode_fixture')
        self.config(machine, ' --enable-auto')
        path.chmod(0o644)
        result = self.capture(machine, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b'owner-only permissions', result.stderr)
        self.assertFalse((self.source / 'secrets/ssh/id_bad_mode_fixture.age').exists())

    def test_changed_vault_recipients_require_scope_reapproval(self):
        machine = 'machine-a'
        self.key(machine, 'id_changed_scope_fixture')
        self.config(machine, ' --enable-auto')
        new_identity = self.base / 'alternate-identity'
        self.command(machine, 'age-keygen', '-o', new_identity)
        new_recipient = self.command(machine, 'age-keygen', '-y', new_identity).stdout.decode().strip()
        self.record(self.state(machine) / 'vault.nuon', {
            'schema_version': 2, 'identity': str(self.identity),
            'recipients': [self.recipient, new_recipient], 'entries': [],
        })
        result = self.capture(machine, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b'recipients changed', result.stderr)
        self.assertFalse((self.source / 'secrets/ssh/id_changed_scope_fixture.age').exists())

    def test_plaintext_managed_ssh_target_is_rejected(self):
        if not shutil.which('chezmoi'):
            self.skipTest('chezmoi is required to check managed targets')
        machine = 'machine-a'
        path = self.key(machine, 'new_fixture_key')
        self.config(machine, ' --enable-auto')
        code = SSH + 'assert-auto-ssh-not-managed ' + json.dumps(str(self.source))
        self.nu(machine, code, label='no overlapping target')
        managed = self.source / 'home/dot_ssh/private_new_fixture_key'
        self.put(managed, b'Nonsecret source placeholder only\n')
        result = self.nu(machine, code, check=False, label='reject plaintext target')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b'also managed as a chezmoi target', result.stderr)
        self.assertTrue(path.is_file())
        self.assertFalse((self.source / 'secrets/ssh/new_fixture_key.age').exists())

    def test_second_machine_same_name_does_not_replace_existing_ciphertext(self):
        name = 'fixture_shared_name'
        first = self.key('machine-a', name)
        peer = self.key('machine-b', name)
        self.assertFalse(first.read_bytes() == peer.read_bytes(), 'collision fixture keys must differ')
        self.config('machine-a', ' --enable-auto')
        self.capture('machine-a')
        self.assertEqual(self.components('machine-b'), {}, 'opt-in must not follow shared ciphertext')
        before = snapshot(self.source)
        peer_key = hashlib.sha256(peer.read_bytes()).digest()
        self.config('machine-b', ' --enable-auto')
        self.assertEqual(snapshot(self.source), before)
        result = self.capture('machine-b', check=False)
        if result.returncode:
            # Both a deliberate skip and an explicit conflict refusal are safe.
            diagnostic = (result.stdout + result.stderr).lower()
            self.assertTrue(b'conflict' in diagnostic or b'collision' in diagnostic,
                            'capture failed for a reason other than key collision; output suppressed')
        self.assertEqual(snapshot(self.source), before, 'peer collision rewrote published ciphertext')
        self.assertTrue(hashlib.sha256(peer.read_bytes()).digest() == peer_key,
                        'peer collision also changed the local key')
        self.assert_cipher(name, first)
        excluded = self.config('machine-b', ' --exclude ' + name)
        self.assertEqual(excluded['locally_excluded'], 1)
        self.assertNotIn('ssh:' + name, self.components('machine-b'))
        self.capture('machine-b')
        self.nu('machine-b', SSH + 'prepare-ssh-restore ' + json.dumps(str(self.source)),
                label='excluded key is not staged for restore')
        self.assertEqual(snapshot(self.source), before, 'local exclusion changed the published ciphertext')
        self.assertEqual(hashlib.sha256(peer.read_bytes()).digest(), peer_key, 'local exclusion changed the peer key')
        self.assertEqual(self.config('machine-b', ' --include ' + name)['locally_excluded'], 0)
        self.assertNotEqual(self.capture('machine-b', check=False).returncode, 0)
        self.assertEqual(snapshot(self.source), before)


if __name__ == '__main__':
    unittest.main()
