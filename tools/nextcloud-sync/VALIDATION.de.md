# Validierung und produktive Übernahme

## Umgebung und Umfang

Am 09.11.2026 geprüft gegen `cloud.multivalenzen.de` (`192.168.0.5`) und
`backup.kettenbeil.de` (`192.168.3.3`), mit SSH-Benutzer `root`, Container
`nextcloud-aio-nextcloud` und Nextcloud-Benutzer `Frank`. Beide meldeten Nextcloud
`35.0.3 RC1` / `35.0.3.0`, PostgreSQL, keinen Wartungsmodus und anfangs kein
anstehendes Datenbankupgrade. Backend-Methoden, PostgreSQL-Spalten und installierter
Code wurden untersucht; Versionskompatibilität wurde nicht vorausgesetzt.

Der erfolgreiche vollständige Test verwendete einen konsistenten Snapshot mit
4.462 Originalressourcen: 3.728 Kalenderressourcen und 734 vCards in sieben
Kalendern/zwei Adressbüchern. Schreibzahlen bezeichnen logische Backend-Operationen, keine einzelnen SQL-Statements.
Geschrieben wird über interne Backends, ohne HTTP-DAV
und ohne direkte SQL-Datenschreibzugriffe. Der produktive Abgleich wurde **noch
nicht ausgeführt**. Das englische Dokument ist die technische Referenz.

## Datenintegrität

| Original-Anzeigename | Quell-ID | Ressourcen | VEVENT | VTODO | Serienausnahmen |
| --- | --- | ---: | ---: | ---: | ---: |
| Aufgaben | 14 | 1 | 0 | 1 | 0 |
| `"Urlaub "` (abschließendes Leerzeichen erhalten) | 20 | 4 | 4 | 0 | 0 |
| Geburtstage von Kontakten | 5 | 55 | 56 | 0 | 1 |
| Haus und Auto | 6 | 44 | 53 | 0 | 9 |
| Frank | 7 | 1.883 | 1.960 | 0 | 77 |
| Moni und Frank | 8 | 373 | 384 | 0 | 11 |
| Moni (Monika Rudolf) | 9 | 1.368 | 1.386 | 0 | 18 |

Alle Zeilen stimmten mit dem isolierten Ziel überein. UID-Eindeutigkeit wurde je
Sammlung geprüft; gleiche UIDs in unterschiedlichen Kalendern sind zulässig und
wurden getestet. Die Adressbücher enthielten unverändert 411 vCards
(`Kontakte_ohne_gruppen`, Quell-ID 3) und 323 vCards (`Kontakte`, Quell-ID 4).
Jede neu geschriebene Ressource wurde über Backend und unabhängig aus der
Datenbank bytegenau zurückgelesen. Ein neuer SSH-Snapshot verglich anschließend
Namen, Ressourcen-/Komponentenzahlen, UIDs, Serieninstanzen und semantische Hashes
der gesamten isolierten Kopie.

Die eindeutige Regressionstest-Ressource mit fünf VEVENTs/vier Ausnahmen stammt
aus `Frank` (Quell-ID 7). Alle fünf Originalkomponenten blieben gemeinsam erhalten.
Weitere Tests: gleiche UID in getrennten Kalendern, gleiche Anzeigenamen,
Umlaute/Leerzeichen, vCard-Bilder/Zusatzfelder/Kategorien, unveränderte Wiederholung,
Ressourcenlöschung, veralteter Zielplan und Rollback nach provoziertem Fehler
nach einer Umbenennung. Die Quell-Zeitzone der Sammlung `Urlaub ` ist nicht leer
(453 Bytes). Ihre Anlage und Entfernung über die interne Property-API sowie das
Rücklesen der ursprünglichen Zeitzone/Ressourcenbytes aus einer geschützten
Sicherung wurden zusätzlich geprüft. Der vollständige Ressourcentest lag vor
dieser ergänzenden Metadatenprüfung; der siebenminütige Import wurde dafür nicht
nochmals vollständig wiederholt.

28 lokale Tests und beide PHP-Syntaxprüfungen bestehen. Sechs lesende Prüfungen
auf der installierten Sabre-Version prüfen Faltung, Zeilenenden,
Eigenschaftsreihenfolge, numerische UIDs, vCard-Feldgruppen und binäre Bilder.
Transportabbruch wird auf Protokollebene geprüft; eine echte SSH-Verbindung wurde
nicht absichtlich mitten im Commit beendet. Die Rekonstruktion verlorener lokaler
Neuanlage-Zuordnungen aus Zielquittungen wurde nachgewiesen.

## Performance

Gemessen wurde auf der vorhandenen Hardware, nicht aus Desktop-Werten hochgerechnet.

