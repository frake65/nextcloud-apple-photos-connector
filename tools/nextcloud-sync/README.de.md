# Nextcloud-Sicherung für Kalender und Kontakte

## Status

Eigenständige Bulk-Sicherung über SSH/PHP für die untersuchten PostgreSQL-
Installationen. Quelle: `root@192.168.0.5`; Ziel: `root@192.168.3.3`;
Nextcloud-Benutzer: `Frank`. Beide melden `35.0.3 RC1` (`35.0.3.0`). Der Apple
Photos Connector bleibt unverändert. Produktive Schreibzugriffe bleiben bis zur
ausdrücklichen Freigabe gesperrt. Ergebnisse und Grenzen: [Validierung](VALIDATION.de.md).
Die englische Anleitung ist die technische Referenz.

## Installation

Benötigt werden Python 3.9+, OpenSSH, SSH-Schlüsselzugang mit Docker-Berechtigung
und im Container PHP sowie ein Nextcloud-Installationsverzeichnis mit `lib/base.php`
und `occ` (`nextcloud_root`, Standard `/var/www/html`). Keine zusätzlichen
Python-Pakete und keine Nextcloud-App-Installation. Dieses gesamte Verzeichnis
auf den ausführenden Rechner kopieren und vor fremdem Zugriff schützen.

`config.json` enthält gebundene Instanzidentitäten und neun Zuordnungen. Sechs
neue Kalenderzuordnungen warten nach der bewussten Löschung der bisherigen Ziele
auf Prüfung. Die früheren Zielidentitäten bleiben zur Nachvollziehbarkeit erhalten.
`ssh_identity_file` ist ausschließlich ein Schlüsselpfad; bei Rechnerwechsel
anpassen. Schlüssel gehören in SSH-Konfiguration/Agent oder geschützte Dateien.
Hostschlüssel unabhängig prüfen. Die Verbindung akzeptiert keine unbekannten
Hostschlüssel automatisch und fragt keine Passwörter ab. SSH-Benutzer `root` und
Nextcloud-Benutzer `Frank` sind getrennt; PHP läuft im Container als `www-data`.
Der konfigurierte Docker-Zugang ist weitreichend. Alternativ kann ein Betreiber
einen eingeschränkten SSH-Zugang mit geprüftem Befehlswrapper einrichten.

## Kommandos

In diesem Verzeichnis:

```sh
./nextcloud-sync --report reports/inventory.json inventory
./nextcloud-sync --report reports/mapping.json mapping
./nextcloud-sync calendars --dry-run
./nextcloud-sync contacts --dry-run
./nextcloud-sync all --dry-run
./nextcloud-sync verify
./nextcloud-sync status
```

`--config PFAD`, `--report PFAD` und `--run-id ID` stehen vor dem Kommando.
`--dry-run`/`--apply` können danach stehen. Dry-Run ist Standard. `mapping` erzeugt
nur einen ungeprüften Vorschlag, ohne die aktive Konfiguration zu verändern.
Jede Übernahme/Neuanlage bestätigen. Dry-Run zeigt ungeprüfte Zuordnungen
ausdrücklich als prüfpflichtige Vorschau; Apply lehnt sie ab. Zuordnungen verwenden Quellinstanz/Eigentümer,
Sammlungstyp, Quell-ID **und URI** sowie Ziel-ID/URI. Anzeigenamen und Dateinamen
begründen keine Identität. Neue Quellsammlungen stoppen die Planung bis zur
geprüften Zuordnung. Doppelte Anzeigenamen sind zulässig.

Nach erfolgreichen Tests den Dry-Run prüfen und ausdrückliche Produktionsfreigabe
einholen. Erst dann `production_approved` auf `true` setzen und ausführen:

```sh
./nextcloud-sync --report reports/first-apply.json all --apply
```

Die mitgelieferte Konfiguration belässt die Freigabe auf `false`. Backend-Hashes
und Versionen müssen zur erfolgreichen Testqualifikation passen. Nach Updates
neu inventarisieren, isoliert testen und Qualifikation prüfen.
Fehlercodes: 0 erfolgreich; 2 falscher Aufruf; 10 Konfigurations-/Protokoll-/
Speicherfehler; 20 Inventarisierung unvollständig; 30 Zuordnungs-/Freigabe-/
Remote-Planfehler; 40 Verbindungszeitlimit; 50 nachgewiesene verbleibende Unterschiede.

## Architekturentscheidung

