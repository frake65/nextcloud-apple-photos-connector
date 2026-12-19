# Photos Connector: Serverprotokoll und Datenbank

Stand: **26. Oktober 2026, ab 08:49 MEZ**. App-ID `apple_photos_connector`.
Normative Dokumentationsbasis dieses Dokuments: **App 0.9.1, PR #8, Commit
`15ab7afa04ed4abed063c07c4eb97e43caea9f2a`**. Alle Quellcodeaussagen beziehen
sich ausschließlich auf diesen Commit, nicht auf uncommittete Testkorrekturen.

## Inhaltsverzeichnis

- [1. Quellen, Versionen und Verbindlichkeit](#1-quellen-versionen-und-verbindlichkeit)
- [2. Lesender Serverbefund](#2-lesender-serverbefund)
- [3. HTTP-Vertrag und Routen](#3-http-vertrag-und-routen)
- [4. Inventory und Idempotenz](#4-inventory-und-idempotenz)
- [5. Upload und Wiederholung](#5-upload-und-wiederholung)
- [6. Album-Inventar und Sync](#6-album-inventar-und-sync)
- [7. Metadatenkatalog](#7-metadatenkatalog)
- [8. Soll-Schema](#8-soll-schema)
- [9. Beziehungen, Zugriffe und Transaktionen](#9-beziehungen-zugriffe-und-transaktionen)
- [10. Soll-Ist-Abgleich und offene Abweichungen](#10-soll-ist-abgleich-und-offene-abweichungen)
- [11. Reproduzierbare lesende Schemaabfragen](#11-reproduzierbare-lesende-schemaabfragen)
- [12. Prüfbericht und Grenzen](#12-prüfbericht-und-grenzen)

## 1. Quellen, Versionen und Verbindlichkeit

Kennzeichnung im gesamten Dokument:

- **[Q]** direkt aus dem festgelegten GitHub-Quellstand abgeleitet; keine Aussage über dessen Installation.
- **[S]** am 26.10.2026 direkt auf dem Testhost lesend beobachtet.
- **[H]** historischer Bericht, heute nicht erneut nachgewiesen.
- **[U]** derzeit nicht verifizierbar; weder Erfolg noch Abwesenheit wird unterstellt.

**[Q] Maßgeblich für die veröffentlichte Spezifikation ist das GitHub-Release
mit seinem konkreten Commit und seinen Migrationen.** Die zusätzliche, vom
Auftrag vorgegebene Katalogspezifikation ist der letzte getestete und eingecheckte
Stand von [PR #8](https://github.com/frake65/photos-connector-server/pull/8).
Dieser war bei der GitHub-Abfrage am 26.10.2026 **offen, nicht gemergt**.
Er darf nicht als bereits veröffentlichtes Release bezeichnet werden.
Der lokal vorhandene Release-Tag `v0.9.1` löst dagegen zu
`a40557b71ee94c02f9f15742f0a51e36744e4529` auf, zugleich PR-Basis.
Der aktuelle Release-Asset-Download wurde nicht erneut verifiziert.
Versionsnummer `0.9.1` allein unterscheidet Release, PR-Paket und späteres
Testpaket folglich nicht. Für die hier beschriebene erweiterte Spezifikation
entscheidet der SHA des PR-Stands; für das veröffentlichte Release entscheidet
dessen eigener Commit. Insbesondere ist der Katalog eine **experimentelle
Erweiterung gegenüber dem Release-Tag**, keine belegte Release-Funktion.

| PR-Commit | Bedeutung laut Code und PR-Bericht |
| --- | --- |
| `1c851e2ac22f1b5d96bf6e5fb5250c238b121af5` | Kataloggrundlage |
| `9ef3bc36e58b35f610046510e0233cf04f166aed` | Pagination nach gefilterten Nextcloud-Suchzeilen; Recovery-Registrierung über Bootstrap |
| `4ad4a3122981fe831f234f6537fde3d22a4a345c` | Update vor Insert bei bestehenden Katalogschlüsseln für PostgreSQL |
| `15ab7afa04ed4abed063c07c4eb97e43caea9f2a` | Existenzabfrage wählt tatsächliche Schlüsselspalte |

Die drei Korrekturcommits sind Vorfahren des dokumentierten Heads; GitHub meldet
vier PR-Commits. Die Review-Liste enthielt keine formalen Reviews: „drei
Reviewkorrekturen“ bezeichnet hier diese drei Fixes, keine nachgewiesene
GitHub-Freigabe.

**[H]** Der PR-Bericht nennt für diesen Head bestandene PHP-/Standalone-/Paketprüfungen
und einen isolierten Nextcloud-35-/PostgreSQL-Lauf mit 1.251 synthetischen Dateien,
27 Suchaufrufen, 51 s Laufzeit, 29 ms maximaler gemessener Batchzeit und
44.564.480 Bytes Prozess-Speichermaximum. Angegebener Paket-SHA-256:
`d224c1845771cbd8444acd0e61c026d9b5ef4e7585eeab4b8ae8275744f3de68`.
Diese Angaben wurden aus dem PR übernommen, nicht erneut ausgeführt oder durch
heutige Messungen bestätigt. Ein reales Mount-Alias-Szenario blieb dort offen.

**[Q]** [appinfo/info.xml](../appinfo/info.xml) nennt 0.9.1, PHP ≥8.2 und
Nextcloud ausschließlich 35. Der [StatusController::status](../lib/Controller/StatusController.php)
liefert die hart codierte App-Version 0.9.1 und `protocols.inventory: 2`.
Das ist keine Schema- oder Migrationsbereitschaftsprüfung. Die Photos-Anbindung
akzeptiert exakt 7.0.0 oder 8.0.0 und prüft Mapper-Methoden:
[NextcloudAlbumAdapter::supportsVersion](../lib/Service/NextcloudAlbumAdapter.php).

**Lokaler Befund:** Der ursprüngliche Arbeitsordner steht auf
`46f18b3` (`codex/asset-reconciliation-foundation`) mit zahlreichen vorhandenen
Änderungen, einschließlich anderer Routen und Katalogdateien. Er wurde nicht
als Spezifikation benutzt und nicht verändert. Dokumentations-Worktree:
`/private/tmp/photos-connector-pr8-docs`, detached HEAD des vollständigen PR-SHA.
Nur README und Dokumentationsdateien werden darin geändert.

## 2. Lesender Serverbefund

**[S]** SSH-Ziel `192.168.0.139`, Hostname `DietPi`; Beobachtungsbeginn
`2026-10-26T07:49:49Z` (08:49:49 MEZ). Keine sonstigen Server wurden geprüft.

| Merkmal | Befund und Beleg | Klasse |
| --- | --- | --- |
| Proxy | `apc-nc35-it-proxy`: `exited`, restarts 0, OOM false | S, Docker-Status |
| Nextcloud-Web | `apc-nc35-it-web`: `exited`, restarts 0, OOM false; gespeichertes Health-Feld `starting` ist kein aktueller Gesundheitsnachweis | S |
| Datenbank | `apc-nc35-it-db`: `exited`, restarts 0, OOM false, Health-Feld `starting` | S |
| Nextcloud-Dateiversion | `35.0.1`, intern `35.0.1.1` aus persistentem `version.php` | S, keine laufende Instanz |
| Wartungsmodus | ausdrücklich `true` in persistenter `config.php` | S, kein Bootstrap |
| DB-Konfiguration | `dbtype=pgsql`, Tabellenpräfix `oc_` | S, nur diese Felder extrahiert |
| PostgreSQL | persistentes `PG_VERSION`: `16`; Container-Image `postgres:16.10-alpine3.21` | S |
| Tatsächliche PostgreSQL-Patchversion | `SHOW server_version` nicht möglich; Image-Name beweist keine laufende Version | U |
| App-Mount | Docker-Mount verweist auf `/tmp/apc-nc35-luft-runtime/apc-nc35-integration-0/stage/apple_photos_connector`; dieses Host-Verzeichnis fehlt | S |
| Installierte App-Dateiversion / Commit / Hash | Mount-Dateien nicht verfügbar, daher kein Vergleich mit PR-Head möglich | U |
| App-Aktivierung / installierte DB-App-Version | `oc_appconfig.enabled` und `installed_version` nicht abfragbar | U |
| Registrierte Migrationen einschließlich `009300` | DB gestoppt, nicht abfragbar | U |
| Vorhandene Tabellen, Spalten einschließlich `lease_generation`, Indizes, Constraints | DB gestoppt, nicht abfragbar | U |

Quellenpfade auf dem Host: persistentes Nextcloud-Verzeichnis
`/mnt/nc/dietpi_userdata/docker-data/volumes/apc_nc35_it_html/_data`,
PostgreSQL-Verzeichnis
`/mnt/nc/dietpi_userdata/docker-data/volumes/apc_nc35_it_pgdata/_data`.
Die App-Mount-Angabe stammt aus `docker inspect` mit gezielt ausgewählten
Feldern; es wurden keine Container-Umgebungsvariablen ausgegeben.
Es wurde keine Kopie aus dem Container-Layer als Ersatz für den fehlenden Mount
interpretiert und keine Datenbankdatei mit einem neuen Server geöffnet.

**[H]** Im vorherigen Chat „Audit fortsetzen“ wurde am 17.10.2026 ein späteres
Testpaket bei gleicher App-Version 0.9.1 beschrieben: Paket-SHA-256
`5fc0bca82d01e7c9fed44c728f8f9be28941d7fe6cd60bc6b22d35642f460e9d`,
neue Migration `009300`, zuvor registrierte `009200` und fehlende
`lease_generation`. Der einmalige spätere Upgrade-Helfer lieferte keine sichtbare
Erfolgsmeldung. **Das ist keine bestätigte erfolgreiche Migration.** Dieser
historische Paketstand ist nicht der GitHub-Head von PR #8. Heute sind weder
seine Installation noch seine Registrierung nachweisbar. Der damalige
„Container laufen/gesund“-Befund ist durch den heutigen Zustand überholt.

Der geplante lesende SQL-Check verwendet echte PostgreSQL-Parameter `$1`, `$2`
über `PREPARE`/`EXECUTE` (Abschnitt 11). Er wurde **nicht ausgeführt**: Schon der
vorgelagerte Lesezugriff via `docker exec` scheiterte mit „container … is not
running“. Damit existiert kein SQL-Ergebnis, auch kein „0 Treffer“-Nachweis.
Es gab keinen Retry mit unsauberer Shell-Interpolation und keinen Startversuch.

## 3. HTTP-Vertrag und Routen

Alle folgenden Verträge **[Q]**. Basis ist
`https://cloud.example/index.php/apps/apple_photos_connector`.
Die neun tatsächlich registrierten App-Routen stehen vollständig in
[appinfo/routes.php](../appinfo/routes.php). Es gibt in diesem SHA keine
Reconciliation-/Scan-Management-Routen des anderen lokalen Entwicklungszweigs,
keine Katalog-Listen-/Export-/Resume-/Cancel-/Delete-Route und keine
Registrierungsroute außerhalb von Inventory.

Jede Aktion trägt `NoAdminRequired` und `NoCSRFRequired`, aber kein
`PublicPage`: normale authentifizierte Benutzer genügen, Administratorrechte
sind nicht erforderlich. Zusätzlich verlangen alle Controller eine angemeldete
Nextcloud-Session **und** einen Authorization-Header mit Präfix `basic `
(case-insensitive). Ein Cookie allein genügt nicht. Nextcloud validiert die
Zugangsdaten; empfohlen sind HTTPS und App-Passwort. Der Controller prüft nicht
selbst, ob ein akzeptiertes Basic-Passwort tatsächlich ein App-Passwort ist.
Benutzeridentität stammt ausschließlich aus `IUserSession`, nicht aus JSON.
Framework, Proxy und Wartungsmodus können vor dem Controller abweichende
Antworten erzeugen; unten sind ausschließlich explizite App-Antworten erfasst.
Keine App-CORS-Freigabe wird registriert.

| Methode | Pfad | Symbol | Eingabe | Erfolg | Explizite Fehlerstatus |
| --- | --- | --- | --- | --- | --- |
| GET | `/api/v1/status` | `StatusController::status` | keine | 200: `status,app,version,protocols` | 401 |
| POST | `/api/v1/inventory` | `InventoryController::create` | JSON `source,assets` | 200: `runId,summary,assets` | 400,401,409,415,500,503 |
| POST | `/api/v2/inventory` | `InventoryController::createV2` | wie v1 + UUID-Header `Idempotency-Key` | 200: gespeicherte/neue Inventory-Antwort | 400,401,409,415,500,503 |
| POST | `/api/v1/uploads/prepare` | `UploadController::prepare` | JSON `sourceId,runId,uploadId,bytes,sha256,folder?` | 200: `assetId,path,bytes,sha256,state` | 400,401,415,500 |
| POST | `/api/v1/uploads/complete` | `UploadController::complete` | JSON `sourceId,runId,uploadId,status,path?` | 200: IDs, Status, Upload-Zähler | 400,401,415,500 |
| POST | `/api/v1/albums/inventory` | `AlbumController::inventory` | `source,albums` aus Nextcloud-Requestparametern | 200: `albums,count,membershipsSkippedUnknown` | 400,401,500 |
| POST | `/api/v1/albums/sync` | `AlbumController::sync` | `sourceId,selectedAlbumIDs?,selectedAssetIDs?` | 200: `status,summary` | 400,401,500 |
| POST | `/api/v1/catalog/scans` | `MetadataCatalogController::start` | JSON `folderId` | 202: `{scan:…}`, auch bei Wiederverwendung | 400,401,404,415,500 |
| GET | `/api/v1/catalog/scans/{scanId}` | `MetadataCatalogController::status` | Pfadparameter | 200: `{scan:…}` | 400,401,404,500 |

Controllerquellen: [InventoryController](../lib/Controller/InventoryController.php),
[UploadController](../lib/Controller/UploadController.php),
[AlbumController](../lib/Controller/AlbumController.php),
[MetadataCatalogController](../lib/Controller/MetadataCatalogController.php).

POSTs als `application/json` senden. Inventory, Upload und Katalogstart prüfen
den Medientyp explizit (Parameter wie `; charset=utf-8` sind zulässig). Die
Albumaktionen prüfen ihn **nicht** explizit; dafür darf keine App-415-Antwort
versprochen werden. Ihre Parameterauswertung erfolgt über `IRequest::getParams`.

### Fehlerformate und Versionierung

Die App besitzt kein einheitliches globales Fehler-Envelope:

| Bereich | Fehlertext / Code und HTTP-Status |
| --- | --- |
| Status, Album | 401 `{"error":"Authentication required"}` |
| Inventory | 401 `Authentication required` oder `HTTP Basic authentication with an app password required`; 415 `Content-Type application/json required` |
| Inventory v1 | 400 Validierungsnachricht mit `runId`; 409 `Concurrent source registration; retry the inventory` mit `runId`; 500 `Inventory processing failed` mit `runId`; 503 `Unable to create inventory run` ohne garantierte Run-ID |
| Inventory v2 | 400 Validierungsnachricht; 409 `Idempotency key conflicts with a different request`; 503 bei DB-Exception, sonst 500 `Inventory processing failed`; kein zugesagtes Fehler-`runId` |
| Upload | 401 `HTTP Basic authentication required`; 415 JSON-Medientypfehler; 400 `{error:Nachricht,code:…}`; 500 `Unable to record upload result` |
| Album-Inventar | 400 `Invalid album inventory`, `Invalid album membership list`, `Conflicting album membership lists`, `Source must be registered first`; 500 `Album inventory failed` |
| Album-Sync | 400 `Invalid album sync request` oder `Invalid album selection`; 500 `Album sync failed`; einzelne Operationsfehler ergeben 200 `partial` mit Fehlerliste |
| Katalog | `{ "error": { "code": "…" } }`; keine freien internen Exception-Texte |

Upload-400-Codes werden durch Teilstringvergleich der Fehlermeldung in
`UploadController::respond` bestimmt, nicht durch einen vollständigen
Exception-Typvertrag:

| Code | Nachrichtenbedingung |
| --- | --- |
| `content_changed` | `Original content changed` |
| `target_conflict` | `No free upload target` oder `Mapped file content changed` |
| `invalid_ticket` | `Upload was not requested`, `Completed inventory required`, `Asset unavailable`, `Asset already uploaded` |
| `invalid_folder` | `Invalid upload folder` |
| `invalid_request` | `Source, run, upload, byte count` |
| `unknown` | alle übrigen `InvalidArgumentException`, auch `Upload ticket expired`, `Upload superseded`, `Retarget no longer authorized`, ungültige IDs/Status, falscher Bestätigungspfad und Hash-Mismatch bei Complete |

`/api/v1` bleibt für Upload, Alben, Status und Katalog bestehen, während nur
Inventory `/api/v2` besitzt. `protocols.inventory=2` ist die höchste angebotene
Inventory-Version, keine Version des Katalogs. Ein mitgesendetes Albumfeld
`version:1` wird im Controller nicht ausgewertet. Die vorhandenen
[JSON-Schemas](../protocol/README.md) sind ergänzende Beispiele; insbesondere
Upload-Erweiterungen und Albumfelder sind nicht vollständig darin modelliert.
Bei Widersprüchen gilt der festgelegte Controller-/Service-Code.

Synthetischer Status, keine am Testserver erhobene HTTP-Antwort:

```http
GET /index.php/apps/apple_photos_connector/api/v1/status HTTP/1.1
Host: cloud.example
Authorization: Basic <synthetischer-Platzhalter>
```

```json
{"status":"ok","app":"apple_photos_connector","version":"0.9.1","protocols":{"inventory":2}}
```

## 4. Inventory und Idempotenz

**[Q]** Belege: [InventoryValidator::validate](../lib/Service/InventoryValidator.php),
[InventoryService::ingest / ingestIdempotent / processWithinTransaction](../lib/Service/InventoryService.php),
[AssetIdentity::key / lookupKeys](../lib/Service/AssetIdentity.php),
[InventoryRepository](../lib/Db/InventoryRepository.php),
[ImportRun](../lib/Db/ImportRun.php).

`source` ist ein Objekt mit `sourceId` (UUID), `name` (1–255 Bytes), optional
`createdAt` (RFC3339 oder null). UUIDs werden kleingeschrieben. `assets` ist eine
Liste mit **höchstens 10.000** Einträgen; leere Liste zulässig. Pro Eintrag:

| Feld | Vertrag |
| --- | --- |
| `localIdentifier` | erforderlich, nichtleer, ≤4096 Bytes |
| `cloudIdentifier` | optional/null, sonst nichtleer, ≤16384 Bytes |
| `filename` | optional/null, sonst nichtleer, ≤4096 Bytes; Upload kann später strengere Namensprüfung ablehnen |
| `mediaType` | erforderlich, `image`, `video`, `audio` oder `unknown` |
| `creationDate` | optional/null, gültiges RFC3339 mit Zeitzone und maximal 6 Nachkommastellen |

Strings dürfen kein NUL enthalten; Limits sind Bytes. Zeitwerte werden zu UTC
mit Mikrosekunden normalisiert. Zusatzfelder werden für die normalisierten
Inventory-Daten ignoriert. Die Source wird über `(user_id,source_id)` registriert
oder aktualisiert; bei bestehenden Sources ändern sich Name und `last_seen_at`,
nicht `created_at`.

Assets werden innerhalb eines Benutzers und einer Source mit exakten,
case-sensitiven opaken Apple-Identifiern erkannt. Mit Cloud-ID zählt der
Cloud-Schlüssel; ohne Cloud-ID gilt lokaler Fallback, der auch einen früheren
Cloud-Datensatz finden kann. Eine neue Cloud-ID wird nicht automatisch mit
bestehendem lokalem Asset zusammengeführt. Verschiedene Sources werden nicht
als ein Asset zusammengelegt. Bekannte Assets erhalten nur aktualisiertes
`last_seen_at`; fehlende Einträge bleiben unangetastet.

`known` bedeutet: aktuelles Upload-Target vorhanden und dessen Datei existiert
im Benutzerdateisystem. Das Inventory hasht sie nicht. Ohne bestätigtes Target
oder bei fehlender aktueller Datei folgt `new` und ein Ticket. Mehrfachnennungen
eines Assets in einem Request teilen dasselbe Ticket, behalten aber ihre
Antwortposition und zählen einzeln in `seen/new/known`. `assetId` in Tickets
ist ein String. Ein leeres Inventory aktualisiert die Source und erzeugt einen
abgeschlossenen Run, entfernt aber nichts.

Synthetisches Inventory v2 (alle UUIDs und Identifier sind Beispieldaten):

```http
POST /index.php/apps/apple_photos_connector/api/v2/inventory HTTP/1.1
Host: cloud.example
Authorization: Basic <synthetischer-Platzhalter>
Content-Type: application/json
Idempotency-Key: 11111111-1111-4111-8111-111111111111

{"source":{"sourceId":"22222222-2222-4222-8222-222222222222","name":"Beispielbibliothek"},"assets":[{"localIdentifier":"example/L0/1","cloudIdentifier":"example-cloud-1","filename":"example.jpg","mediaType":"image"}]}
```

```json
{"runId":"33333333-3333-4333-8333-333333333333","summary":{"seen":1,"new":1,"known":0},"assets":[{"cloudIdentifier":"example-cloud-1","state":"new","upload":{"uploadId":"44444444-4444-4444-8444-444444444444","assetId":"42"}}]}
```

Bei bestätigter Datei lautet der Asset-Eintrag
`{"cloudIdentifier":"example-cloud-1","state":"known","upload":null}`.

**v1-Run:** `running` wird in eigener Transaktion vor Validierung gespeichert.
Source/Assets/Tickets und Abschluss `completed` werden danach gemeinsam
committed. Fehler rollen diese Verarbeitung zurück und setzen denselben Run in
einer weiteren Transaktion auf `failed`, mit `validation_error`,
`database_error` oder `processing_error`. Bei ungültiger Source darf dessen
`source_id` null sein. Bei Prozess-/DB-Ausfall kann `running` liegenbleiben;
keine automatische Run-Recovery. `completed_at` betrifft das Inventory,
nicht den Abschluss aller Uploads. Ein verlorener Commit-ACK darf einen schon
abgeschlossenen Run nicht nachträglich als fehlgeschlagen markieren.

**v2:** `Idempotency-Key` ist erforderlich, UUID-Version 1–8 mit RFC-Variant,
case-insensitiv angenommen und kleingeschrieben. Eindeutig pro Benutzer,
**nicht** pro Source. Fingerprint ist SHA-256 über JSON aus normalisierter
Source und Assetliste. Reihenfolge der Assets zählt; normalisierte Datumswerte
und ignorierte Zusatzfelder bestimmen den Vergleich, nicht rohe Requestbytes.
Reservierung, Run, Assets/Tickets und gespeicherte vollständige Antwort gehören
zu **einer** Transaktion. Gleicher Key und Fingerprint liefern dieselbe
Antwort mit derselben Run-ID und denselben Tickets, auch wenn später Uploads
stattfanden. Gleicher Key mit anderer Source oder anderem normalisiertem
Inhalt ergibt 409. Fehlgeschlagene Verarbeitung reserviert den Key nicht
dauerhaft; nach mehrdeutigem Commit wird ein vorhandenes Ergebnis erneut
gelesen. Es gibt keine konfigurierte Ablaufzeit oder automatische Bereinigung
der Idempotenzdaten. Bei neuen Batches neue Keys verwenden.

**Wiederholung:** Bei Timeout, Transportfehler oder vorübergehendem 5xx v2 mit
demselben Key und unveränderten normalisierten Daten wiederholen; bei 409
Inhalt/Key klären. v1-Wiederholung erzeugt einen neuen Run, es gibt dort kein
Response-Replay. Für konkurrierende erstmalige Source-Anlage erlaubt v1 einen
Retry nach 409. Die App definiert kein `Retry-After` und kein Backoff-Intervall.

## 5. Upload und Wiederholung

**[Q]** [UploadTargetService::prepare / validateFolder / filename](../lib/Service/UploadTargetService.php),
[UploadService::acknowledge](../lib/Service/UploadService.php),
[UploadTicketPolicy](../lib/Service/UploadTicketPolicy.php),
[UploadedFileLocator](../lib/Service/UploadedFileLocator.php),
[UploadController::respond](../lib/Controller/UploadController.php).

1. Inventory liefert Ticket. Prepare benötigt dessen `sourceId`, `runId`,
   `uploadId`, integer `bytes≥0`, SHA-256 als genau 64 kleine Hexzeichen und
   optional `folder`. Die drei IDs prüft Prepare zunächst auf Stringtyp;
   ihre tatsächliche Bindung wird über Run/Ticket/Benutzer/Source geprüft.
2. Prepare reserviert ein persistentes Target und liefert den maßgeblichen
   relativen Pfad im Benutzerdateibaum. `folder` entfällt zugunsten
   `Photos/Apple Photos Connector`. Eigene Ordner: gültiges UTF-8, 1–1500 Bytes,
   Segmente 1–255 Bytes, kein leeres Segment, `.`, `..`, Backslash oder
   Steuerzeichen. Keine führenden/abschließenden Slashes.
3. `state=missing`: Datei über **Nextcloud-WebDAV** an genau diesen Pfad senden,
   nach Möglichkeit bedingt mit `If-None-Match: *`. `state=present`: vorhandene
   Bytes und SHA stimmen, PUT überspringen, Complete senden.
4. `state=contentAlreadyPresent`: ein zuvor bestätigter, erneut verifizierter
   Inhalt wurde atomar verknüpft; weder PUT noch Complete erforderlich.
   Diese benutzergebundene Wiederverwendung kann Source-Grenzen überbrücken,
   führt aber keine Assetidentitäten zusammen. Targets aus demselben gerade
   laufenden Source-Run dürfen nicht kaskadierend wiederverwendet werden.
5. Complete mit `status=uploaded` und exakt reserviertem `path` prüft echte
   Dateibytes unter Shared Lock, setzt aktuelle Zuordnung, Content-Beleg,
   Ticketstatus und Run-Uploadzähler atomar. Mit `status=failed` wird der Fehler
   gespeichert, ohne erfolgreiche Dateizuordnung zu behaupten.

Synthetisches Prepare; Hash ist SHA-256 der drei Beispielbytes `abc`:

```json
{"sourceId":"22222222-2222-4222-8222-222222222222","runId":"33333333-3333-4333-8333-333333333333","uploadId":"44444444-4444-4444-8444-444444444444","bytes":3,"sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","folder":"Photos/Example/2026/10"}
```

HTTP 200:

```json
{"assetId":"42","path":"Photos/Example/2026/10/example.jpg","bytes":3,"sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","state":"missing"}
```

Synthetisches Complete, gleicher Source-/Run-/Uploadkontext:

```json
{"sourceId":"22222222-2222-4222-8222-222222222222","runId":"33333333-3333-4333-8333-333333333333","uploadId":"44444444-4444-4444-8444-444444444444","status":"uploaded","path":"Photos/Example/2026/10/example.jpg"}
```

```json
{"runId":"33333333-3333-4333-8333-333333333333","uploadId":"44444444-4444-4444-8444-444444444444","status":"uploaded","summary":{"uploaded":1,"failed":0}}
```

Complete akzeptiert bei IDs nur kleine Hexzeichen/Bindestriche mit Gesamtlänge
36 (keine vollständige UUID-Strukturprüfung). Erlaubte Status sind exakt
`uploaded` und `failed`. Ein erfolgreicher Replay muss wieder `uploaded` und
denselben Ticket-Targetpfad nennen; Zähler werden aus Ticketzuständen neu
bestimmt, nicht pro Aufruf erhöht. `failed`-Tickets können durch erfolgreiches
Prepare wieder `pending` werden; dabei wird deren `created_at` erneuert.

Pending-Tickets verfallen nach **86.400 s**, geprüft bei Prepare/Complete in
einer vorgelagerten eigenen Transaktion (`expirePendingTicket`). Der Status
wird `expired`, Zeilen werden nicht gelöscht. Für einen neuen Versuch neues
Inventory anfordern; ein v2-Replay eines alten Keys erneuert das Ticket nicht.

Targets behalten ihre Pfade über Runs. Aktive oder nachweislich recoverbare
Reservierungen behalten ihren Ordner. Fehlende historische, inaktive
Reservierungen können bei neuem Ordnerwunsch übersprungen werden. Vorhandene
fremde Dateien bleiben erhalten. Kollisionsversuche liegen bei 0–99:
Originalname, dann `--apc-<assetId>`, danach `--apc-<assetId>-<n>` vor der
Erweiterung. Nach 100 Versuchen Fehler `target_conflict`. Originalnamen dürfen
nicht leer, `.`/`..` sein oder Slash, Backslash bzw. Steuerzeichen enthalten.

`current_upload_target_id` ist alleinige aktuelle Zuordnung. Retargeting wird
serverseitig mit `retarget_allowed` und dem beim Ticket gespeicherten
`base_target_id` freigegeben; veraltete oder überholte Tickets dürfen kein neues
aktuelles Target erzwingen. Alte Targets bleiben Historie. Geänderte Original-
Größe/Hash sind kein neuer erlaubter Versionsstand, sondern `content_changed`.

Nach verlorenem PUT-Ergebnis erneut Prepare verwenden: `present` ermöglicht
Bestätigung ohne zweite Datei. Bei WebDAV-412 erneut Prepare statt blindem
Überschreiben. Unklare Inhaltsprüfung bricht ab; kein spekulativer neuer Name.
WebDAV ist keine registrierte Connectorroute und keine gemeinsame Transaktion
mit der App-Datenbank. Ein Prepare kann Ordner erzeugen, auch wenn eine spätere
DB-Operation scheitert. Server-Hashing liest in 1-MiB-Blöcken. Es gibt keinen
Connector-Chunk-Upload und kein eigenes maximales Datei-Byte-Limit; tatsächliche
WebDAV-, Proxy-, PHP- und Speicherlimits sind hier nicht erhoben. Die in älteren
Dokumenten genannten drei parallelen Clientuploads sind keine Servergarantie.

## 6. Album-Inventar und Sync

**[Q]** Belege: [AlbumController::inventory / sync](../lib/Controller/AlbumController.php),
[AlbumIdentity::key](../lib/Service/AlbumIdentity.php),
[AlbumSyncOrchestrator::sync](../lib/Service/AlbumSyncOrchestrator.php),
[AlbumResolutionService::resolve](../lib/Service/AlbumResolutionService.php),
[AlbumMembershipService::add](../lib/Service/AlbumMembershipService.php),
[NextcloudAlbumAdapter](../lib/Service/NextcloudAlbumAdapter.php).

Inventory erfordert registrierte Source, UUID-`source.sourceId`, nichtleeren
`source.name` und Liste `albums`. Je Album: nichtleere Strings
`localIdentifier`, `name`; `kind` exakt `album` oder `folder`;
`cloudIdentifier` und `parentLocalIdentifier` optional String/null.
`assets` oder Alias `assetIdentities` sind optionale Stringlisten, bei beiden
müssen sie identisch sein. Leere Identitäten und leere Werte hinter `cloud:`
oder `local:` sind ungültig. Ohne Präfix wird auf lokalen oder Cloud-Identifier
geprüft. Unbekannte Assetidentitäten werden ausgelassen und gezählt.
Es gibt hier kein explizites Controller-Limit für Listenlängen oder Stringbytes;
die Schema-Spalten und Infrastruktur begrenzen trotzdem die Speicherung.

Alben werden anhand `(user,source,local_identifier)` angelegt/aktualisiert.
Bekannte Mitgliedschaften werden nicht neu eingefügt; deren `last_seen_at`
wird im aktuellen Code bei Wiederholung nicht aktualisiert. Fehlende Alben
und Mitgliedschaften werden nicht entfernt. Leere Alben bleiben möglich.

```json
{"source":{"sourceId":"22222222-2222-4222-8222-222222222222","name":"Beispielbibliothek"},"albums":[{"localIdentifier":"example-album","name":"Beispiel","kind":"album","assets":["cloud:example-cloud-1"]}]}
```

```json
{"albums":[7],"count":1,"membershipsSkippedUnknown":0}
```

Sync: `sourceId` erforderlich; `selectedAlbumIDs` und `selectedAssetIDs`
optional Stringlisten (auch leere Strings werden hier nicht separat abgewiesen).
Ohne beide Filter alle gespeicherten Nicht-Ordner-Alben. Explizite Albumauswahl
akzeptiert Albumidentität (`cloud:`/`local:`), lokalen oder Cloud-Identifier.
Wenn Albumauswahl fehlt oder leer ist und Assetauswahl vorhanden ist, werden
Alben mit einer passenden **importierten** Mitgliedschaft ausgewählt. Eine
explizite nichtleere Albumauswahl ist maßgeblich. Einmal ausgewählte Alben
bekommen alle importierten Mitgliedschaften, nicht nur die ausgewählten Assets;
keine transitive Ausweitung auf weitere Alben. `selectedAlbumIDs=[]` ohne
Assetauswahl wählt nichts. Ordner werden übersprungen.

```json
{"sourceId":"22222222-2222-4222-8222-222222222222","selectedAlbumIDs":["local:example-album"]}
```

```json
{"status":"completed","summary":{"albumsSeen":1,"albumsCreated":1,"albumsReused":0,"foldersSkipped":0,"membershipsSeen":1,"membershipsCreated":1,"membershipsReused":0,"membershipsSkippedNotImported":0,"errors":[]}}
```

Photos-Zuordnung verwendet bevorzugt Cloud-ID, sonst lokale ID; Namen sind
Anzeige, keine Identität. Photos-Alben werden angelegt oder wiederverwendet.
Ein fehlendes oder fremd besessenes gemapptes Photos-Album kann durch ein neues
eigenes Album ersetzt und per Compare-and-Set neu gebunden werden. Pending-
Mapping mit null-Ziel verhindert blindes Erzeugen eines zweiten Albums.
Mitgliedschaften prüfen Benutzer, Source sowie tatsächliche Datei-ID am
aktuellen Pfad; vorhandene Mitgliedschaften werden wiederverwendet. Photos
wird über dessen Mapper angesprochen, nicht über eine hier definierte SQL-
Tabellenstruktur. Kein globaler Sync-Rollback; einzelne Fehler ergeben
`status=partial`, `errors` enthält Typ/IDs und `Album operation failed`.
Bei globaler Exception HTTP 500; unter `OC_DEBUG` kann das Fehlerobjekt
zusätzliche `diagnostic`-Felder für Stufe, Klasse und Kontext enthalten.
Fehlendes Album-Inventar ergibt 200 mit leerer Zusammenfassung.

## 7. Metadatenkatalog

**[Q] Experimenteller PR-8-Vertrag.** Belege:
[MetadataCatalogController](../lib/Controller/MetadataCatalogController.php),
[MetadataCatalogService::start / process / recover / present](../lib/Service/MetadataCatalogService.php),
[MetadataCatalogRepository](../lib/Db/MetadataCatalogRepository.php),
[CatalogSearchQuery](../lib/Service/CatalogSearchQuery.php),
[MetadataCatalogWorkerJob::run](../lib/BackgroundJob/MetadataCatalogWorkerJob.php),
[MetadataCatalogRecoveryJob::run](../lib/BackgroundJob/MetadataCatalogRecoveryJob.php),
[Application::boot](../lib/AppInfo/Application.php).

### Start und Status

Start erwartet `folderId` als positiven Integer oder dezimale Ziffernfolge.
Der Ordner muss über `getUserFolder(user)->getById(folderId)` sichtbar und
lesbar sein. Die API lässt keine fremde Benutzer-ID oder globale Dateisuche
zu. Gleicher Benutzer/Ordner mit aktivem Job liefert diesen Job mit HTTP 202
zurück; keine Idempotency-Key-Auswertung. Nach terminalem Job erzeugt erneuter
Start eine neue Scan-ID. Verschiedene Benutzer/Ordner sind getrennte Scopes.

```http
POST /index.php/apps/apple_photos_connector/api/v1/catalog/scans HTTP/1.1
Host: cloud.example
Authorization: Basic <synthetischer-Platzhalter>
Content-Type: application/json

{"folderId":123}
```

Synthetischer vollständiger Start-Response, HTTP 202:

```json
{"scan":{"scanId":"55555555-5555-4555-8555-555555555555","folderId":123,"state":"queued","offset":0,"createdAt":"2026-10-26T08:00:00Z","updatedAt":"2026-10-26T08:00:00Z","startedAt":null,"completedAt":null,"counters":{"nodesVisited":0,"filesCatalogued":0,"unsupported":0,"inaccessible":0,"changedDuringScan":0,"pages":0,"lastBatchItems":0,"lastBatchMilliseconds":0,"maxBatchMilliseconds":0,"processPeakMemoryBytes":0,"etagRestarts":0,"incomplete":false},"errorCode":null}}
```

`GET /api/v1/catalog/scans/55555555-5555-4555-8555-555555555555`
liefert HTTP 200 mit derselben Objektform und aktuellen Werten. Scan-ID-Prüfung:
36 Hex-/Bindestrichzeichen, case-insensitiv, keine vollständige UUID-Struktur.
Fremde und unbekannte Scans ergeben gleichermaßen 404 `scan_not_found`.
Status ist eine DB-Abfrage und stößt selbst keinen Worker an. Es gibt keinen
HTTP-Fortsetzungs-Cursor und keinen Metadaten-Exportendpunkt.

| Fehlerstatus | Katalogcode |
| --- | --- |
| 400 | `invalid_folder_id` beim Start; `invalid_scan_id` beim Status |
| 401 | `authentication_required` |
| 404 | `folder_unavailable` beim Start; `scan_not_found` beim Status |
| 415 | `json_required` nur beim Start |
| 500 | `catalog_scan_start_failed` oder `catalog_scan_status_failed` |

### Seiten, Leasing und Wiederaufnahme

Standardseite **50**, intern auf **1–100** geklemmt; die HTTP-API nimmt keinen
Batchgrößenparameter entgegen. Ein QueuedJob verarbeitet genau einen
`Folder::search`-Aufruf mit `LIKE '%'`, Sortierung `fileid ASC`, LIMIT/OFFSET.
Keine Dateiinhalte, Hashes oder Verzeichnisnamen werden im Katalog gespeichert.
Nur Files mit unterstütztem MIME werden katalogisiert; Suchseiten können auch
Ordner oder Mount-Aliasse liefern. `limitToHome=false` ist innerhalb des zuvor
aufgelösten sichtbaren Ordners kein Wechsel zu einer globalen Suche.

Unterstützte MIME-Typen: `image/jpeg`, `image/png`, `image/heic`, `image/heif`,
`image/gif`, `image/tiff`, `image/webp`, `image/bmp`, `video/quicktime`,
`video/mp4`, `video/x-m4v`, `video/mpeg`, `video/3gpp`, `video/3gpp2`,
`video/x-msvideo`, `video/x-matroska`.

Nextcloud 35 kann das ausgewählte Verzeichnis nach Anwendung von LIMIT
entfernen oder Cache-Zeilen zu mehreren Alias-Nodes auflösen. Daher erhöht eine
nichtleere sichtbare Seite den persistenten Offset um das **angeforderte Limit**,
nicht um Nodeanzahl. Eine kurze Seite ist kein Abschluss; erst leere sichtbare
Seite bei unverändertem Ordner-ETag gilt als Ende. Das ist die im Code
implementierte API-Annahme, kein garantierter Snapshot des Dateisystems.
Dedup innerhalb der Seite über Datei-ID, über den Scan über `(scan_id,file_id)`.
`filesCatalogued` zählt persistierte unterschiedliche Seen-Dateien;
`nodesVisited` zählt zurückgegebene Nodes und kann Aliasse/Ordner mehrfach zählen.
`unsupported` zählt ausgeschlossene MIME-Dateien; keine globale
Seen-Dedupgarantie für wiederholt ausgeschlossene Nodes.

Worker prüft Lesbarkeit/Unterordnung und liest MIME, Größe, mtime, ETag zweimal.
Änderung oder verloren gegangener Zugriff überspringt den Eintrag und setzt
`incomplete`. Nicht unterstützter MIME setzt allein kein `incomplete`.
Batchzeit wird vor `savePage` erfasst, umfasst also **keine DB-Persistenzzeit**.
Speicherwert ist das PHP-Prozessmaximum, kein isoliertes Batchmaximum.

| Mechanismus | Implementierter Wert / Verhalten |
| --- | --- |
| Jobzustände | `queued → running → queued` pro Seite; terminal `completed` oder `failed` |
| Aktiver Scope | SHA-256 von `user + NUL + folderId` in `active_key`; Unique-Index pro Benutzer/Ordner/aktivem Key |
| Claim | Compare-and-Set auf `scan_id,state,updated_at`; laufender Job mit noch gültiger Lease wird abgewiesen |
| Lease | 900 Sekunden, danach erneuter Claim möglich |
| Attempts | Erhöhung nur bei erneuter Übernahme eines `running`-Jobs; bei `attempts>8` Fehler `worker_attempt_limit`, keine Begrenzung normaler Seitenanzahl |
| Recovery | TimedJob alle 300 s gemäß Nextcloud-Scheduler; queued/abgelaufene Jobs, älteste zuerst, standardmäßig 50, internes Limit 1–100 |
| Queue | argumentidentische Workerjobs werden nicht doppelt angelegt; Worker erlaubt parallele Ausführung, Claim soll gleichen Scan serialisieren |
| Fortsetzung | persistenter Offset und Seen-Zeilen; `recover()` stellt Jobs erneut mit Batchgröße 50 ein |

**Lease-Grenze dieses SHA:** Es gibt **kein `lease_generation` und kein
Fencing-Token**. `savePage` und `restart` binden ihre Updates nicht an eine
Claim-Generation; `updated_at` hat Sekundenauflösung. Der Claim-Vergleich ist
keine Garantie, dass ein alter Worker nach Leaseablauf keine Ergebnisse mehr
schreibt. Eine solche Garantie darf nicht aus dem späteren Testpaket in diese
Spezifikation übernommen werden.

### ETag-Wechsel und Fehler

Vor und nach einer Suchseite wird der Ordner-ETag verglichen. Bis zu drei
Neustarts setzen Offset und Zähler zurück; Seen-Zeilen des Scans und
Katalogzeilen dieses Scopes mit `last_scan_id` dieses Scans werden transaktional
entfernt. Beim vierten Wechsel endet der Scan als `completed` mit
`incomplete=true`, `errorCode=folder_changed_too_often`. `completed` bedeutet
somit **nicht automatisch vollständig**. Zähler nach Neustart beziehen sich
auf den neu begonnenen Durchlauf, nicht auf kumulierte Arbeit.

Jobfehler werden als `failed` mit `folder_unavailable`, `worker_attempt_limit`
oder `catalog_scan_failed` gespeichert. Die erfolgreiche HTTP-Statusabfrage
bleibt dabei 200; Job-Fehler sind keine HTTP-500-Antwort. Allgemeine
Workerexceptions werden terminal gespeichert, nicht automatisch achtmal
wiederholt; das Attempts-Limit betrifft abgelaufene laufende Leases.
Scheitert auch die Fehlerpersistenz, kann der Job für Lease-Recovery liegenbleiben.
Ein Start kann DB-Zeile anlegen und anschließend an Queue-Einstellung scheitern;
Recovery bzw. erneutes Starten findet den aktiven Job wieder.

Keine automatische Stale-Cleanup-Regel für ältere Katalogzeilen, terminale
Jobs oder Seen-Zeilen ist implementiert. ETag-Neustart ist eine eng begrenzte
Bereinigung des laufenden Scans, kein allgemeiner Retentionjob. Der PR nennt
30 Tage als Diskussionsvorschlag, nicht als implementierte Frist.

## 8. Soll-Schema

Alle Tabellen hier **[Q]**, nicht live bestätigt. Tabellenpräfix logisch
weggelassen; auf dem Teststack ist `oc_` konfiguriert. Types sind die
Nextcloud/DBAL-Definitionen, keine behauptete introspektierte PostgreSQL-DDL:
`bigint`, `integer`, `boolean`, `text`, `varchar(n)`. Physische PostgreSQL-
Defaults/Sequenznamen oder automatisch erzeugte PK-Indexnamen hängen vom
Schemaadapter ab und bleiben ohne Introspektion offen.

Notation: **alle aufgeführten Spalten NOT NULL**, außer explizit `NULL`.
`id` bezeichnet `bigint`, autoincrement, Primärschlüssel. Für die drei
Katalogtabellen ist der Primärschlüssel separat angegeben. Standardwerte
bestehen nur, wo genannt; sonst kein expliziter Migrationsdefault. Zeitfelder
sind Strings, keine SQL-Timestamps; `mtime` ist Unixzeit, `bytes` Byteanzahl.
Gemeinsames Kürzel **Owner** = `user_id varchar(64), source_id varchar(36)`,
beide NOT NULL. Es gibt keine DB-Fremdschlüssel oder CHECK-Constraints in den
vier Migrationen; Beziehungen werden durch Anwendungscode geprüft.

### Migrationen und Tabellenübersicht

| Migration (`changeSchema`) | Tabellen |
| --- | --- |
| [Version008000Date20260910000000](../lib/Migration/Version008000Date20260910000000.php) | Sources, Assets, Runs, Uploads, Targets, Source-Alben, Mitgliedschaften, Photos-Mapping; lehnt schon vorhandene Basistabellen ab |
| [Version008600Date20260918000000](../lib/Migration/Version008600Date20260918000000.php) | Content-Identities und Content-Targets, additive Anlage; transaktionaler `postSchemaChange`-Backfill bestätigter Targets |
| [Version008800Date20260925000000](../lib/Migration/Version008800Date20260925000000.php) | Inventory-Idempotenz, additive Anlage |
| [Version009200Date20261016000000](../lib/Migration/Version009200Date20261016000000.php) | Metadatenkatalog, Seen, Jobs, additive Anlage |

Es gibt in diesem SHA weder `Version009000`, `Version009100` noch
`Version009300`. Nach einem frischen erfolgreichen Durchlauf dieses Standes
sind **14 App-Tabellen** vorgesehen. Die additiven Migrationen überspringen
bereits vorhandene Tabellen; deren bloße Registrierungszeile beweist daher
keine vollständige strukturelle Übereinstimmung.

### Basisschema: Spalten

| Tabelle | Vollständige Spalten (zusätzlich zu `id`, soweit angegeben) |
| --- | --- |
| `apc_sources` | `id`; Owner; `name varchar(255)`, `created_at varchar(32)`, `last_seen_at varchar(32)` |
| `apc_assets` | `id`; Owner; `local_identifier text`, `cloud_identifier text NULL`, `filename text NULL`, `media_type varchar(16)`, `creation_date varchar(32) NULL`, `first_seen_at varchar(32)`, `last_seen_at varchar(32)`, `nextcloud_file_id bigint NULL`, `nextcloud_path text NULL`, `uploaded_at varchar(32) NULL`, `current_upload_target_id bigint NULL` |
| `apc_import_runs` | `id`; `run_id varchar(36)`, `user_id varchar(64)`, `source_id varchar(36) NULL`, `started_at varchar(32)`, `completed_at varchar(32) NULL`, `status varchar(16)`, `error_code varchar(32) NULL`, `assets_seen bigint DEFAULT 0`, `assets_new bigint DEFAULT 0`, `assets_known bigint DEFAULT 0`, `assets_uploaded bigint DEFAULT 0`, `assets_failed bigint DEFAULT 0` |
| `apc_uploads` | `id`; Owner; `upload_id varchar(36)`, `run_id varchar(36)`, `asset_id bigint`, `filename text NULL`, `status varchar(16)`, `created_at varchar(32)`, `retarget_allowed boolean DEFAULT false`, `base_target_id bigint NULL`, `target_id bigint NULL` |
| `apc_upload_targets` | `id`; Owner; `asset_id bigint`, `bytes bigint`, `attempt bigint`, `sha256 varchar(64)`, `path_key varchar(64)`, `filename text`, `path text` |
| `apc_source_albums` | `id`; Owner; `name varchar(255)`, `created_at varchar(32)`, `last_seen_at varchar(32)`, `local_identifier text`, `cloud_identifier text NULL`, `parent_local_identifier text NULL`, `kind varchar(16) NULL` |
| `apc_album_memberships` | `id`; Owner; `album_id bigint`, `asset_id bigint`, `first_seen_at varchar(32)`, `last_seen_at varchar(32)` |
| `apc_nextcloud_album_map` | `id`; Owner; `source_album_key varchar(512)`, `display_name varchar(255)`, `source_album_id bigint`, `nextcloud_album_id bigint NULL`, `created_at varchar(32)`, `updated_at varchar(32)` |

### Content und Idempotenz: Spalten

| Tabelle | Vollständige Spalten |
| --- | --- |
| `apc_content_identities` | `id`; `user_id varchar(64)`, `sha256 varchar(64)`, `bytes bigint`, `created_at varchar(32)` |
| `apc_content_targets` | `id`; Owner; `content_id bigint`, `asset_id bigint`, `upload_target_id bigint`, `nextcloud_file_id bigint NULL`, `confirmed_at varchar(32)` |
| `apc_inventory_idempotency` | `id`; Owner; `idempotency_key varchar(36)`, `fingerprint varchar(64)`, `result_json text NULL`, `created_at varchar(32)` |

### Katalog: Spalten

| Tabelle | Vollständige Spalten und Primärschlüssel |
| --- | --- |
| `apc_metadata_catalog` | `id` PK autoincrement; `user_id varchar(64)`, `scope_folder_id bigint`, `file_id bigint`, `mime_type varchar(255)`, `bytes bigint`, `mtime bigint`, `etag varchar(255)`, `last_scan_id varchar(36)`, `indexed_at varchar(32)` |
| `apc_catalog_seen` | `scan_id varchar(36)`, `file_id bigint`, `seen_at varchar(32)`; zusammengesetzter PK `(scan_id,file_id)`, kein `id` |
| `apc_catalog_jobs` | `scan_id varchar(36)` PK; `user_id varchar(64)`, `folder_id bigint`, `active_key varchar(64) NULL`, `state varchar(16)`, `offset_value bigint DEFAULT 0`, `folder_etag varchar(255)`, `etag_restarts integer DEFAULT 0`, `counters_json text`, `created_at varchar(32)`, `updated_at varchar(32)`, `started_at varchar(32) NULL`, `completed_at varchar(32) NULL`, `lease_until varchar(32) NULL`, `attempts integer DEFAULT 0`, `error_code varchar(64) NULL` |

`result_json` und `counters_json` sind SQL-TEXT, kein JSON/JSONB-Typ.
`lease_generation` gehört **nicht** zum Soll-Schema dieses PR-Commits.

### Sämtliche zusätzlichen Indizes

Zusätzlich zu den oben angegebenen PKs. `U` = Unique, `I` = nicht eindeutiger
Index. Es gibt insbesondere keinen Unique-Index auf Apple-Asset-Identifiern.

| Tabelle | Indexname | Art | Spalten in Reihenfolge |
| --- | --- | --- | --- |
| `apc_sources` | `apc_source_owner` | U | `user_id,source_id` |
| `apc_assets` | `apc_asset_source` | I | `user_id,source_id` |
| `apc_assets` | `apc_asset_current_target` | I | `current_upload_target_id` |
| `apc_import_runs` | `apc_run_uuid` | U | `run_id` |
| `apc_import_runs` | `apc_run_source` | I | `user_id,source_id` |
| `apc_uploads` | `apc_upload_uuid` | U | `upload_id` |
| `apc_uploads` | `apc_upload_run_asset` | U | `run_id,asset_id` |
| `apc_uploads` | `apc_upload_source` | I | `user_id,source_id` |
| `apc_upload_targets` | `apc_target_asset_idx` | I | `asset_id` |
| `apc_upload_targets` | `apc_target_path` | U | `user_id,path_key` |
| `apc_source_albums` | `apc_album_identity` | U | `user_id,source_id,local_identifier` |
| `apc_album_memberships` | `apc_album_member` | U | `user_id,source_id,album_id,asset_id` |
| `apc_nextcloud_album_map` | `apc_nc_album_key` | U | `user_id,source_id,source_album_key` |
| `apc_nextcloud_album_map` | `apc_nc_album_id` | I | `nextcloud_album_id` |
| `apc_nextcloud_album_map` | `apc_nc_source_album_id` | I | `source_album_id` |
| `apc_content_identities` | `apc_content_identity` | U | `user_id,sha256,bytes` |
| `apc_content_targets` | `apc_content_target` | U | `upload_target_id` |
| `apc_content_targets` | `apc_content_lookup` | I | `content_id,user_id` |
| `apc_inventory_idempotency` | `apc_inventory_idem_key` | U | `user_id,idempotency_key` |
| `apc_inventory_idempotency` | `apc_inventory_idem_source` | I | `user_id,source_id` |
| `apc_metadata_catalog` | `apc_catalog_node_scope` | U | `user_id,scope_folder_id,file_id` |
| `apc_metadata_catalog` | `apc_catalog_scope_scan` | I | `user_id,scope_folder_id,last_scan_id` |
| `apc_catalog_jobs` | `apc_catalog_job_active` | U | `user_id,folder_id,active_key` |
| `apc_catalog_jobs` | `apc_catalog_job_lease` | I | `state,lease_until` |

Terminale Jobs setzen `active_key=NULL`; PostgreSQL-Unique-Semantik lässt so
mehrere historische Jobs pro Scope zu. Dies ist keine partielle Indexdefinition.
PKs und Unique-Indizes sorgen für Schlüsselkonflikte, aber nicht für fachliche
Owner-/Source-Konsistenz sämtlicher Referenzen.

## 9. Beziehungen, Zugriffe und Transaktionen

**[Q] Logische Beziehungen; keine deklarativen Fremdschlüssel:**

| Beziehung | Bedeutung / Einschränkung |
| --- | --- |
| Source `(user_id,source_id)` → Assets/Runs/Uploads/Targets/Alben/Mappings/Idempotenz | logischer Namespace; fehlgeschlagener Run darf ohne existierende Source verbleiben |
| Upload `run_id` → Import-Run; `asset_id` → Asset | ein Ticket pro Run/Asset, UUID global eindeutig |
| Target `asset_id` → ursprüngliches Asset | mehrere historische Targets möglich |
| Asset `current_upload_target_id` → Target | einzige aktuelle Dateizuordnung; Content-Reconcile kann auf Target eines anderen Assets/einer anderen Source desselben Benutzers verweisen |
| Upload `base_target_id,target_id` → Targets | Bindung an Zustand vor und nach Reservierung; keine zweite aktuelle Autorität |
| Mitgliedschaft `album_id,asset_id` → Source-Album/Asset | Benutzer und Source müssen zusammenpassen |
| Album-Map `source_album_id` → Source-Album; `nextcloud_album_id` → Photos-Album | Ownerprüfung durch Adapter; Photos-Core-Schema nicht von Connector-Migrationen angelegt |
| Content-Target `content_id` → Content-Identity; `upload_target_id` → Target | Beleg über bestätigten APC-Upload; Content-Identity nur pro Benutzer, nicht pro Source |
| Asset/Content-Target `nextcloud_file_id` → Nextcloud-Datei | Anwendung überprüft sichtbare Datei, kein DB-FK auf Core-Tabellen |
| Katalog `(user,scope_folder_id,file_id)` → sichtbarer Ordner/Datei | überlappende Ordner dürfen separate Metadatensätze derselben Datei enthalten |
| Seen `scan_id` → Job; Katalog `last_scan_id` → letzter schreibender Scan | keine FK-Cascade; Seen hat indirekte Benutzerbindung über Scan |

### Lese-/Schreibmatrix

`R/W` bezeichnet reguläre Codepfade, keine im Audit ausgeführten Requests.

| Ablauf | Gelesen | Geschrieben |
| --- | --- | --- |
| Status | Session | keine App-DB |
| Inventory v1 | Sources, Assets, aktuelle Targets; sichtbare Dateiexistenz | Sources, Assets, Import-Runs, Uploads |
| Inventory v2 | zusätzlich Idempotenz | zusätzlich Idempotenz inkl. Response |
| Prepare | Sources, Runs, Uploads, Assets, Targethistorie, Content-Index/-Targets, Dateiinhalt | Targets, Ticketbindung; bei Reconcile Assets/Tickets/Run-Zähler; ggf. Ordner im Files-System |
| Complete | Run/Ticket/Asset/Targets, echte Datei | Assetzuordnung, Ticketstatus, Run-Zähler, Content-Identities/-Targets |
| Album-Inventar | Source, bestehende Alben, Assetidentitäten, Mitgliedschaften | Source-Alben, neue Mitgliedschaften |
| Album-Sync | Source-Alben, Mitgliedschaften, Assets, Sources, Album-Maps, Photos/Files | Album-Maps; Photos-Alben/Mitgliedschaften über Mapper |
| Katalogstart | sichtbarer Ordner, aktive Jobs | Jobzeile und Nextcloud-Jobqueue |
| Katalogstatus | eigener Job | keine |
| Katalogworker | Job/Scope/öffentliche Nodes, vorhandene Katalog-/Seen-Schlüssel | Claim, Katalog/Seen/Jobfortschritt; Folgetask in Nextcloud-Queue |
| Katalogrecovery | queued/abgelaufene Jobs | Nextcloud-Jobqueue, keine direkte Kataloginhaltsänderung |
| Migration 008600 | bestätigte Upload-Tickets/Targets und bestehende Content-Belege | Content-Identities und -Targets im Backfill; im Audit nicht ausgeführt |

`ContentIdentityRepository::backfillConfirmedTargets` übernimmt ausschließlich
bestätigte APC-Targets mit erfolgreichem Ticket, keine freien Nextcloud-Dateien,
keine Reserved-/Failed-Tickets und keine erneuten Dateihashes.
Die aktuelle `prepare`-Implementierung nutzt den Index bereits für
`contentAlreadyPresent`; ältere Aussagen „nur gespeichert, noch nicht genutzt“
sind für diesen Codepfad unvollständig. Inventory-Identitätsmatching bleibt
davon getrennt.

### Transaktionsgrenzen und Isolation

- Inventory v1: separate initiale Run-Transaktion; eine Verarbeitungstransaktion;
  bei Fehler separate Finalisierung. v2: eine atomare Transaktion inklusive
  Reservierung/Response. Source-Update erfolgt vor Asset-Lesen und serialisiert
  bestehende Source-Läufe; neue Source kann Unique-Konflikt auslösen.
- Upload: vorab eigene Ticket-Ablauftransaktion; danach Source-Zeilen-Update
  als Sperre und eine Prepare-/Complete-Transaktion. Shared File Lock hält
  Inhaltsprüfung und beim Complete die Metadatenänderung zusammen. DB und
  WebDAV/Files sind keine verteilte Transaktion.
- Album-Inventar: eine Transaktion für Sourceprüfung, Alben und Mitgliedschaften.
  Album-Sync hat **keine** umspannende Transaktion über alle Mapper-/DB-Schritte.
  Map-Reservierung, Photos-Anlage und Zuweisung können teilweise bestehen bleiben.
- Katalog: Job-Anlage und Queue sind getrennt; Claim ein atomisches Update,
  ohne Transaktion über die Dateisuche. `savePage` commitet Katalog-Upserts,
  Seen-Upserts, `filesCatalogued`-Zählung und Jobfortschritt gemeinsam.
  `restart` entfernt laufbezogene Seen-/Katalogzeilen und setzt Fortschritt
  in eigener Transaktion zurück. Crash zwischen diesen Schritten ist kein
  atomarer Gesamt-Scan; Recovery wiederholt Arbeit.
- Katalog-Upserts verwenden `updateOrInsert`: zuerst UPDATE, bei null Änderungen
  SELECT der echten ersten Schlüsselspalte, danach INSERT. So wird für regulär
  vorhandene Schlüssel kein erwarteter PostgreSQL-Unique-Fehler in einer offenen
  Transaktion ausgelöst. Kein generisches Versprechen konfliktfreier paralleler
  Inserts und keine Fencing-Garantie bei überlappenden alten Workern.

Kein App-Code setzt explizit ein SQL-Isolationslevel. Tatsächlicher
Datenbank-/Nextcloud-Standard ist **[U]**; insbesondere wird `READ COMMITTED`
hier nicht als am Server bestätigt ausgegeben. Die eigene Auditprobe würde
`BEGIN READ ONLY` verwenden, was keine Aussage über App-Transaktionen macht.

Ownergrenzen entstehen durch QueryBuilder-Prädikate und vorherige Auflösung,
nicht durch PostgreSQL-Row-Level-Security oder FKs. Content-Reuse ist
benutzerweit vorgesehen; Katalogdaten sind zusätzlich foldergebunden.
Globale UUIDs/PKeys für Runs/Scans und intern bereits aufgelöste IDs ersetzen
nicht die vorgeschalteten Benutzerprüfungen der HTTP-Aktionen.

### Aufbewahrung und Bereinigung

Keine automatische TTL-/Löschroutine für Sources, Assets, Runs, Targethistorie,
Alben, Mitgliedschaften, Mappings, Content-Belege oder Inventory-Idempotenz ist
in diesem Stand registriert. Pending-Tickets werden bei Benutzung abgelaufen
markiert, nicht gelöscht. Fehlende Quelldaten führen zu keiner Löschung von
Dateien oder Photos-Mitgliedschaften. Katalog-Restart löscht nur die oben
beschriebenen laufbezogenen Daten; ein kompletter neuer Scan räumt ältere
stale Katalogzeilen nicht allgemein auf. Deshalb sind `last_scan_id` und
Scan-Vollständigkeit für jede spätere Auswertung entscheidend. Benutzerlöschung
mit appseitiger Cascade oder eine allgemeine Orphan-Bereinigung ist durch
diese Migrationen/Jobs nicht implementiert.

## 10. Soll-Ist-Abgleich und offene Abweichungen

| Prüfgegenstand | Soll laut PR-Head | Heute beobachteter Ist-Stand / Differenz |
| --- | --- | --- |
| App-Version/Commit | 0.9.1, `15ab7af…` | installierter Mount fehlt; Version und SHA nicht vergleichbar |
| Containerbetrieb | keine normative Betriebsanforderung des Protokolls | alle Testcontainer `exited`; keine HTTP-/SQL-Verifikation möglich |
| Maintenance | keine Bereitschaftsaussage aus Status-Endpoint | persistiert `true` |
| Basis-/Content-/Idempotenzschema | 11 Tabellen aus 008000/008600/008800 | alle Spalten, PKs, FKs, Indizes heute ungeprüft |
| Katalogschema | 3 weitere Tabellen aus 009200 | heute ungeprüft; historische 009200-Registrierung ist kein heutiger Strukturbeleg |
| Migration `009300` | im dokumentierten GitHub-Commit nicht vorhanden | späteres Testpaket soll sie enthalten haben; heutiger Registrierungsstatus unbekannt; Erfolg nicht bestätigt |
| `lease_generation` | nicht vorhanden / nicht benötigt vom PR-Head | spätere Testkorrektur soll sie benötigen; heutiges Vorhandensein unbekannt |
| Lease-Fencing | nicht implementiert | späterer Teststand darf nicht als gleichwertig zum GitHub-SHA angenommen werden |
| PostgreSQL-Version | DBAL-Schema, keine hier behauptete Patchbindung | Hauptversion 16-Datei; Image 16.10; tatsächlicher Server gestoppt |

**Keine aktuell live nachgewiesene Spalten-/Indexabweichung** kann genannt
werden, weil kein SQL-Zugriff möglich war. Das bedeutet keine Schemafreigabe.
Insbesondere dürfen `009300=0` und „Spalte fehlt“ nicht als heutige Ergebnisse
aus dem historischen Bericht übernommen werden. Falls der spätere Code wirklich
installiert war und die Spalte fehlt, wäre das eine Abweichung zwischen
Testpaket und DB; gegenüber dem hier maßgeblichen PR-Soll wäre die Spalte
hingegen eine zusätzliche Erweiterung. Diese beiden Vergleiche sind getrennt.

Offen bleiben die vollständige Migrationsregistrierung, Aktivierungsstatus,
Appdatei-Identität, alle physischen Spaltendefinitionen/Defaults/Constraints und
Indizes. Der Serverzustand wurde zur Beantwortung dieser Fragen nicht verändert.

## 11. Reproduzierbare lesende Schemaabfragen

**Nicht ausgeführte Prüfvorlage**, keine Aufforderung, den Stack für diese
Dokumentation zu starten. Nur bei bereits verfügbarem freigegebenem SQL-Zugang
mit korrektem tatsächlichem Präfix verwenden. Hier entspricht `oc_` dem
beobachteten Konfigurationswert. Appdaten, Benutzerlisten und Dateipfade werden
nicht selektiert. `PREPARE`/`EXECUTE` bindet Werte serverseitig; keine
Interpolation von Werten in SQL-Identifier und keine `LIKE '%009300%'`-
Fehlzuordnung. Nextcloud-Migrationskennungen haben im Register normalerweise
keinen Klassenpräfix `Version`; die Abfrage unten berücksichtigt beide
Darstellungen explizit.

```sql
BEGIN READ ONLY;
SHOW server_version;
SHOW transaction_isolation;
SHOW transaction_read_only;

PREPARE apc_config(text) AS
 SELECT configkey,configvalue FROM oc_appconfig
 WHERE appid=$1 AND configkey IN ('enabled','installed_version');
EXECUTE apc_config('apple_photos_connector');

PREPARE apc_migrations(text) AS
 SELECT version FROM oc_migrations WHERE app=$1 ORDER BY version;
EXECUTE apc_migrations('apple_photos_connector');

PREPARE apc_009300(text,text,text) AS
 SELECT version,count(*) AS registrations FROM oc_migrations
 WHERE app=$1 AND (version LIKE $2 OR version LIKE $3)
 GROUP BY version ORDER BY version;
EXECUTE apc_009300('apple_photos_connector','009300%','Version009300%');

PREPARE apc_lease(text,text) AS
 SELECT table_name,column_name,data_type,is_nullable,column_default
 FROM information_schema.columns
 WHERE table_schema=current_schema() AND table_name=$1 AND column_name=$2;
EXECUTE apc_lease('oc_apc_catalog_jobs','lease_generation');

SELECT table_name,ordinal_position,column_name,data_type,
       character_maximum_length,is_nullable,column_default
 FROM information_schema.columns
 WHERE table_schema=current_schema()
   AND left(table_name,7)='oc_apc_'
 ORDER BY table_name,ordinal_position;

SELECT tablename,indexname,indexdef FROM pg_indexes
 WHERE schemaname=current_schema() AND left(tablename,7)='oc_apc_'
 ORDER BY tablename,indexname;

SELECT c.relname,con.conname,con.contype,
       pg_get_constraintdef(con.oid) AS definition
 FROM pg_constraint con
 JOIN pg_class c ON c.oid=con.conrelid
 JOIN pg_namespace n ON n.oid=c.relnamespace
 WHERE n.nspname=current_schema() AND left(c.relname,7)='oc_apc_'
 ORDER BY c.relname,con.conname;
COMMIT;
```

Auch bei später verfügbarer DB braucht ein belastbarer Vergleich **beide**
Nachweise: vollständige Registrierung und tatsächliche Struktur. Die Vorlage
ist rein lesend (PREPARE betrifft nur Sessionzustand). Sie wurde nicht über
Nextcloud gebootstrapped: `Application::boot` kann selbst Jobs registrieren,
weshalb im Audit auch ein scheinbar lesender App-Bootstrap vermieden wurde.
Keine Migration, kein `upgradeApp`, kein `occ upgrade`, keine Reparatur.

## 12. Prüfbericht und Grenzen

### Quellen und Nachweisqualität

1. GitHub-PR-Metadaten und PR-Body am 26.10.2026: exakter Head/Base-SHA,
   vier Commits, drei Fixbeschreibungen, historische Testergebnisse; formale
   Reviewliste leer. Der Bericht ist kein aktueller Servernachweis.
2. Lokale Git-Objekte des vollständigen PR-Heads und dessen vier Migrationen,
   sämtliche neun Routen/Controller sowie die oben verlinkten Services,
   Repositories und Jobs: Grundlage der normativen Tabellen und Abläufe.
3. SSH zum bekannten Testhost: `hostname`, UTC-Zeit, gezielte `docker inspect`-
   Felder für Status/Image/Mounts, Existenzprüfung des App-Mounts,
   `version.php`, selektive Extraktion nur von `maintenance`, `dbtype`,
   `dbtableprefix`, PostgreSQL-`PG_VERSION`. Keine Konfigurationsdatei wurde
   vollständig ausgegeben; keine Zugangsdaten, Dateiinhalte von Medien oder
   Benutzerdatensätze wurden gelesen.
4. Historischer Chat „Audit fortsetzen“ für Paketwechsel und unklaren
   Migrationsversuch. Alte Zugriffs-/Migrationsanweisungen daraus wurden nicht
   ausgeführt; sie sind nur Kontext für die ausdrücklich offenen Punkte.

### Dokumentationsprüfungen

- Alle neun registrierten Routen mit Methode und Controlleraktion abgeglichen.
- Vier Migrationsdateien, 14 Tabellen und 24 zusätzliche Indizes vollständig
  gegen den festgelegten SHA erfasst; keine Migration oder Testdatenbank erzeugt.
- Relative Markdown-Dateilinks und Inhaltsverzeichnisanker lokal geprüft;
  verlinkte PHP-Symbole gegen die Definitionen geprüft. Der GitHub-PR-Link wurde
  durch den Connector abgerufen; andere ältere externe Links wurden nicht
  pauschal als aktuell erreichbar bestätigt.
- JSON-Beispiele syntaktisch geprüft; reine synthetische Werte und Platzhalter,
  keine echten Authorization-Daten. Beispiele wurden **nicht** an den Server gesendet.
- `git diff --check` im Dokumentations-Worktree ausgeführt.
- Änderungsmenge auf `README.md` und dieses Dokument beschränkt; bestehender
  Audit-Arbeitsordner unverändert. Keine Tests mit Schreibzugriff, Migrationen,
  Containerstarts/-neustarts, Serverdateiänderungen, Commits, Pushes oder Deployments.

### Verbleibende Unsicherheiten

Die Spezifikation ist am exakten GitHub-SHA überprüfbar; eine Übereinstimmung
mit dem aktuell installierten Server kann nicht bescheinigt werden. Der
fehlende temporäre App-Mount und die gestoppten Container verhindern den
Installations- und Live-Schemavergleich. Migrationsstatus `009300`,
`lease_generation`, App-Aktivierung und physisches DB-Schema bleiben offen.
Eine spätere Untersuchung braucht einen bereits verfügbar gemachten,
autorisierten Lesezugang; dieses Dokument führt dafür keine Zustandsänderung
aus. Der ältere Release-Tag und der offene PR mit gleicher Versionsnummer
müssen bei jeder Kompatibilitätsaussage weiter getrennt bleiben.