| Szenario | Gemessene Zeit | Schreibzugriffe | Messumfang |
| --- | ---: | ---: | --- |
| Quell-Bulk-Snapshot | 3,648 s | 0 | 16.816.741 übertragene Bytes; vollständige Ressourcen/Metadaten |
| Erste Zielaufnahme | 27,475 s | 0 | Bestehender Zielbestand vor dem Test |
| Vollständiger isolierter Import mit Prüfung | 393,309 s | 4.471 | Neun Sammlungen und 4.462 Ressourcen; ohne die beiden vorherigen Lesephasen |
| Vollständiger Erstzyklus | ungefähr 424,432 s (7 min 4 s) | 4.471 | Summe der vorherigen gemessenen Phasen |
| Unveränderter Folgelauf | 28,946 s | 0 | Frische Quell-/Ziellesezugriffe und Planung |
| Zwei inkrementelle Änderungen mit Prüfung | 30,597 s | 2 | Ab bereits gelesenen Snapshots; Backend-Anteil 9,969 s |
| Inkrementeller Zyklus einschließlich Lesen | ungefähr 59,543 s | 2 | Zusammengesetzt aus direkt benachbarten Lese-/Planungs- und Änderungsphasen |
| Originalserie mit fünf Komponenten im kleinen Test | 3,437 s | 6 | Zwei Testkalender, ein Testadressbuch, zwei Kopien der Serie und synthetische vCard mit Geburtstag |

Die kleine unveränderte **reine Planung** lag unter der Zeitauflösung; sie wird
nicht als vollständige Laufzeit dargestellt. Die vollständige Folgelaufmessung
oben enthält frische Lesezugriffe. Während des erfolgreichen Gesamttests änderte
sich die echte Quelle nicht; Referenz war der unveränderliche Quellsnapshot.
Alle aktiven UUID-Testsammlungen wurden entfernt. Nextcloud kann gelöschte
Testkalender im regulären Papierkorb behalten; private Zieljournale bleiben erhalten.

Der vollständige Erstimport liegt **nicht unter fünf Minuten**. Hauptanteil sind
Backend-/Index-/Ereignisarbeiten je Ressource (373,024 Sekunden für die
Anlagechargen). Folgeläufe überspringen unveränderte Schreibzugriffe. Es wird kein
direkt gemessener Beschleunigungsfaktor zum früheren DAV-Werkzeug behauptet.
Grenzen: 256 MiB PHP, 64 MiB Antwortumfang, 570 Sekunden Remote-Watchdog und
600 Sekunden SSH-Zeitlimit je Phase.

## Testvorfall und Korrektur

Ein früher Gesamttest zeigte einen Nebeneffekt des Nextcloud-`BirthdayListener`:
Kontaktschreibzugriffe erzeugten auch Einträge im ausgeschlossenen automatischen
Geburtstagskalender. Ein dortiger UID-Konflikt verwarf die gemeinsame Transaktion.
Ein weiterer Test mit Sammlungschargen schloss ein Testadressbuch ab, bevor das
zweite scheiterte. Dadurch verwiesen 67 generierte Geburtstagsressourcen auf die
Testadressbuch-URI.

Diese 67 durch Journale nachgewiesenen Adressen wurden auf die passenden
ursprünglichen Adressbuch-/Kontaktidentitäten zurückgestellt. Vorher wurde der
generierte Kalender gesichert; während der Korrektur blieben sämtliche
Ressourcenbytes und Anzahlen erhalten. Ein bytegenauer Ausgangsstand des generierten
Kalenders **vor** den frühen Tests wurde nicht erfasst. Gleichheit historischer
generierter Zeitstempel wird daher nicht behauptet. Persönliche Quell-/Zielsammlungen
wurden durch Testoperationen nicht überschrieben. Der Nutzer bestätigte separat,
die alten produktiven Zielkalender während der Arbeit bewusst gelöscht zu haben.

Der endgültige Adapter ersetzt ausschließlich `BirthdayListener` innerhalb seines
PHP-Prozesses. Keine globale/benutzerspezifische Einstellung wird geändert; andere
Backend-Ereignisse bleiben aktiv. Vor jedem Commit muss der Fingerprint des
generierten Kalenders unverändert sein. Der Regressionstest mit Geburtstag-vCard
besteht mit diesem Schutz. Der normale Nextcloud-Listener bleibt installiert;
der Schutz gilt nur innerhalb des Sicherungsprozesses. Die Abschlusskontrolle fand keine aktiven eigenen
Testsammlungen und keine verbliebenen Geburtstags-Testverweise. Details liegen in
geschützten Berichten und Zieljournalen. Historisches Preimage-Format 1 braucht
manuelle Metadatenprüfung; produktive Sicherungen verwenden Format 2 mit Zeitzonen.

## Bestätigte Quelle und vorgeschlagene Zielzuordnung

