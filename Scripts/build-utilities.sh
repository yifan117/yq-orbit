#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
(cd Utilities && YQ_BUILD_JOBS="${YQ_BUILD_JOBS:-4}" ./build.sh)
mkdir -p .build
catalog=$(mktemp .build/utilities-catalog.XXXXXXXX)
trap 'rm -f "$catalog"' EXIT
Utilities/build/OrbitUtilities --orbit-catalog > "$catalog"
python3 - "$catalog" <<'PY'
import json,sys,re,pathlib
rows=json.load(open(sys.argv[1]))
source=pathlib.Path('Utilities/Sources/YQUtilities/Core/FeatureCatalog.swift').read_text().split('enum AppFeature:')[1].split('/// Hub sections')[0]
source=re.sub(r'//[^\n]*','',source)
ids=[]
for group in re.findall(r'case\s+(.*?)(?=\n\s*case|\n\s*\})',source,re.S):
 ids.extend(x.strip() for x in group.replace('\n',' ').split(','))
ids=[name for name in ids if not name.startswith('notch')]
assert len(rows)==len(ids)==len({r['id'] for r in rows})
assert {r['id'] for r in rows}==set(ids)
assert all(all(r.get(k) for k in ['id','title','group','detail','symbol']) for r in rows)
print(f'Validated {len(rows)} selectable capabilities')
PY
mv "$catalog" Resources/UtilitiesCatalog.json
