"""Run against the Xcode export before signing or uploading it."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Tools'))
from audio_metadata import package, verify

root = Path(sys.argv.pop(1))
bundle = 'com.yqsoftware.utilities'


class AudioMetadata(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.dest = Path(work.name)
        package('import', root, self.dest, bundle)
        self.metadata = self.dest / 'Metadata.appintents'
        self.actions = self.metadata / 'extract.actionsdata'

    def corrupt(self, edit):
        data = json.loads(self.actions.read_bytes())
        edit(data)
        self.actions.write_text(json.dumps(data))
        with self.assertRaises(ValueError):
            verify(self.metadata)

    def test_missing_action(self):
        self.corrupt(lambda data: data['actions'].pop('OrbitSetAudioDeviceIntent'))

    def test_wrong_options(self):
        self.corrupt(lambda data: data['enums'][0]['cases'].pop())

    def test_missing_parameter(self):
        self.corrupt(lambda data: data['actions']['OrbitSetAudioVolumeIntent']['parameters'].pop())

    def test_extra_payload(self):
        (self.metadata / 'unexpected').touch()
        with self.assertRaises(ValueError):
            verify(self.metadata)

    def test_symlink(self):
        self.actions.unlink()
        self.actions.symlink_to(root.resolve() / 'Metadata.appintents/extract.actionsdata')
        with self.assertRaises(ValueError):
            verify(self.metadata)

    def test_stale_source(self):
        (self.dest / 'source.json').write_text('{}')
        with self.assertRaises(ValueError):
            package('import', self.dest, self.dest / 'child', bundle)

    def test_wrong_bundle(self):
        with self.assertRaises(ValueError):
            package('import', root, self.dest / 'dev', bundle + '.dev')

    def test_round_trip(self):
        target = self.dest / 'export'
        package('export', self.metadata, target, bundle)
        for name in ['source.json', 'Metadata.appintents/version.json', 'Metadata.appintents/extract.actionsdata']:
            self.assertEqual((target/name).read_bytes(), (root/name).read_bytes())


if __name__ == '__main__':
    unittest.main()