Zunächst bestätigte der Nutzer die Übernahme gleicher URIs. Die abschließende
Vorprüfung fand sechs zugeordnete Kalender im Papierkorb; die Löschungen waren
laut Nutzer beabsichtigt. Diese Kalender bleiben dort. Der Nutzer bestätigte
anschließend die sechs Ersatzzuordnungen und gab den Erstabgleich ausdrücklich frei.

| Quell-ID | Exakter Ziel-Anzeigename | Vorgeschlagene Zielaktion |
| --- | --- | --- |
| 14 | Aufgaben | Ziel-ID 14 behalten; Anzeigename korrigieren |
| 20 | `"Urlaub "` | Neuer Kalender; Quell-Zeitzone übernehmen |
| 5 | Geburtstage von Kontakten | Neuer Kalender |
| 6 | Haus und Auto | Neuer Kalender |
| 7 | Frank | Neuer Kalender |
| 8 | Moni und Frank | Neuer Kalender |
| 9 | Moni (Monika Rudolf) | Neuer Kalender |
| Adressbuch 3 | Kontakte_ohne_gruppen | Ziel-ID 3 behalten; Anzeigename korrigieren |
| Adressbuch 4 | Kontakte | Ziel-ID 12 behalten; Anzeigename korrigieren |

Neue interne URIs haben die Form `ncsync-<Quellinstanz-Präfix>-calendar-<Quell-ID>`.
Das sind Ablageadressen, keine sichtbaren Namen. Es werden keine Namenspräfixe
wie `migrated`, `Import` oder `Backup` hinzugefügt. Vorherige Ziel-IDs/URIs stehen
zur Nachvollziehbarkeit weiter in der Konfiguration. Keine Wiederherstellung aus
dem Papierkorb und keine Löschung geplant.

## Produktiver Erstabgleich

Der vollständig abgeschlossene Dry-Run plant 3.740 Operationen:

- Sechs neue Kalender mit exakten Originalnamen, Komponentenunterstützung und Zeitzone.
- 3.727 vollständige Kalenderressourcen in diesen sechs Kalendern.
- Drei Anzeigenamenkorrekturen: bestehender Kalender `Aufgaben` und beide Adressbücher.
- Vier vollständige vCard-Aktualisierungen in den bestehenden Adressbüchern.

Die Freigabe erfolgte nach der geforderten Phase-E-Prüfung. Der Erstabgleich
schrieb alle 3.740 geplanten Operationen in 351,7 Sekunden. Die anschließende
unabhängige Gesamtprüfung meldete `ok: true` und null Abweichungen. Ein frischer
Folge-Dry-Run plante null Schreibaktionen. Beide Löschrichtlinien blieben `false`;
der Papierkorb blieb unberührt.

Die neuen Kalender-IDs auf dem Ziel sind 56–61: Quelle 20 → 56, 5 → 57,
6 → 58, 7 → 59, 8 → 60 und 9 → 61. Sie verwenden weiterhin die exakten
Quell-Anzeigenamen einschließlich des abschließenden Leerzeichens in
`Urlaub `. Die bestehenden Anzeigenamen `Aufgaben` sowie beide Adressbücher
wurden angepasst. Die vollständigen 4.462 Kalender-/Adressbuchressourcen stimmen
nach der Prüfung überein; Wiederholungs-Ausnahmen und VTODO wurden mitgezählt.

Geschützte Nachweise: `reports/production-first-apply.json` und
`reports/production-post-apply-dry-run.json`.

Weitere geschützte Nachweise: `reports/production-dry-run.json`,
`reports/benchmark-21f8c4d53c1f4f149ade03ca5ea2c5ab.json`, der in `config.json`
benannte qualifizierte Selbsttest, `reports/canonical-regression.json`,
`reports/birthday-test-link-repair-applied.json` und
`reports/birthday-test-link-check.json`. Diese Berichte sind von Git ausgeschlossen.

## Verbleibende Grenzen

In `Frank` wurden sieben URI-Referenzen erkannt; referenzierte Dateien werden
nicht heruntergeladen. Die Ressourcen erhalten diese Verweise, eine
Offline-Wiederherstellung kann aber den Quelldateiserver benötigen. Relative
und weitere URI-Schemata werden nicht umfassend aufgelöst. Datei-/verwaltete
Anhangssicherung bleibt separat. Berechtigungen/Freigaben und Einladungsversand
werden nicht repliziert. Quellgesteuerte Löschung braucht separate Konfiguration
und ist deaktiviert. Gelöschte/ersetzte Sammlungen benötigen manuelle
Identitätsprüfung. Der Quellexport liest weiterhin gebündelt den Gesamtbestand;
kein Deltaexport über Sync-Tokens. Zielschreibzugriffe sind inkrementell. Diese
Grenzen werden nicht durch einen erfolgreichen Importer-Exitcode verdeckt.
