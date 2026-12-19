"""Read-only installed-Sabre regression, using synthetic inputs only."""
import base64
import importlib.machinery
import importlib.util
import json
from pathlib import Path
import sys
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
loader = importlib.machinery.SourceFileLoader('ncsync', str(ROOT / 'nextcloud-sync'))
spec = importlib.util.spec_from_loader(loader.name, loader)
sync = importlib.util.module_from_spec(spec)
loader.exec_module(sync)
c = json.loads((ROOT / 'config.json').read_text())

def describe(data):
    return sync.worker(c['target'], {'action': 'analyze', 'data': base64.b64encode(data.encode()).decode()})['description']

first = 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//NCSync//EN\r\nBEGIN:VEVENT\r\nUID:123\r\nDTSTART:20260101T120000Z\r\nSUMMARY:A long \r\n title\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n'
second = 'BEGIN:VCALENDAR\nPRODID:-//NCSync//EN\nVERSION:2.0\nBEGIN:VEVENT\nSUMMARY:A long title\nDTSTART:20260101T120000Z\nUID:123\nEND:VEVENT\nEND:VCALENDAR\n'
a,b = describe(first), describe(second)
assert a['hash'] != b['hash'] and a['semantic_hash'] == b['semantic_hash']
assert a['uids'] == ['123']
card = 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:regression\r\nFN:Test\r\nitem1.EMAIL:test@example.invalid\r\nPHOTO;ENCODING=b;TYPE=PNG:iVBORw0KGgo=\r\nEND:VCARD\r\n'
a,b = describe(card), describe(card.replace('item1.EMAIL','item2.EMAIL'))
assert a['semantic_hash'] != b['semantic_hash'], 'vCard field grouping was ignored'
assert a['counts']['VCARD'] == 1
sync.save_private(ROOT / 'reports' / 'canonical-regression.json', {'ok': True, 'checks': ['line endings', 'folding', 'property order', 'numeric UID string', 'vCard field grouping', 'embedded binary photo']})
print('Installed Sabre canonical regression: 6 checks passed; no writes.')
