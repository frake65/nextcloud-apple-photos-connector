"""Pure planning and strict bulk protocol helpers; no implicit collection adoption."""
import base64
import hashlib
import json
import subprocess
import time
from collections import Counter
from pathlib import Path


class SyncError(Exception):
    pass


def snapshot_rows(rows):
    header = None
    collections = {'calendars': [], 'addressbooks': []}
    index = {}
    total = 0
    complete = False
    for row in rows:
        if complete:
            raise SyncError('Data after completion marker')
        kind = row.get('type')
        if kind == 'header':
            if header or row.get('format') != 1:
                raise SyncError('Invalid snapshot header')
            header = row
        elif kind == 'collection' and header:
            key = (row['kind'], row['id'])
            if key in index:
                raise SyncError('Duplicate collection identity')
            c = dict(row, objects=[])
            index[key] = c
            collections[row['kind']].append(c)
        elif kind == 'object' and header:
            key = (row['kind'], row['collection'])
            if key not in index:
                raise SyncError('Object before collection')
            if any(o['uri'] == row['uri'] for o in index[key]['objects']):
                raise SyncError('Duplicate resource URI')
            if 'data' in row:
                data = base64.b64decode(row['data'], validate=True)
                if hashlib.sha256(data).hexdigest() != row['hash']:
                    raise SyncError('Resource checksum mismatch')
            index[key]['objects'].append(row)
            total += 1
        elif kind == 'complete' and header:
            if row['objects'] != total:
                raise SyncError('Snapshot count mismatch')
            complete = True
        else:
            raise SyncError('Unexpected snapshot record')
    if not complete or not header:
        raise SyncError('Incomplete snapshot; cannot authorize absence/deletion')
    return dict(header, collections=collections, object_count=total)


def fingerprint(c):
    # Match PHP JSON encoding, preserving string IDs, UTF-8 and ordered keys.
    objects = {o['uri']: o['hash'] for o in sorted(c['objects'], key=lambda o: o['uri'])}
    # Empty PHP associative array serializes as [], not {}.
    value = [c['id'], c['uri'], c['name'], c['color'], c['components'], c.get('timezone'), objects or []]
    return hashlib.sha256(json.dumps(value, separators=(',', ':'), ensure_ascii=False).encode()).hexdigest()


