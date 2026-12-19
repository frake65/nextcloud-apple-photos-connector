<?php
declare(strict_types=1);
define('OC_CONSOLE', 1);
$nextcloudRoot = rtrim(getenv('NCSYNC_NEXTCLOUD_ROOT') ?: '/var/www/html', '/');
require_once $nextcloudRoot . '/lib/base.php';
final class NCSyncFailure extends RuntimeException {}

function emit(array $row): void { echo json_encode($row, JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES) . "\n"; }
function textData($value): string {
    if (is_resource($value)) { $value = stream_get_contents($value); }
    if (!is_string($value)) { throw new NCSyncFailure('Invalid resource data'); }
    return $value;
}
function canonical($node): array {
    if ($node instanceof \Sabre\VObject\Component) {
        $parts = [];
        foreach ($node->children() as $child) { $parts[] = canonical($child); }
        usort($parts, static fn($a, $b) => strcmp(json_encode($a), json_encode($b)));
        return [strtoupper($node->name), $parts];
    }
    $params = [];
    foreach ($node->parameters() as $parameter) { $params[] = [strtoupper($parameter->name), (string)$parameter]; }
    sort($params);
    return [strtoupper($node->name), property_exists($node, 'group') ? $node->group : null, $params, base64_encode(serialize($node->getValue()))];
}
function describe(string $data): array {
    $v = \Sabre\VObject\Reader::read($data);
    $counts = ['VEVENT' => 0, 'VTODO' => 0, 'VJOURNAL' => 0, 'VCARD' => 0];
    $instances = []; $uids = []; $references = [];
    $components = $v->name === 'VCARD' ? [$v] : $v->getComponents();
    foreach ($components as $c) {
        if (!array_key_exists($c->name, $counts)) { continue; }
        $counts[$c->name]++;
        if (!isset($c->UID) || (string)$c->UID === '') { throw new NCSyncFailure('Missing UID'); }
        $uid = (string)$c->UID; $uids[$uid] = true;
        $rid = null;
        if (isset($c->{'RECURRENCE-ID'})) {
            $parameters = [];
            foreach ($c->{'RECURRENCE-ID'}->parameters() as $p) { $parameters[] = [strtoupper($p->name), (string)$p]; }
            sort($parameters);
            $rid = ['value' => (string)$c->{'RECURRENCE-ID'}, 'parameters' => $parameters];
        }
        $instances[] = [$c->name, $uid, $rid];
        foreach (['ATTACH', 'PHOTO', 'LOGO', 'SOUND'] as $property) {
            foreach ($c->select($property) as $p) {
                $value = (string)$p;
                if (preg_match('~^(https?|cid|file):~i', $value)) { $references[] = hash('sha256', $value); }
            }
        }
    }
    if (!$uids) { throw new NCSyncFailure('No managed component'); }
    $base = $v->name === 'VCARD' ? $v : $v->getBaseComponent();
    if ($base === null || !in_array($base->name, ['VCARD', 'VEVENT', 'VTODO', 'VJOURNAL'], true)) {
        foreach ($components as $component) { if (isset($counts[$component->name])) { $base = $component; break; } }
    }
    $backendUid = isset($base->UID) ? (string)$base->UID->getValue() : null;
    sort($instances); $uids = array_map('strval', array_keys($uids)); sort($uids); sort($references);
    return ['hash' => hash('sha256', $data),
        'semantic_hash' => hash('sha256', json_encode(canonical($v), JSON_THROW_ON_ERROR)),
        'backend_uid' => $backendUid, 'counts' => $counts, 'uids' => $uids, 'instances' => $instances,
        'external_references' => $references];
}
function backend(string $kind) {
    return \OC::$server->get($kind === 'calendars'
        ? \OCA\DAV\CalDAV\CalDavBackend::class : \OCA\DAV\CardDAV\CardDavBackend::class);
}
function collections(string $kind, string $principal, bool $includeGenerated = false): array {
    $db = \OC::$server->get(\OCP\IDBConnection::class);
    $q = $db->getQueryBuilder();
    $q->select('*')->from($kind === 'calendars' ? 'calendars' : 'addressbooks')
        ->where($q->expr()->eq('principaluri', $q->createNamedParameter($principal)));
    if ($kind === 'calendars') { $q->andWhere($q->expr()->isNull('deleted_at')); }
    $r = $q->executeQuery(); $out = [];
    while ($row = $r->fetchAssociative()) {
        if ($kind === 'addressbooks' && str_starts_with($row['uri'], 'z-server-generated--')) { continue; }
        if (!$includeGenerated && $kind === 'calendars' && $row['uri'] === 'contact_birthdays') { continue; }
        $out[] = ['id' => (string)$row['id'], 'uri' => $row['uri'], 'name' => $row['displayname'],
            'color' => $row['calendarcolor'] ?? null, 'timezone' => $row['timezone'] ?? null,
            'components' => $kind === 'calendars' ? explode(',', $row['components'] ?? '') : null];
    }
    $r->closeCursor();
    usort($out, static fn($a, $b) => strcmp($a['id'], $b['id']));
    return $out;
}
function objects($db, string $kind, string $id): Generator {
    $q = $db->getQueryBuilder();
    if ($kind === 'calendars') {
        $q->select('uri', 'calendardata')->from('calendarobjects')
            ->where($q->expr()->eq('calendarid', $q->createNamedParameter($id)))
            ->andWhere($q->expr()->eq('calendartype', $q->createNamedParameter(0)))
            ->andWhere($q->expr()->isNull('deleted_at'));
        $field = 'calendardata';
    } else {
        $q->select('uri', 'carddata')->from('cards')
            ->where($q->expr()->eq('addressbookid', $q->createNamedParameter($id)));
        $field = 'carddata';
    }
    $q->orderBy('uri'); $r = $q->executeQuery();
    while ($row = $r->fetchAssociative()) {
        $data = textData($row[$field]);
        yield ['uri' => $row['uri'], 'data' => base64_encode($data)] + describe($data);
    }
    $r->closeCursor();
}
function snapshot($db, string $principal, ?array $onlyUris = null, bool $includeGenerated = false): array {
    $result = [];
    foreach (['calendars', 'addressbooks'] as $kind) {
        foreach (collections($kind, $principal, $includeGenerated) as $c) {
            if ($onlyUris !== null && !in_array($c['uri'], $onlyUris, true)) { continue; }
            $c['objects'] = iterator_to_array(objects($db, $kind, $c['id']), false);
            $result[$kind][] = $c;
        }
        $result[$kind] = $result[$kind] ?? [];
    }
    return $result;
}
function fingerprint(array $c): string {
    $items = [];
    foreach ($c['objects'] as $o) { $items[$o['uri']] = $o['hash']; }
    ksort($items);
    return hash('sha256', json_encode([$c['id'], $c['uri'], $c['name'], $c['color'], $c['components'], $c['timezone'] ?? null, $items], JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR));
}
function privateWrite(string $path, string $data): void {
    $tmp = tempnam(dirname($path), '.write-');
    if ($tmp === false) { throw new NCSyncFailure('Cannot create private state'); }
    chmod($tmp, 0600);
    $f = fopen($tmp, 'wb');
    if (!$f || fwrite($f, $data) !== strlen($data) || !fflush($f)) { throw new NCSyncFailure('Cannot save private state'); }
    if (function_exists('fsync')) { fsync($f); }
    fclose($f);
    if (!rename($tmp, $path)) { throw new NCSyncFailure('Cannot commit private state'); }
}
function patchName($b, string $kind, string $id, string $name): void {
    $patch = new \Sabre\DAV\PropPatch(['{DAV:}displayname' => $name]);
    if ($kind === 'calendars') { $b->updateCalendar($id, $patch); }
    else { $b->updateAddressBook($id, $patch); }
    $patch->commit();
    foreach ($patch->getResult() as $status) { if (!in_array($status, [200, 204], true)) { throw new NCSyncFailure('Name update rejected'); } }
}
function generatedSnapshot($db, string $principal): array {
    $out = [];
    foreach (collections('calendars', $principal, true) as $c) {
        if ($c['uri'] === 'contact_birthdays') {
            $c['objects'] = iterator_to_array(objects($db, 'calendars', $c['id']), false); $out[] = $c;
        }
    }
    return $out;
}
function generatedFingerprints(array $cs): array {
    $out = []; foreach ($cs as $c) { $out[$c['id']] = fingerprint($c); } ksort($out); return $out;
}
function testOrigins(string $dir, string $identity): array {
    $out = [];
    // Receipt summaries avoid repeatedly decoding personal-data preimages in memory.
    foreach (glob($dir . '/*.receipt.json') ?: [] as $file) {
        $r = json_decode(file_get_contents($file), true, 512, JSON_THROW_ON_ERROR);
        if (($r['identity'] ?? '') !== $identity) { continue; }
        $isTest = $r['test_only'] ?? null;
        if ($isTest === null) {
            // Legacy development receipts predate the explicit test flag. The matching
            // locally generated preimage contains an unescaped boolean request marker.
            $preimage = substr($file, 0, -strlen('.receipt.json')) . '.preimage.json';
            $body = is_file($preimage) ? file_get_contents($preimage) : '';
            $isTest = str_contains($body, '"test_only":true'); unset($body);
        }
        if (!$isTest) { continue; }
        foreach ($r['bindings'] ?? [] as $m) {
            if ($m['kind'] !== 'addressbooks' || !preg_match('/^ncsync-test-[a-f0-9]{32}-[0-9]+$/', $m['target_uri'])) { continue; }
            $out[$m['source_identity'] . ':' . $m['source_id'] . ':' . $m['target_uri']] = $m;
        }
        unset($r);
    }
    return array_values($out);
}
function generatedContentState(array $cs): array {
    $out = [];
    foreach ($cs as $c) {
        $hashes = array_column($c['objects'], 'hash'); sort($hashes);
        $out[$c['id']] = [$c['name'], $c['color'], $c['components'], $c['timezone'] ?? null, $hashes];
    }
    ksort($out); return $out;
}
function managedMappings(string $dir, string $identity, string $principal): array {
    $available = [];
    foreach (['calendars', 'addressbooks'] as $kind) {
        foreach (collections($kind, $principal) as $c) { $available[$kind][$c['id']] = $c['uri']; }
    }
    $mappings = [];
    foreach (glob($dir . '/*.receipt.json') ?: [] as $file) {
        $r = json_decode(file_get_contents($file), true, 512, JSON_THROW_ON_ERROR);
        if (($r['identity'] ?? '') !== $identity) { continue; }
        foreach ($r['bindings'] ?? [] as $m) {
            // PostgreSQL sequence IDs are not reused on rollback: presence proves the create committed.
            if (($available[$m['kind']][$m['target_id']] ?? null) === $m['target_uri']) { $mappings[] = $m; }
        }
    }
    return $mappings;
}
try {
    umask(0077);
    $request = json_decode(stream_get_contents(STDIN), true, 512, JSON_THROW_ON_ERROR);
    $db = \OC::$server->get(\OCP\IDBConnection::class);
    $config = \OC::$server->get(\OCP\IConfig::class);
    if ($config->getSystemValue('dbtype', '') !== 'pgsql'
        || $config->getSystemValue('maintenance', false)
        || !\OC::$server->get(\OCP\IUserManager::class)->userExists($request['user'])) {
        throw new NCSyncFailure('Preflight failed');
    }
    $principal = 'principals/users/' . $request['user'];
    $birthdayListener = null;
    if ($request['action'] === 'apply') {
        // Deliberately exclude derived birthdays, without changing any user/app setting.
        $birthdayListener = new class extends \OCA\DAV\Listener\BirthdayListener {
            public int $calls = 0;
            public function __construct() {}
            public function handle(\OCP\EventDispatcher\Event $event): void { $this->calls++; }
        };
        \OC::$server->registerService(\OCA\DAV\Listener\BirthdayListener::class, static fn($container) => $birthdayListener);
        if (\OC::$server->get(\OCA\DAV\Listener\BirthdayListener::class) !== $birthdayListener) {
            throw new NCSyncFailure('Cannot isolate derived birthday listener');
        }
    }

    $apiParts = [];
    foreach ([get_class(backend('calendars')), get_class(backend('addressbooks')),
        \OCA\DAV\Listener\BirthdayListener::class, \OCA\DAV\CalDAV\BirthdayService::class] as $class) {
        $apiParts[] = hash_file('sha256', (new ReflectionClass($class))->getFileName());
    }
    $apiHash = hash('sha256', implode('', $apiParts));
    if (!$config->getSystemValue('instanceid', '')) { throw new NCSyncFailure('Missing instance identity'); }
    $identity = hash('sha256', $config->getSystemValue('instanceid', '') . "\0" . $principal);
    $action = $request['action'];
    if ($action === 'analyze') {
        $data = base64_decode($request['data'], true);
        if ($data === false) { throw new NCSyncFailure('Invalid test payload'); }
        emit(['type' => 'applied', 'writes' => 0, 'description' => describe($data)]); exit(0);
    }
    if ($action === 'failure_info') {
        if (!preg_match('/^[a-f0-9]{32}$/', $request['run_id'])) { throw new NCSyncFailure('Invalid run id'); }
        $file = $config->getSystemValue('datadirectory') . '/.nextcloud-sync/' . $request['run_id'] . '.failure.json';
        emit(['type' => 'applied', 'diagnostic' => json_decode(file_get_contents($file), true, 512, JSON_THROW_ON_ERROR)]); exit(0);
    }
    if ($action === 'preimage') {
        if (!preg_match('/^[a-f0-9]{32}$/', $request['run_id'])) { throw new NCSyncFailure('Invalid run id'); }
        $file = $config->getSystemValue('datadirectory') . '/.nextcloud-sync/' . $request['run_id'] . '.preimage.json';
        $record = json_decode(file_get_contents($file), true, 512, JSON_THROW_ON_ERROR);
        if (($record['format'] ?? 1) !== 2) { throw new NCSyncFailure('Legacy development preimage requires manual metadata review'); }
        if ($record['identity'] !== $identity) { throw new NCSyncFailure('Preimage target mismatch'); }
        emit(['type' => 'header', 'format' => 1, 'identity' => hash('sha256', 'preimage:' . $identity . ':' . $request['run_id']),
            'restore_target_identity' => $identity, 'version' => \OCP\Util::getVersion(), 'api_fingerprint' => $apiHash]);
        $count = 0;
        foreach ($record['before'] as $kind => $cs) {
            foreach ($cs as $c) {
                $objects = $c['objects']; unset($c['objects']); emit(['type' => 'collection', 'kind' => $kind] + $c);
                foreach ($objects as $o) { emit(['type' => 'object', 'kind' => $kind, 'collection' => $c['id']] + $o); $count++; }
            }
        }
        emit(['type' => 'complete', 'objects' => $count]); exit(0);
    }
    if ($action === 'snapshot') {
        if ($request['recover_test_artifacts'] ?? false) {
            $uris = [];
            foreach (glob($config->getSystemValue('datadirectory') . '/.nextcloud-sync/*.preimage.json') ?: [] as $file) {
                $record = json_decode(file_get_contents($file), true, 512, JSON_THROW_ON_ERROR);
                if (($record['identity'] ?? '') !== $identity || !($record['request']['test_only'] ?? false)) { continue; }
                foreach ($record['request']['operations'] as $op) {
                    if (preg_match('/^ncsync-test-[a-f0-9]{32}-[0-9]+$/', $op['collection_uri'])) { $uris[] = $op['collection_uri']; }
                }
            }
            $request['test_uris'] = array_values(array_unique($uris));
        }
        $db->beginTransaction();
        $db->executeStatement('SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY');
        emit(['type' => 'header', 'format' => 1, 'identity' => $identity, 'version' => \OCP\Util::getVersion(), 'api_fingerprint' => $apiHash,
            'test_origins' => ($request['journal_test_origins'] ?? false) ? testOrigins($config->getSystemValue('datadirectory') . '/.nextcloud-sync', $identity) : [],
            'selection' => $request['test_uris'] ?? null, 'managed_mappings' => managedMappings($config->getSystemValue('datadirectory') . '/.nextcloud-sync', $identity, $principal)]);
        $count = 0;
        foreach (['calendars', 'addressbooks'] as $kind) {
            foreach (collections($kind, $principal, $request['include_generated'] ?? false) as $c) {
                if (isset($request['test_uris']) && !in_array($c['uri'], $request['test_uris'], true)) { continue; }
                emit(['type' => 'collection', 'kind' => $kind] + $c);
                foreach (objects($db, $kind, $c['id']) as $o) {
                    if (!($request['include_data'] ?? true)) { unset($o['data']); }
                    emit(['type' => 'object', 'kind' => $kind, 'collection' => $c['id']] + $o); $count++;
                }
            }
        }
        $db->commit(); emit(['type' => 'complete', 'objects' => $count]); exit(0);
    }
    if ($action !== 'apply') { throw new NCSyncFailure('Unknown action'); }
    if (($request['target_api_fingerprint'] ?? '') !== $apiHash) { throw new NCSyncFailure('Backend code changed since snapshot'); }
    if ($request['target_identity'] !== $identity) { throw new NCSyncFailure('Target identity mismatch'); }
    // User data directory is outside all user's Nextcloud files trees.
    $stateDir = $config->getSystemValue('datadirectory') . '/.nextcloud-sync';
    if (!is_dir($stateDir) && !mkdir($stateDir, 0700)) { throw new NCSyncFailure('Cannot create journal directory'); }
    $lock = fopen($stateDir . '/lock', 'c');
    if (!$lock || !flock($lock, LOCK_EX | LOCK_NB)) { throw new NCSyncFailure('Concurrent sync'); }
    if (!preg_match('/^[a-f0-9]{32}$/', $request['run_id'])) { throw new NCSyncFailure('Invalid run id'); }
    $db->beginTransaction();
    // Block DAV and background DB writers during precondition checks and mutation.
    $prefix = $config->getSystemValue('dbtableprefix', 'oc_');
    $tables = [];
    foreach (['calendars', 'calendarobjects', 'addressbooks', 'cards'] as $t) { $tables[] = '"' . str_replace('"', '""', $prefix . $t) . '"'; }
    $db->executeStatement("SET LOCAL lock_timeout = '10s'");
    $db->executeStatement('LOCK TABLE ' . implode(',', $tables) . ' IN SHARE ROW EXCLUSIVE MODE');
    $affectedUris = array_column($request['operations'], 'collection_uri');
    $before = snapshot($db, $principal, $affectedUris, $request['repair_generated_links'] ?? false);
    $generatedBefore = generatedSnapshot($db, $principal);
    if ($request['test_only'] ?? false) {
        foreach ($request['operations'] as $op) {
            if (!str_starts_with($op['collection_uri'], 'ncsync-test-')) { throw new NCSyncFailure('Test scope violation'); }
        }
    }
    // Validate every affected collection BEFORE any mutation and persist complete preimages.
    $index = [];
    foreach ($before as $kind => $cs) { foreach ($cs as $c) { $index[$kind][$c['id']] = $c; } }
    foreach ($request['preconditions'] as $p) {
        $c = $index[$p['kind']][$p['id']] ?? null;
        if (!$c || fingerprint($c) !== $p['fingerprint']) { throw new NCSyncFailure('Concurrent target change ' . $p['kind'] . ' ' . $p['id'] . ' actual ' . ($c ? fingerprint($c) : 'absent') . ' expected ' . $p['fingerprint']); }
    }
    foreach ($request['operations'] as $op) {
        if (isset($op['target_id']) && $op['target_id'] !== null) {
            $c = $index[$op['kind']][$op['target_id']] ?? null;
            if (!$c || $c['uri'] !== $op['collection_uri']) { throw new NCSyncFailure('Collection identity mismatch'); }
            $hasPrecondition = false;
            foreach ($request['preconditions'] as $p) {
                if ($p['kind'] === $op['kind'] && $p['id'] === $op['target_id']) { $hasPrecondition = true; }
            }
            if (!$hasPrecondition) { throw new NCSyncFailure('Missing target precondition'); }
        }
    }
    $backup = ['format' => 2, 'run_id' => $request['run_id'], 'identity' => $identity, 'generated_before' => $generatedBefore, 'before' => $before, 'request' => $request];
    privateWrite($stateDir . '/' . $request['run_id'] . '.preimage.json', json_encode($backup, JSON_THROW_ON_ERROR));
    $created = []; $writes = 0; $repairCards = []; $testOriginCache = null;
    foreach ($request['operations'] as $op) {
        $kind = $op['kind'];
        if (!in_array($kind, ['calendars', 'addressbooks'], true)) { throw new NCSyncFailure('Invalid kind'); }
        $b = backend($kind); $id = $op['target_id'] ?? ($created[$kind . ':' . $op['collection_uri']] ?? null);
        switch ($op['op']) {
            case 'create_collection':
                foreach ($index[$kind] ?? [] as $existing) {
                    if ($existing['uri'] === $op['collection_uri']) { throw new NCSyncFailure('URI already exists; explicit adoption required'); }
                }
                $props = ['{DAV:}displayname' => $op['name']];
                if ($kind === 'calendars') {
                    $props['components'] = implode(',', $op['components'] ?? ['VEVENT', 'VTODO', 'VJOURNAL']);
                    if (($op['timezone'] ?? null) !== null) { $props['{urn:ietf:params:xml:ns:caldav}calendar-timezone'] = $op['timezone']; }
                    if ($op['color'] !== null) { $props['{http://apple.com/ns/ical/}calendar-color'] = $op['color']; }
                    $id = (string)$b->createCalendar($principal, $op['collection_uri'], $props);
                } else { $id = (string)$b->createAddressBook($principal, $op['collection_uri'], $props); }
                $created[$kind . ':' . $op['collection_uri']] = $id; break;
            case 'rename':
                patchName($b, $kind, $id, $op['name']); break;
            case 'set_timezone':
                if ($kind !== 'calendars') { throw new NCSyncFailure('Timezone only applies to calendars'); }
                $patch = new \Sabre\DAV\PropPatch(['{urn:ietf:params:xml:ns:caldav}calendar-timezone' => $op['timezone']]);
                $b->updateCalendar($id, $patch); $patch->commit();
                foreach ($patch->getResult() as $status) { if (!in_array($status, [200, 204], true)) { throw new NCSyncFailure('Timezone update rejected'); } }
                break;
            case 'put':
                $data = base64_decode($op['data'], true);
                if ($data === false || hash('sha256', $data) !== $op['hash']) { throw new NCSyncFailure('Payload checksum mismatch'); }
                $description = describe($data);
                $old = $kind === 'calendars' ? $b->getCalendarObject($id, $op['uri']) : $b->getCard($id, $op['uri']);
                if ($kind === 'calendars') {
                    if ($old) { $b->updateCalendarObject($id, $op['uri'], $data); }
                    else {
                        if ($b->findCalendarObjectByUid((int)$id, $description['uids'][0], 0, true) !== null) {
                            throw new NCSyncFailure('Trashed UID conflict requires explicit review');
                        }
                        $b->createCalendarObject($id, $op['uri'], $data);
                    }
                    $new = $b->getCalendarObject($id, $op['uri']); $field = 'calendardata';
                } else {
                    if ($old) { $b->updateCard($id, $op['uri'], $data); }
                    else { $b->createCard($id, $op['uri'], $data); }
                    $new = $b->getCard($id, $op['uri']); $field = 'carddata';
                }
                if (!$new || hash('sha256', textData($new[$field])) !== $op['hash']) { throw new NCSyncFailure('Read-back mismatch'); }
                break;
            case 'relink_test_birthday':
                if (!($request['repair_generated_links'] ?? false) || $kind !== 'calendars' || $op['collection_uri'] !== 'contact_birthdays') {
                    throw new NCSyncFailure('Birthday repair scope violation');
                }
                $origin = null;
                if ($testOriginCache === null) { $testOriginCache = testOrigins($stateDir, $identity); }
                foreach ($testOriginCache as $candidate) {
                    if ($candidate['source_identity'] === $op['source_identity'] && $candidate['source_id'] === $op['source_id']
                        && str_starts_with($op['from_uri'], $candidate['target_uri'] . '-')) { $origin = $candidate; break; }
                }
                if (!$origin) { throw new NCSyncFailure('Missing journal proof for birthday repair'); }
                $book = null;
                foreach (collections('addressbooks', $principal) as $candidate) {
                    if ($candidate['id'] === $op['original_book_id'] && $candidate['uri'] === $op['original_book_uri']) { $book = $candidate; break; }
                }
                if (!$book) { throw new NCSyncFailure('Original addressbook identity mismatch'); }
                $old = $b->getCalendarObject($id, $op['from_uri']);
                if (!$old || hash('sha256', textData($old['calendardata'])) !== $op['hash']) { throw new NCSyncFailure('Birthday repair precondition mismatch'); }
                $oldData = textData($old['calendardata']); $oldUid = describe($oldData)['uids'][0]; $destinations = [];
                if (!isset($repairCards[$book['id']])) { $repairCards[$book['id']] = iterator_to_array(objects($db, 'addressbooks', $book['id']), false); }
                foreach ($repairCards[$book['id']] as $card) {
                    foreach (['', '-death', '-anniversary'] as $suffix) {
                        if ($card['uids'][0] . $suffix === $oldUid) { $destinations[] = $book['uri'] . '-' . $card['uri'] . $suffix . '.ics'; }
                    }
                }
                if ($destinations !== [$op['to_uri']] || $b->getCalendarObject($id, $op['to_uri'])) {
                    throw new NCSyncFailure('Ambiguous birthday repair destination');
                }
                $b->deleteCalendarObject($id, $op['from_uri'], 0, true);
                $b->createCalendarObject($id, $op['to_uri'], $oldData);
                break;
            case 'delete':
                if (!($request['delete_objects'] ?? false)) { throw new NCSyncFailure('Object deletion disabled'); }
                if ($kind === 'calendars') { $b->deleteCalendarObject($id, $op['uri']); }
                else { $b->deleteCard($id, $op['uri']); }
                break;
            case 'delete_collection':
                if (!($request['delete_collections'] ?? false)) { throw new NCSyncFailure('Collection deletion disabled'); }
                if ($kind === 'calendars') { $b->deleteCalendar($id); } else { $b->deleteAddressBook($id); }
                break;
            default: throw new NCSyncFailure('Invalid operation');
        }
        $writes++;
    }
    // Independent DB read-back bypasses backend request caches.
    $after = snapshot($db, $principal, $affectedUris, $request['repair_generated_links'] ?? false); $afterIndex = [];
    foreach ($after as $kind => $cs) { foreach ($cs as $c) { $afterIndex[$kind][$c['uri']] = $c; } }
    foreach ($request['operations'] as $op) {
        $c = $afterIndex[$op['kind']][$op['collection_uri']] ?? null;
        if ($op['op'] === 'delete_collection') {
            if ($c) { throw new NCSyncFailure('Collection deletion verification failed'); } continue;
        }
        if (!$c) { throw new NCSyncFailure('Missing written collection'); }
        if (in_array($op['op'], ['rename', 'create_collection'], true) && $c['name'] !== $op['name']) { throw new NCSyncFailure('Name verification failed'); }
        if (($op['op'] === 'set_timezone' || ($op['op'] === 'create_collection' && $op['kind'] === 'calendars')) && $c['timezone'] !== ($op['timezone'] ?? null)) { throw new NCSyncFailure('Timezone verification failed'); }
        if ($op['op'] === 'create_collection' && $op['kind'] === 'calendars' && $c['components'] !== $op['components']) { throw new NCSyncFailure('Component set verification failed'); }
        if ($op['op'] === 'relink_test_birthday') {
            $byUri = []; foreach ($c['objects'] as $o) { $byUri[$o['uri']] = $o; }
            if (isset($byUri[$op['from_uri']]) || ($byUri[$op['to_uri']]['hash'] ?? null) !== $op['hash']) { throw new NCSyncFailure('Birthday relink verification failed'); }
        }
        if (in_array($op['op'], ['put', 'delete'], true)) {
            $matches = array_values(array_filter($c['objects'], static fn($o) => $o['uri'] === $op['uri']));
            if ($op['op'] === 'put' && (count($matches) !== 1 || $matches[0]['hash'] !== $op['hash'])) { throw new NCSyncFailure('Stored payload verification failed'); }
            if ($op['op'] === 'delete' && $matches) { throw new NCSyncFailure('Deletion verification failed'); }
        }
    }
    if (($request['repair_generated_links'] ?? false)
        ? generatedContentState($generatedBefore) !== generatedContentState(generatedSnapshot($db, $principal))
        : generatedFingerprints($generatedBefore) !== generatedFingerprints(generatedSnapshot($db, $principal))) {
        throw new NCSyncFailure('Unexpected generated birthday calendar change');
    }
    $cardWrites = count(array_filter($request['operations'], static fn($o) => $o['kind'] === 'addressbooks' && in_array($o['op'], ['put', 'delete'], true)));
    if ($cardWrites > 0 && $birthdayListener->calls < $cardWrites) { throw new NCSyncFailure('Birthday listener isolation was not observed'); }
    // Pending receipt is durable before commit. Ambiguous crash is resolved by fresh snapshot/hash planning.
        $bindings = [];
    foreach ($request['bindings'] ?? [] as $binding) {
        $key = $binding['kind'] . ':' . $binding['target_uri'];
        if (isset($created[$key])) { $binding['target_id'] = $created[$key]; }
        if (isset($binding['target_id'])) {
            foreach ($request['operations'] as $operation) {
                if ($operation['kind'] === $binding['kind'] && $operation['collection_uri'] === $binding['target_uri']
                    && $operation['op'] !== 'delete_collection') {
                    $binding['source_identity'] = $request['source_identity'];
                    $bindings[] = $binding; break;
                }
            }
        }
    }
    $receipt = ['test_only' => $request['test_only'] ?? false, 'identity' => $identity, 'bindings' => $bindings, 'run_id' => $request['run_id'], 'created' => $created, 'writes' => $writes, 'committed' => false];
    privateWrite($stateDir . '/' . $request['run_id'] . '.receipt.json', json_encode($receipt, JSON_THROW_ON_ERROR));
    $db->commit(); $receipt['committed'] = true;
    privateWrite($stateDir . '/' . $request['run_id'] . '.receipt.json', json_encode($receipt, JSON_THROW_ON_ERROR));
    emit(['type' => 'applied'] + $receipt);
} catch (Throwable $e) {
    if (isset($db)) { try { $db->rollBack(); } catch (Throwable $ignored) {} }
    if (isset($stateDir, $request['run_id'], $op)) {
        try {
            $safeOp = $op; unset($safeOp['data']);
            privateWrite($stateDir . '/' . $request['run_id'] . '.failure.json', json_encode(['exception' => get_class($e), 'writes_completed' => $writes ?? 0, 'operation' => $safeOp, 'created' => $created ?? []], JSON_THROW_ON_ERROR));
        } catch (Throwable $ignored) {}
    }
    // Diagnostic messages here are controlled, never expose object data or DB exception text.
    $safe = $e instanceof NCSyncFailure ? $e->getMessage() : get_class($e) . ' line ' . $e->getLine();
    fwrite(STDERR, 'Worker failed: ' . $safe . "\n"); exit(40);
}
