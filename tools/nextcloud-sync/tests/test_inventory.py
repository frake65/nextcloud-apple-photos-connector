import importlib.machinery
import importlib.util
import json
from pathlib import Path
import stat
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import subprocess
import tempfile
import unittest
from types import SimpleNamespace
import copy
import engine
from unittest.mock import patch

loader = importlib.machinery.SourceFileLoader('sync_inventory', str(Path(__file__).resolve().parents[1] / 'nextcloud-sync'))
spec = importlib.util.spec_from_loader(loader.name, loader)
sync = importlib.util.module_from_spec(spec)
loader.exec_module(sync)


class InventoryTests(unittest.TestCase):
    def setUp(self):
        self.endpoint = {'ssh_host': 'test-alias', 'user': 'Frank'}

    def test_strict_host_verification_and_safe_remote_quoting(self):
        self.endpoint['user'] = 'Frank; touch /tmp/unsafe'
        command = sync.remote_command(self.endpoint)
        self.assertIn('StrictHostKeyChecking=yes', command)
        self.assertIn("'NCSYNC_USER=Frank; touch /tmp/unsafe'", command[-1])
        self.assertIn('BatchMode=yes', command)

    def test_reject_option_injection(self):
        self.endpoint['ssh_host'] = '-oProxyCommand=unsafe'
        with self.assertRaises(ValueError):
            sync.remote_command(self.endpoint)

    def test_private_atomic_report(self):
        with tempfile.TemporaryDirectory() as directory:
            report = Path(directory) / 'report.json'
            report.write_text('old')
            report.chmod(0o644)
            sync.save_private(report, {'complete': True})
            self.assertEqual(stat.S_IMODE(report.stat().st_mode), 0o600)
            self.assertTrue(json.loads(report.read_text())['complete'])
            self.assertEqual(len(list(Path(directory).iterdir())), 1)

    @patch.object(sync.subprocess, 'run')
    def test_failed_probe_does_not_persist_stderr(self, run):
        run.return_value = subprocess.CompletedProcess([], 255, b'', b'private credentials')
        result = sync.probe(self.endpoint)
        self.assertFalse(result['ok'])
        self.assertNotIn('private credentials', json.dumps(result))

    @patch.object(sync.subprocess, 'run')
    def test_partial_inventory_is_not_success(self, run):
        run.return_value = subprocess.CompletedProcess([], 0, b'{"format":1,"errors":[]}', b'')
        self.assertFalse(sync.probe(self.endpoint)['ok'])

    @patch.object(sync, 'run_sync', return_value=0)
    def test_inventory_rejects_apply(self, run):
        with self.assertRaises(SystemExit):
            sync.main(['inventory', '--apply'])
        run.assert_not_called()

    def test_production_apply_requires_release_after_reviewable_plan(self):
        def snapshot(identity, cid, name):
            return {'identity': identity, 'seconds': 1, 'wire_bytes': 100, 'api_fingerprint': 'api',
                    'version': [35, 0, 3, 0], 'collections': {'calendars': [
                        {'id': cid, 'uri': 'migrated-frank', 'name': name, 'color': None,
                         'components': ['VEVENT'], 'objects': []}], 'addressbooks': []}}
        source, target = snapshot('source', '7', 'Frank '), snapshot('target', '16', 'migrated-frank')
        config = {'source': {'side': 'source'}, 'target': {'side': 'target'},
                  'source_identity': 'source', 'target_identity': 'target', 'production_approved': False,
                  'mappings': [{'kind': 'calendars', 'source_id': '7', 'source_uri': 'migrated-frank',
                                'target_id': '16', 'target_uri': 'migrated-frank', 'reviewed': True}]}
        with tempfile.TemporaryDirectory() as directory:
            args = SimpleNamespace(command='all', apply=True, config=Path(directory)/'config.json', report=Path(directory)/'report.json')
            with patch.object(sync, 'worker', side_effect=[source, target]) as worker:
                with self.assertRaises(engine.SyncError):
                    sync.run_sync(args, config)
                self.assertEqual(worker.call_count, 2)
                self.assertTrue(all(c.args[1]['action'] == 'snapshot' for c in worker.call_args_list))
            plan = json.loads(args.report.read_text())
            self.assertEqual(plan['operations'][0]['name'], 'Frank ')

    def test_empty_php_created_array_normalized_and_remote_watchdog(self):
        def fake_run(command, **kwargs):
            self.assertIn('timeout 570 php', command[-1])
            kwargs['stdout'].write(b'{"type":"applied","created":[],"writes":0}\n')
            return subprocess.CompletedProcess(command, 0)
        with patch.object(sync.subprocess, 'run', side_effect=fake_run):
            result = sync.worker(self.endpoint, {'action': 'apply'})
        self.assertEqual(result['created'], {})

    @patch.object(sync.subprocess, 'run', side_effect=subprocess.TimeoutExpired('ssh', 180))
    def test_timeout(self, run):
        self.assertFalse(sync.probe(self.endpoint)['ok'])


if __name__ == '__main__':
    unittest.main()
