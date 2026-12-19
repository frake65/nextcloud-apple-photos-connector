<?php
declare(strict_types=1);
// Read-only probe. Run as www-data inside the Nextcloud container.
define('OC_CONSOLE', 1);
$nextcloudRoot = rtrim(getenv('NCSYNC_NEXTCLOUD_ROOT') ?: '/var/www/html', '/');
require_once $nextcloudRoot . '/lib/base.php';
try {
    $user = getenv('NCSYNC_USER');
    if (!$user) { throw new RuntimeException('NCSYNC_USER is required'); }
    $config = \OC::$server->get(\OCP\IConfig::class);
    $db = \OC::$server->get(\OCP\IDBConnection::class);
    $result = [
        'format' => 1,
        'version' => \OCP\Util::getVersion(),
        'database_type' => $config->getSystemValue('dbtype', ''),
        'table_prefix' => $config->getSystemValue('dbtableprefix', 'oc_'),
        'maintenance' => $config->getSystemValue('maintenance', false),
        'user_exists' => \OC::$server->get(\OCP\IUserManager::class)->userExists($user),
        'principal' => 'principals/users/' . $user,
        'backends' => [], 'schema' => [], 'errors' => [],
    ];
    $specs = [
        'calendars' => ['OCA\\DAV\\CalDAV\\CalDavBackend', 'getCalendarsForUser'],
        'addressbooks' => ['OCA\\DAV\\CardDAV\\CardDavBackend', 'getAddressBooksForUser'],
    ];
    foreach ($specs as $kind => [$class, $listing]) {
        try {
            $backend = \OC::$server->get($class);
            $reflection = new ReflectionClass($backend);
            $methods = [];
            foreach ($reflection->getMethods(ReflectionMethod::IS_PUBLIC) as $method) {
                $methods[$method->getName()] = [
                    'required' => $method->getNumberOfRequiredParameters(),
                    'parameters' => array_map(static fn($p) => [
                        'name' => $p->getName(), 'type' => (string)$p->getType(),
                        'optional' => $p->isOptional(),
                    ], $method->getParameters()),
                ];
            }
            if (!isset($methods[$listing]) || $methods[$listing]['required'] > 1) {
                throw new RuntimeException('Unsupported listing signature: ' . $listing);
            }
            $collections = $backend->$listing($result['principal']);
            // Do not export object contents, credentials, sharees or tokens.
            $allowed = ['id', 'uri', 'principaluri', '{DAV:}displayname',
                '{http://apple.com/ns/ical/}calendar-color',
                '{urn:ietf:params:xml:ns:caldav}calendar-timezone',
                '{http://nextcloud.com/ns}deleted-at',
                '{urn:ietf:params:xml:ns:caldav}supported-calendar-component-set'];
            $result['backends'][$kind] = ['class' => $class, 'methods' => $methods,
                'collections' => array_map(static function ($row) use ($allowed) {
                    $filtered = array_intersect_key($row, array_flip($allowed));
                    foreach ($filtered as $key => $value) {
                        if (is_object($value)) { $filtered[$key] = ['class' => get_class($value)]; }
                    }
                    $filtered['excluded_system_book'] = ($row['uri'] ?? '') === 'z-server-generated--system';
                    return $filtered;
                }, $collections)];
        } catch (Throwable $e) {
            $result['errors'][] = ['stage' => $kind, 'type' => get_class($e)];
        }
    }
    if ($result['database_type'] === 'pgsql') {
        foreach (['calendars', 'calendarobjects', 'addressbooks', 'cards'] as $table) {
            $query = $db->executeQuery(
                'SELECT column_name, data_type, is_nullable FROM information_schema.columns '
                . 'WHERE table_schema = current_schema() AND table_name = ? ORDER BY ordinal_position',
                [$result['table_prefix'] . $table]
            );
            if (method_exists($query, 'fetchAllAssociative')) {
                $result['schema'][$table] = $query->fetchAllAssociative();
            } else { $result['errors'][] = ['stage' => 'schema', 'type' => 'UnsupportedResultAPI']; }
        }
    } else { $result['errors'][] = ['stage' => 'schema', 'type' => 'UnsupportedDatabase']; }
    $pipes = [];
    $process = proc_open([PHP_BINARY, $nextcloudRoot . '/occ', 'list', '--raw', '--no-ansi'],
        [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['file', '/dev/null', 'w']], $pipes);
    if (!is_resource($process)) { throw new RuntimeException('occ discovery unavailable'); }
    fclose($pipes[0]);
    $commands = stream_get_contents($pipes[1]); fclose($pipes[1]);
    $result['occ_exit_code'] = proc_close($process);
    $result['occ_commands'] = preg_split('/\R/', trim($commands));
    echo json_encode($result, JSON_THROW_ON_ERROR | JSON_PRETTY_PRINT) . "\n";
} catch (Throwable $e) {
    // Exception text can include connection details. Emit only its class.
    fwrite(STDERR, 'Inventory failed: ' . get_class($e) . "\n"); exit(20);
}
