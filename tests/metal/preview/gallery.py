"""Assemble the local side-by-side viewer from preview test output."""
from pathlib import Path
import sys
import json

root=Path(sys.argv[1])
items=json.loads((root/'frames'/'results.json').read_text())
items.sort(key=lambda row:row['id'])
assert [row['id'] for row in items] == list(range(1,22))
for item in items:
    hashes=item.pop('hashes')
    assert len(set(hashes))==6
    for i in range(6):
        file=root/'frames'/f"{item['id']}-{i}.png"
        assert file.read_bytes()[:8]==b"\x89PNG\r\n\x1a\n"
data=json.dumps(items,ensure_ascii=False).replace('<',r'\u003c')
html=Path(__file__).with_name('compare.html').read_text().replace('__PROFILES__',data)
(root/'门架光影对照.html').write_text(html)