| Variante | Integrität | Performance | Wartung/Versionsrisiko | Sicherheit/Wiederanlauf |
| --- | --- | --- | --- | --- |
| occ-Export/Import mit Reparatur | Laut Auftrag Verlust von 37 Serienausnahmen trotz erfolgreichem Import | Export schnell; zusätzliche Reparatur | Verhalten je Version prüfen | Vollressourcenprüfung und dauerhafter Reparaturstatus nötig |
| Vollständige Ressourcen über interne Backends | Gewählt; Fünf-VEVENT- und vCard-Test bytegenau erfolgreich | Ein SSH-Strom je Phase, lokale Backend-Aufrufe, keine HTTP-DAV-Schleife | Installierte Methoden und Code geprüft; Version/Hashes gebunden | Zielsicherungen, Transaktionen, Ereignisse/Indizes/Tokens, Journale und Rückleseprüfung |
| Datenbankübertragung | Nur zum Lesen gewählt | Gebündelte Lesezugriffe | Expliziter PostgreSQL-Schemaadapter | Keine direkten INSERT/UPDATE/DELETE; vollständige Konsistenz roher Schreibzugriffe nicht nachgewiesen |

`inventory.php` ermittelt Version, Schema, Sammlungsmetadaten, occ-Kommandos und
Backend-Signaturen. `worker.php` liest vollständige Originalressourcen aus
`calendarobjects`/`cards` über `OCP\IDBConnection` und Nextcloud-QueryBuilder.
PostgreSQL-bytea-Streams werden ausgelesen. Eine lesende Repeatable-Read-
Transaktion liefert einen konsistenten Quellstand. Header, Prüfsummen, eindeutige
Adressen und Abschluss-/Zählmarker werden vor der Planung geprüft. Ein
unvollständiger Export kann keine Löschentscheidung begründen.

`engine.py` vergleicht Ressourcen anhand ihrer UID innerhalb explizit zugeordneter
Sammlungen und anhand vollständiger semantischer Bäume. Nur geänderte Inhalte
werden zum Schreiben übertragen. Haupttermin, Ausnahmen, VTODO, VJOURNAL,
VTIMEZONE, Alarme und vCard-Felder bleiben in der Originalressource zusammen.
Ressourcen-URIs dürfen zwischen Servern abweichen. Bei gleicher URI mit anderer
UID wird eine deterministische neue Adresse verwendet. Doppelte oder mehrere
UIDs pro Ressource erfordern manuelle Prüfung.

Geschrieben wird über die installierten `CalDavBackend`-/`CardDavBackend`-
Methoden. Der geprüfte Code pflegt abgeleitete Felder, ETags, Zeitstempel,
Änderungsprotokolle/Sync-Tokens, Sucheigenschaften und typisierte Ereignisse.
Einzige bewusste Ausnahme ist der Listener für generierte Geburtstagskalender:
Er wird **nur innerhalb dieses PHP-Prozesses** durch einen leeren Listener ersetzt.
Andere Ereignisse bleiben aktiv; keine dauerhafte Einstellung wird geändert. Jede
Charge sichert den generierten Kalender und prüft dessen unveränderten Fingerprint
vor dem Commit. Bei Kontaktschreibzugriffen wird der Aufruf des Ersatz-Listeners
nachgewiesen. Die Code-Hashes von Backend, Geburtstags-Listener und -Service sind
gebunden. Anzeigenamen werden über Backend-`PropPatch` geändert. Vor dem Schreiben wird
der Backend-Hash erneut geprüft. UID-Konflikte mit Papierkorbobjekten stoppen,
statt deren endgültigen Ersatz durch das Backend zuzulassen.

## Namen und Umfang

Der sichtbare Zielname entspricht **exakt** dem Quellnamen, einschließlich
Umlauten und abschließenden Leerzeichen. `migrated-frank` bleibt gegebenenfalls
interne URI; der sichtbare Name lautet `Frank`. Keine zusätzlichen Präfixe wie
`migrated`, `Import` oder `Backup`. Sammlungs-Zeitzonen werden einschließlich Entfernen über die interne Property-API
abgeglichen. Die Zielunterstützung muss alle Quellkomponententypen abdecken;
unpassende bestehende Sammlungen stoppen sicher. Komponenten und Farbe bei
Neuanlage werden übernommen. Spätere Farbabgleiche, Berechtigungen, Freigaben, Abonnements und
Einladungsversand gehören nicht zum Sicherungsumfang. Nicht zugeordnete
Zielsammlungen bleiben unberührt.