def build_plan(source, target, config, scope='all', allow_unreviewed=False):
    if source['identity'] == target['identity']:
        raise SyncError('Source and target identities must differ')
    if config.get('source_identity') != source['identity'] or config.get('target_identity') != target['identity']:
        raise SyncError('Instance identities not pinned to reviewed snapshot')
    kinds = ['calendars', 'addressbooks'] if scope == 'all' else ['addressbooks' if scope == 'contacts' else 'calendars']
    operations, conditions, differences, mapping_report = [], [], [], []
    mapped_targets = set()
    mapping_reviews = []
    mappings = config.get('mappings', [])
    for kind in kinds:
        sources = {c['id']: c for c in source['collections'][kind]}
        targets = {c['id']: c for c in target['collections'][kind]}
        covered = set()
        for m in mappings:
            if m['kind'] != kind:
                continue
            sid, tid = m['source_id'], m.get('target_id')
            if sid in covered:
                raise SyncError('Source mapped more than once')
            covered.add(sid)
            if not m.get('reviewed'):
                if not allow_unreviewed:
                    raise SyncError('Mapping requires explicit review: ' + kind + '/' + sid)
                mapping_reviews.append({'kind': kind, 'source_id': sid, 'target_uri': m['target_uri']})
            if tid is not None:
                if (kind, tid) in mapped_targets:
                    raise SyncError('Target mapped more than once')
                mapped_targets.add((kind, tid))
            c, t = sources.get(sid), targets.get(tid)
            uri = m['target_uri']
            if t and t['uri'] != uri:
                raise SyncError('Target ID/URI identity mismatch')
            if tid is not None and not t and c is not None:
                raise SyncError('Mapped target disappeared; do not silently recreate')
            if not c:
                if t:
                    differences.append({'kind': kind, 'source_id': sid, 'type': 'source_collection_absent'})
                if t and config.get('delete_collections', False):
                    conditions.append({'kind': kind, 'id': tid, 'fingerprint': fingerprint(t)})
                    operations.append({'kind': kind, 'op': 'delete_collection', 'target_id': tid, 'collection_uri': uri})
                continue
            if c['uri'] != m['source_uri']:
                raise SyncError('Source ID/URI identity mismatch; review rename/recreation')
            if not t:
                matches = [x for x in targets.values() if x['uri'] == uri]
                if matches:
                    # A crash after successful create is recoverable only through reviewed adoption.
                    raise SyncError('Target URI exists; resolve/create mapping explicitly')
            base = {'kind': kind, 'target_id': tid, 'collection_uri': uri}
            if t:
                conditions.append({'kind': kind, 'id': tid, 'fingerprint': fingerprint(t)})
                if kind == 'calendars' and not set(c['components']).issubset(set(t['components'])):
                    raise SyncError('Calendar component capabilities differ; reviewed collection migration required')
                if kind == 'calendars' and t.get('timezone') != c.get('timezone'):
                    operations.append(dict(base, op='set_timezone', timezone=c.get('timezone')))
                if t['name'] != c['name']:
                    operations.append(dict(base, op='rename', name=c['name']))
            else:
                operations.append(dict(base, op='create_collection', name=c['name'], color=c['color'], components=c['components'], timezone=c.get('timezone')))
            # UID identifies resources; URI is only a storage address, never cross-server identity.
            def uid_index(objects):
                out = {}
                for o in objects:
                    uids = tuple(str(uid) for uid in o['uids'])
                    if len(uids) != 1 or uids in out:
                        raise SyncError('Missing, multi-UID or duplicate-UID resource; manual review required')
                    out[uids] = o
                return out
            so = uid_index(c['objects'])
            to = uid_index(t['objects'] if t else [])
            occupied = {o['uri'] for o in (t['objects'] if t else [])}
            for uid, obj in so.items():
                previous = to.get(uid)
                if previous and previous['semantic_hash'] == obj['semantic_hash']:
                    continue
                address = previous['uri'] if previous else obj['uri']
                if not previous and address in occupied:
                    # Different UID at same URI must never be overwritten.
                    address = hashlib.sha256((source['identity'] + '\0' + sid + '\0' + uid[0]).encode()).hexdigest() + ('.ics' if kind == 'calendars' else '.vcf')
                    if address in occupied:
                        raise SyncError('Deterministic URI collision')
                occupied.add(address)
                operations.append(dict(base, op='put', uri=address, data=obj['data'], hash=obj['hash']))
            for uid, obj in to.items():
                if uid not in so:
                    differences.append({'kind': kind, 'source_id': sid, 'type': 'extra_target_resource', 'uri': obj['uri']})
                    if config.get('delete_objects', False):
                        operations.append(dict(base, op='delete', uri=obj['uri']))
            mapping_report.append({'kind': kind, 'source_id': sid, 'target_id': tid, 'target_uri': uri, 'name': c['name']})
        if set(sources) - covered:
            raise SyncError('Unmapped source collections: ' + kind + '/' + ','.join(sorted(set(sources) - covered)))
    affected = {(o['kind'], o.get('target_id')) for o in operations}
    conditions = [p for p in conditions if (p['kind'], p['id']) in affected]
    return {'mapping_review_required': mapping_reviews, 'operations': operations, 'preconditions': conditions, 'differences': differences, 'mappings': mapping_report}


