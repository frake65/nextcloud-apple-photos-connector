import base64
import copy
import hashlib
import sys
from pathlib import Path
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import engine


def obj(uid='uid', uri='source.ics', data=b'original', semantic='semantic', exceptions=4):
    return {'uids': [uid], 'uri': uri, 'data': base64.b64encode(data).decode(),
            'hash': hashlib.sha256(data).hexdigest(), 'semantic_hash': semantic,
            'counts': {'VEVENT': exceptions + 1},
            'instances': [['VEVENT', uid, None]] + [['VEVENT', uid, ['rid', i]] for i in range(exceptions)]}


def collection(identity, uri, name, objects):
    return {'id': identity, 'uri': uri, 'name': name, 'color': None, 'components': ['VEVENT'], 'objects': objects}


class EngineTests(unittest.TestCase):
    def setUp(self):
        self.s = {'identity': 'source-instance', 'collections': {'calendars': [collection('7', 'migrated-frank', 'Frank ', [obj()])], 'addressbooks': []}}
        self.t = {'identity': 'target-instance', 'collections': {'calendars': [collection('16', 'migrated-frank', 'migrated-frank', [obj(uri='different.ics')])], 'addressbooks': []}}
        self.c = {'source_identity': self.s['identity'], 'target_identity': self.t['identity'],
                  'mappings': [{'kind': 'calendars', 'source_id': '7', 'source_uri': 'migrated-frank', 'target_id': '16', 'target_uri': 'migrated-frank', 'reviewed': True}]}

    def test_exact_display_name_not_uri(self):
        p = engine.build_plan(self.s, self.t, self.c)
        self.assertEqual([o['op'] for o in p['operations']], ['rename'])
        self.assertEqual(p['operations'][0]['name'], 'Frank ')

    def test_unchanged_no_writes_even_different_uri(self):
        self.t['collections']['calendars'][0]['name'] = 'Frank '
        self.assertEqual(engine.build_plan(self.s, self.t, self.c)['operations'], [])

    def test_missing_four_exceptions_same_uid_requires_full_resource(self):
        self.t['collections']['calendars'][0]['objects'] = [obj(semantic='only-master', exceptions=0)]
        p = engine.build_plan(self.s, self.t, self.c)
        put = next(o for o in p['operations'] if o['op'] == 'put')
        self.assertEqual(put['data'], self.s['collections']['calendars'][0]['objects'][0]['data'])
        v = engine.compare(self.s, self.t, self.c)
        self.assertFalse(v['ok'])
        mismatch = next(d for d in v['differences'] if d['type'] == 'content_mismatch')
        self.assertEqual(mismatch['source_counts']['VEVENT'], 5)
        self.assertEqual(mismatch['target_counts']['VEVENT'], 1)

    def test_extra_target_never_deleted_by_default(self):
        self.t['collections']['calendars'][0]['objects'].append(obj(uid='target-only', uri='private.ics'))
        p = engine.build_plan(self.s, self.t, self.c)
        self.assertFalse(any(o['op'] == 'delete' for o in p['operations']))
        self.assertTrue(any(d['type'] == 'extra_target_resource' for d in p['differences']))
        self.c['delete_objects'] = True
        self.assertTrue(any(o['op'] == 'delete' for o in engine.build_plan(self.s, self.t, self.c)['operations']))

    def test_calendar_timezone_difference_requires_explicit_backend_patch(self):
        self.s['collections']['calendars'][0]['timezone'] = 'original VTIMEZONE payload'
        p = engine.build_plan(self.s, self.t, self.c)
        timezone = next(o for o in p['operations'] if o['op'] == 'set_timezone')
        self.assertEqual(timezone['timezone'], 'original VTIMEZONE payload')
        self.assertTrue(any(d['type'] == 'calendar_timezone_mismatch' for d in engine.compare(self.s, self.t, self.c)['differences']))

    def test_collection_timezone_removal_is_not_silently_skipped(self):
        self.t['collections']['calendars'][0]['timezone'] = 'old timezone'
        patch = next(o for o in engine.build_plan(self.s, self.t, self.c)['operations'] if o['op'] == 'set_timezone')
        self.assertIsNone(patch['timezone'])

    def test_component_capability_mismatch_stops_before_write(self):
        self.t['collections']['calendars'][0]['components'] = ['VTODO']
        with self.assertRaises(engine.SyncError):
            engine.build_plan(self.s, self.t, self.c)

    def test_new_collection_preserves_name(self):
        self.t['collections']['calendars'] = []
        self.c['mappings'][0]['target_id'] = None
        p = engine.build_plan(self.s, self.t, self.c)
        self.assertEqual(p['operations'][0]['op'], 'create_collection')
        self.assertEqual(p['operations'][0]['name'], 'Frank ')

    def test_missing_source_collection_retained_unless_explicit(self):
        self.s['collections']['calendars'] = []
        self.assertEqual(engine.build_plan(self.s, self.t, self.c)['operations'], [])
        self.c['delete_collections'] = True
        self.assertEqual(engine.build_plan(self.s, self.t, self.c)['operations'][0]['op'], 'delete_collection')

    def test_completed_collection_deletion_is_idempotent(self):
        self.s['collections']['calendars'] = []
        self.t['collections']['calendars'] = []
        self.c['delete_collections'] = True
        self.assertFalse(engine.build_plan(self.s, self.t, self.c)['operations'])
        self.assertTrue(engine.compare(self.s, self.t, self.c)['ok'])

    def test_unreviewed_mapping_and_unmapped_source_fail_closed(self):
        self.c['mappings'][0]['reviewed'] = False
        with self.assertRaises(engine.SyncError):
            engine.build_plan(self.s, self.t, self.c)
        self.c['mappings'] = []
        with self.assertRaises(engine.SyncError):
            engine.build_plan(self.s, self.t, self.c)

    def test_unreviewed_mapping_can_be_previewed_but_not_applied(self):
        self.c['mappings'][0]['reviewed'] = False
        preview = engine.build_plan(self.s, self.t, self.c, allow_unreviewed=True)
        self.assertEqual(len(preview['mapping_review_required']), 1)
        with self.assertRaises(engine.SyncError):
            engine.build_plan(self.s, self.t, self.c)

    def test_duplicate_names_do_not_create_identity(self):
        self.s['collections']['calendars'].append(collection('8', 'second-uri', 'Frank ', [obj(uid='second')]))
        with self.assertRaises(engine.SyncError):
            engine.build_plan(self.s, self.t, self.c)

    def test_wrong_instance_and_recreated_uri_fail(self):
        self.c['source_identity'] = 'wrong'
        with self.assertRaises(engine.SyncError):
            engine.build_plan(self.s, self.t, self.c)
        self.c['source_identity'] = self.s['identity']
        self.t['collections']['calendars'][0]['uri'] = 'different'
        with self.assertRaises(engine.SyncError):
            engine.build_plan(self.s, self.t, self.c)

    def test_uri_collision_different_uid_does_not_overwrite(self):
        self.t['collections']['calendars'][0]['objects'] = [obj(uid='other', uri='source.ics')]
        put = next(o for o in engine.build_plan(self.s, self.t, self.c)['operations'] if o['op'] == 'put')
        self.assertNotEqual(put['uri'], 'source.ics')

    def test_duplicate_uids_fail(self):
        self.s['collections']['calendars'][0]['objects'].append(obj(uri='duplicate.ics'))
        with self.assertRaises(engine.SyncError):
            engine.build_plan(self.s, self.t, self.c)

    def test_numeric_uids_remain_comparable(self):
        self.s['collections']['calendars'][0]['objects'] = [obj(uid=123), obj(uid='abc', uri='abc.ics')]
        self.t['collections']['calendars'][0]['objects'] = [obj(uid='123'), obj(uid='abc', uri='abc.ics')]
        self.t['collections']['calendars'][0]['name'] = 'Frank '
        self.assertTrue(engine.compare(self.s, self.t, self.c)['ok'])
        self.assertFalse(engine.build_plan(self.s, self.t, self.c)['operations'])

    def test_truncated_snapshot_cannot_authorize_deletion(self):
        with self.assertRaises(engine.SyncError):
            engine.snapshot_rows([{'type': 'header', 'format': 1}])
        with self.assertRaises(engine.SyncError):
            engine.snapshot_rows([{'type': 'header', 'format': 1}, {'type': 'complete', 'objects': 1}])

    def test_hash_mismatch_rejected(self):
        rows = [{'type': 'header', 'format': 1}, {'type': 'collection', 'kind': 'calendars', 'id': '7'},
                dict(obj(), type='object', kind='calendars', collection='7', hash='wrong'), {'type': 'complete', 'objects': 1}]
        with self.assertRaises(engine.SyncError):
            engine.snapshot_rows(rows)


if __name__ == '__main__':
    unittest.main()