Es werden nur Sammlungen des konfigurierten Eigentümers gelesen. Die generierte
Kalender-URI `contact_birthdays` und Adressbuch-URIs mit `z-server-generated--`
werden durch ausdrückliche Regeln ausgeschlossen. Importierte persönliche
Sammlungen wie `migrated-contact_birthdays` bleiben enthalten. Weitere nachgewiesene
Systemsammlungen können in `collections()` ergänzt werden; niemals anhand des
Anzeigenamens auf Systemstatus schließen.

## Löschrichtlinie

`delete_objects` und `delete_collections` sind getrennt und standardmäßig `false`.
Zusätzliche Zielressourcen bleiben erhalten und werden gemeldet; verbleibende
Unterschiede führen bei Verifikation zu Fehlercode 50. Aktivierte Löschung betrifft
nur bestätigte verwaltete Sammlungen nach vollständigem Quellsnapshot. Fehlende
Quellsammlungen bleiben ohne Löschfreigabe als Unterschied ausgewiesen.
Kalender verwenden die konfigurierte Papierkorbaufbewahrung; Adressbuchlöschung
kann endgültig sein. Vorher werden Originaldaten gesichert. Nextcloud-Dateien
werden nicht gelöscht; Photos-Albumzugehörigkeiten nicht verändert.

## Nebenläufigkeit, Wiederanlauf und Wiederherstellung

Lokale Läufe derselben Konfiguration verwenden eine exklusive Sperre; Zielläufe
eine private Dateisperre. PostgreSQL sperrt während Vorprüfung und Schreiben die
vier Sammlung-/Objekttabellen mit `SHARE ROW EXCLUSIVE`. Jede betroffene Sammlung
muss vor dem ersten Schreibzugriff ihrem geplanten Fingerprint entsprechen.
Die Sperranforderung endet nach zehn Sekunden erfolglos; andere DAV-/Hintergrund-
Schreibzugriffe können während der Transaktion warten. Lesen bleibt möglich.
Jede Sammlung läuft in einem eigenen SSH-/PHP-Prozess transaktional. Fehler
rollen diese Sammlung zurück; vorher erfolgreich abgeschlossene Sammlungen bleiben
bestehen. Quittungen und die ID der ausstehenden Charge werden gesichert. Ein
neuer Dry-Run setzt anhand tatsächlicher Ziel-Hashes fort.
Externe Nebenwirkungen von Nextcloud-Ereignisempfängern lassen sich durch einen
SQL-Rollback nicht zurücknehmen.

Vor Änderungen speichert der Worker vollständige Originalstände der betroffenen
Sammlungen samt Auftrag unter `<datadirectory>/.nextcloud-sync/<run-id>.preimage.json`.
Verzeichnismodus 0700, Dateimodus 0600. Dort liegen auch vorbereitete/bestätigte
Quittungen. Jeder geschriebene Inhalt wird über Backend und unabhängig aus der
Datenbank zurückgelesen. Ein neuer SSH-Snapshot prüft nach Apply den verwalteten Umfang.

Nach Verbindungsabbruch den Commit nicht aus dem SSH-Fehler ableiten. Dry-Run
wiederholen: aktuelle Hashes zeigen übernommene Änderungen. Neue Ziel-IDs können
aus den autoritativen Zielquittungen rekonstruiert werden, auch im Zeitfenster
zwischen Commit und Quittungsabschluss. Voraussetzung ist eine vorhandene,
protokollierte PostgreSQL-Sequenz-ID mit identischer URI. Keine Zuordnung anhand
von Namen. Fehlende oder neu angelegte Ersatz-Zielsammlungen stoppen sicher.

Wiederherstellung einer bestehenden betroffenen Sammlung vorab prüfen:

```sh
./nextcloud-sync --run-id RUN_ID --report reports/restore.json restore
./nextcloud-sync --run-id RUN_ID --report reports/restore-apply.json restore --apply
```

Auch Restore startet als Dry-Run und prüft die ursprüngliche Zielinstanz.
Zusätzliche Ressourcen bleiben ohne separate Löschrichtlinie erhalten.
Schreiben braucht Produktionsfreigabe. Gelöschte/ersetzte Sammlungen benötigen
zuerst manuelle Identitätsprüfung beziehungsweise Wiederherstellung aus Nextclouds
Papierkorb. Neu durch den gesicherten Lauf angelegte Sammlungen werden durch
Preimage-Restore nicht entfernt. Aktuelle Preimages (Format 2) enthalten Sammlungs-Zeitzonen; historische
Entwicklungssicherungen (Format 1) brauchen manuelle Metadatenprüfung. Die
Originalressourcen liegen für kontrollierte
Betreiberwiederherstellung bytegenau im Journal. Journale entsprechend der
Betreiberaufbewahrung sichern; keine automatische Löschung. Das Journalverzeichnis
gehört in die Hostsicherung.