def compare(source, target, config, scope='all'):
    differences = []
    kinds = ['calendars', 'addressbooks'] if scope == 'all' else ['addressbooks' if scope == 'contacts' else 'calendars']
    summaries = []
    for m in config.get('mappings', []):
        if m['kind'] not in kinds:
            continue
        kind = m['kind']
        s = next((c for c in source['collections'][kind] if c['id'] == m['source_id']), None)
        t = next((c for c in target['collections'][kind] if c['id'] == m.get('target_id') and c['uri'] == m['target_uri']), None)
        if not s and not t:
            continue
        if not s or not t:
            differences.append({'kind': kind, 'source_id': m['source_id'], 'type': 'collection_absent', 'source_present': bool(s), 'target_present': bool(t)})
            continue
        if kind == 'calendars' and s.get('timezone') != t.get('timezone'):
            differences.append({'kind': kind, 'source_id': s['id'], 'type': 'calendar_timezone_mismatch'})
        if kind == 'calendars' and not set(s['components']).issubset(set(t['components'])):
            differences.append({'kind': kind, 'source_id': s['id'], 'type': 'component_set_mismatch'})
        if s['name'] != t['name']:
            differences.append({'kind': kind, 'source_id': s['id'], 'type': 'name_mismatch', 'source': s['name'], 'target': t['name']})
        def keyed(c):
            out = {}
            for o in c['objects']:
                key = tuple(str(uid) for uid in o['uids'])
                if key in out:
                    raise SyncError('Duplicate UID during verification')
                out[key] = o
            return out
        so, to = keyed(s), keyed(t)
        for uid in sorted(set(so) | set(to)):
            if uid not in so or uid not in to:
                differences.append({'kind': kind, 'source_id': s['id'], 'uid': list(uid), 'type': 'extra' if uid not in so else 'missing'})
            elif so[uid]['semantic_hash'] != to[uid]['semantic_hash']:
                differences.append({'kind': kind, 'source_id': s['id'], 'uid': list(uid), 'type': 'content_mismatch',
                                    'source_counts': so[uid]['counts'], 'target_counts': to[uid]['counts'],
                                    'source_instances': so[uid]['instances'], 'target_instances': to[uid]['instances']})
        def metrics(c):
            counts = Counter()
            uids = set()
            exceptions = 0
            external = 0
            for o in c['objects']:
                counts.update(o['counts']); uids.update(o['uids'])
                exceptions += sum(i[2] is not None for i in o['instances'])
                external += len(o.get('external_references', []))
            return {'resources': len(c['objects']), 'counts': dict(counts), 'unique_uids': len(uids), 'recurrence_exceptions': exceptions, 'external_references': external}
        summaries.append({'kind': kind, 'source_id': s['id'], 'name': s['name'], 'source': metrics(s), 'target': metrics(t)})
    return {'ok': not differences, 'differences': differences, 'collections': summaries,
            'source_collection_counts': {k: len(source['collections'][k]) for k in kinds},
            'target_collection_counts': {k: len(target['collections'][k]) for k in kinds},
            'scope': 'mapped collections only; unrelated target collections retained'}


def candidate_mapping(source, target):
    mappings, candidates = [], []
    for kind, cs in source['collections'].items():
        for c in cs:
            suids = {tuple(str(uid) for uid in o['uids']) for o in c['objects']}
            options = []
            for t in target['collections'][kind]:
                tuids = {tuple(str(uid) for uid in o['uids']) for o in t['objects']}
                overlap = len(suids & tuids)
                if c['uri'] == t['uri'] or overlap:
                    options.append({'target_id': t['id'], 'target_uri': t['uri'], 'name': t['name'], 'uid_overlap': overlap, 'resources': len(t['objects'])})
            exact_uri = [t for t in options if t['target_uri'] == c['uri']]
            selected = exact_uri[0] if len(exact_uri) == 1 else None
            mappings.append({'kind': kind, 'source_id': c['id'], 'source_uri': c['uri'],
                             'target_id': selected['target_id'] if selected else None,
                             'target_uri': selected['target_uri'] if selected else c['uri'], 'reviewed': False})
            candidates.append({'kind': kind, 'source_id': c['id'], 'name': c['name'], 'source_uri': c['uri'], 'source_resources': len(c['objects']), 'candidates': options})
    return {'source_identity': source['identity'], 'target_identity': target['identity'], 'mappings': mappings,
            'candidates': candidates, 'production_approved': False, 'delete_objects': False, 'delete_collections': False}
