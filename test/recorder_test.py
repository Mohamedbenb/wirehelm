import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from assets.desktop import recorder as r


class RecorderTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = patch.object(r, 'ROOT', Path(tmp.name))
        root.start()
        self.addCleanup(root.stop)
        self.db = r.database()
        self.addCleanup(self.db.close)

    def sample(self, t, **kw):
        return dict(dict(t=t, boot='a', ram=40, cpu=30, temperature=None,
                         errors=800, gpu=None, disk=40), **kw)

    def test_incidents(self):
        old = {}
        for s in [self.sample(10), self.sample(40, errors=801, ram=91),
                  self.sample(70, errors=801, ram=95), self.sample(100, boot='b')]:
            r.record(self.db, s, old, r.DEFAULT, [])
            old = s
        self.assertCountEqual([x[0] for x in self.db.execute('select label from events')],
                              ['Btrfs error counter increased', 'Memory threshold reached', 'New boot detected'])

    def test_retention_and_migration(self):
        for t in [1, 1000000]:
            r.record(self.db, self.sample(t), {}, r.DEFAULT, [(t,'test')])
        for table in ['events','metrics','samples']:
            self.assertEqual(self.db.execute('select t from '+table).fetchall(), [(1000000,)])
        self.db.executescript('drop table metrics; pragma user_version=1;')
        db = r.database()
        self.addCleanup(db.close)
        self.assertEqual(db.execute('select ram from metrics').fetchone()[0],40)

    def test_settings(self):
        with self.assertRaises(ValueError):
            r.configure(self.db, r.DEFAULT | {'interval':0})
        r.configure(self.db, r.DEFAULT | {'days':3})
        self.assertEqual(r.config(self.db)['days'],3)

    def test_process_identity(self):
        if not hasattr(os,'pidfd_open'):
            self.skipTest('requires Linux pidfd')
        with subprocess.Popen(['sleep','15']) as child:
            try:
                start = int(Path(f'/proc/{child.pid}/stat').read_text().split()[21])
                with self.assertRaises(ValueError):
                    r.terminate(child.pid,start+1)
                self.assertIsNone(child.poll())
                r.terminate(child.pid,start)
                self.assertEqual(child.wait(timeout=2),-15)
            finally:
                if child.poll() is None:
                    child.kill()

    def test_no_journal_text_retained(self):
        line='{"__REALTIME_TIMESTAMP":"2000000","MESSAGE":"Out of memory: Killed process sensitive"}'
        with patch.object(r,'optional',return_value=line):
            self.assertEqual(r.journal(1,3),[(2,'Out of memory event')])

    def test_gpu(self):
        with patch.object(Path,'exists',return_value=True), patch.object(r,'optional',return_value='22, 43.94, 1100, 12288'):
            self.assertEqual(r.graphics(),[22,44,1100,12288])

    def test_service_input(self):
        with self.assertRaises(ValueError):
            r.request(dict(action='logs',unit='--all.service'))

    def test_readonly_report(self):
        with patch.object(r,'graphics',return_value=None):
            data=r.report(self.db,1)
        self.assertIn('available',data['sample'])
        self.assertEqual(r.latest(self.db),{})