## Tests und Performance

```sh
python3 -m unittest discover -s tests -v
php -l inventory.php
php -l worker.php
./self-test
./benchmark
./cleanup-tests
```

`self-test` schreibt ausschließlich neue UUID-Testsammlungen: echte Quellserie
mit fünf VEVENTs/vier Ausnahmen, gleiche Anzeigenamen und synthetische vCard mit
Bild/Gruppen/Zusatzfeldern. Geprüft werden Änderung, exakte Namen, unveränderte
Planung, Ablehnung veralteter Zielstände, Fehler nach Umbenennung samt Rollback
sowie Löschung. `benchmark` überträgt den gesamten Quellbestand in isolierte
UUID-Sammlungen mit Originalanzeigenamen und misst Erstabgleich, unveränderten
Folgelauf und zwei Änderungen. Auch die Rekonstruktion aus Zielquittungen wird
geprüft. Der unveränderte Testlauf verwendet den festgehaltenen Quellsnapshot;
ein frischer Quell-Lesezugriff wird mitgemessen und zwischenzeitliche Änderungen
der echten Quelle separat gemeldet. Beide Werkzeuge **schreiben isolierte Testdaten** und bereinigen sie;
eine Produktionsfreigabe ist dafür nicht nötig. Bei Fehlern bleiben private
Diagnosejournale. `cleanup-tests` wählt nur durch `test_only`-Zieljournale
nachgewiesene Sammlungen mit strenger UUID-URI-Regel aus. Ein vermeintlicher
Testanzeigename allein genügt niemals.

## Zeitsteuerung und Grenzen

Nach Produktionsfreigabe sind absolute Programm-/Konfigurations-/Berichtspfade
für Cron oder systemd verwendbar:

```sh
/absoluter/pfad/nextcloud-sync --config /geschuetzt/config.json --report /geschuetzt/latest.json all --apply
```

Unter dem Konto des SSH-Schlüssels mit restriktiver umask ausführen und Fehlercodes
überwachen. Bei benötigter Historie separate Berichte je Lauf aufbewahren.
`status` zeigt lokale Richtlinie und Metadaten des mit `--report` gewählten Berichts; für Wiederanlauf
ist das Zieljournal maßgeblich. Keine automatische Installation einer Zeitsteuerung.

SSH-Ausgaben werden gestreamt, aber Planung hält Metadaten und Quelldaten im
Speicher. Grenze: 64 MiB Antwortumfang und 256 MiB PHP-Speicher. Überschreitung
stoppt; größere Bestände benötigen Partitionierung. Unveränderte Quelldaten werden
je Lauf weiterhin gebündelt gelesen/übertragen/gehasht. Schreibzugriffe und Apply-
Nutzdaten sind inkrementell; kein Deltaexport anhand von Sync-Tokens.
Remote-Watchdog: 570 Sekunden; SSH-Zeitlimit: 600 Sekunden. Keine blinde Tabellenkopie.

Eingebettete Bilder/Anhänge bleiben erhalten. Externe ATTACH-/PHOTO-/LOGO-/SOUND-
Referenzen werden übernommen und gezählt, die referenzierten Dateien **nicht
heruntergeladen**. Sie können vom ursprünglichen Server abhängig bleiben.
Eine vollständige Datei-/Anhangssicherung ist separat erforderlich. Semantische
Vergleiche berücksichtigen Faltung, Eigenschafts-/Komponentenreihenfolge und von
Sabre unterstützte harmlose Serialisierungsunterschiede. Verbleibende Abweichungen
werden zur Prüfung ausgewiesen und nicht automatisch als Datenverlust bezeichnet.
Berichte und Journale enthalten persönliche Daten; temporäre SSH-Ausgaben sind
geschützt und werden automatisch entfernt. Lokale Berichte nach Gebrauch löschen
und nicht committen. Keine Passwörter, privaten Schlüsselinhalte oder
Ressourceninhalte auf der Konsole.

Das historische Korrekturwerkzeug `repair-test-birthdays` akzeptiert ausschließlich
durch Journale belegte Testherkünfte, bestätigte ursprüngliche Adressbuchidentitäten
und exakt passende Kontakt-UIDs. Es sichert den generierten Kalender und erhält
alle Ressourcenbytes beim Zurückstellen der Adressen. Normale Sicherungsläufe
rufen es nicht auf. Details stehen im Vorfallabschnitt des Validierungsberichts.
