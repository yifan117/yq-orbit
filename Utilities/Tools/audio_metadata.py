"""Check Swift action contracts before copying Xcode metadata into a bundle."""
import hashlib
import json
import re
import shutil
import sys
from pathlib import Path

SOURCE = Path(__file__).resolve().parents[1] / 'Sources/YQUtilities/Services/Audio/OrbitAudioAutomation.swift'
FILES = {'extract.actionsdata', 'version.json'}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def verify(folder):
    require(not folder.is_symlink() and {p.name for p in folder.iterdir()} == FILES,
            'Unexpected Shortcuts metadata contents')
    for path in folder.iterdir():
        require(not path.is_symlink() and path.is_file() and 0 < path.stat().st_size < 4_194_304,
                'Invalid Shortcuts metadata file')
    require(json.loads((folder / 'version.json').read_bytes()).get('version'), 'Missing metadata version')
    data = json.loads((folder / 'extract.actionsdata').read_bytes())
    source = SOURCE.read_text()
    actions = dict(re.findall(r'struct (Orbit\w+Intent): AppIntent \{(.*?)\n\}', source, re.S))
    enums = dict(re.findall(r'enum (Orbit\w+): String, AppEnum \{\s*case ([^\n]+)', source))
    require(len(actions) == 24 and set(actions) == set(data['actions']), 'Unexpected Shortcuts action set')
    require(len(enums) == len(data['enums']) == 4, 'Expected four audio option lists')
    for key, body in actions.items():
        item = data['actions'][key]
        title = re.search(r'title: LocalizedStringResource = "([^"]+)"', body)[1]
        params = re.findall(r'@Parameter\(.*?\) var (\w+):', body)
        require(item['identifier'] == key and item['fullyQualifiedTypeName'] == 'YQUtilities.' + key
                and item['title']['key'] == title and item['isDiscoverable']
                and bool(item.get('openAppWhenRun')) == ('openAppWhenRun = true' in body)
                and [p['name'] for p in item.get('parameters', [])] == params
                and bool(item.get('outputType')) == ('ReturnsValue<' in body), 'Stale action ' + key)
    options = {e['identifier']: [c['identifier'] for c in e['cases']] for e in data['enums']}
    require(options == {k: [v.strip() for v in line.split(',')] for k, line in enums.items()},
            'Stale audio options')
    print('Verified 24 audio actions and four option lists')


def package(mode, src, dest, bundle):
    require(mode in ('export', 'import'), 'Expected export or import')
    metadata = src if mode == 'export' else src / 'Metadata.appintents'
    verify(metadata)
    fingerprint = {'bundle': bundle, 'source': hashlib.sha256(SOURCE.read_bytes()).hexdigest()}
    if mode == 'import':
        require(json.loads((src / 'source.json').read_text()) == fingerprint,
                'Metadata was built for different action source or app')
    dest.mkdir(parents=True, exist_ok=True)
    target = dest / 'Metadata.appintents'
    target.mkdir()
    for name in FILES:
        shutil.copyfile(metadata / name, target / name)
    if mode == 'export':
        (dest / 'source.json').write_text(json.dumps(fingerprint))


if __name__ == '__main__':
    if sys.argv[1] == 'verify':
        verify(Path(sys.argv[2]))
    else:
        package(sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4])
