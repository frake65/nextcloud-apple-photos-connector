# Konzept: Bestandsabgleich mit vorhandenen Nextcloud-Dateien

**Stand:** 16. Oktober 2026  
**Status:** Konzeptentwurf, nicht implementiert

## Ziel

Photos Connector soll ausgewählte Assets aus Apple Fotos mit passenden Bild- und Videodateien abgleichen, die bereits in Nextcloud liegen – auch wenn diese Dateien nicht durch Photos Connector hochgeladen wurden. Der Nutzer entscheidet je Importlauf, ob alle ausgewählten Dateien übertragen oder exakt bereits vorhandene Dateien übersprungen werden.

Bei einem exakten Treffer soll Photos Connector das Apple-Fotos-Asset mit der vorhandenen Nextcloud-Datei verknüpfen. So können Albumzuordnungen weiterhin hergestellt werden. Die vorhandene Datei wird weder verschoben noch verändert oder gelöscht.

## Ausgangslage im vorhandenen Code

Der Server hat bereits einen benutzerbezogenen SHA-256-/Größenindex für bestätigte Connector-Uploads. Eine Hintergrundmigration kann diese bestätigten Uploads nachtragen; `uploads/prepare` kann Inhalt wiedererkennen, der bereits als Connector-Upload bestätigt wurde. Die README und der Code grenzen diese Funktion ausdrücklich ein: Sie erfasst keine beliebigen Nextcloud-Dateien und ist noch nicht in das `new`/`known`-Matching des Inventars eingebunden.

Der macOS-Client sendet derzeit Asset-Identität, Medientyp, Aufnahmedatum und Dateiname, aber keinen Inhalts-Hash. Ein Abgleich mit beliebigen bestehenden Dateien ist damit noch nicht möglich.

## Vorgeschlagener Ablauf

### 1. Suchbereich festlegen

- Der Nutzer wählt einen oder mehrere Nextcloud-Ordner und aktiviert optional die Unterordner.
- Gespeichert werden Nextcloud-Ordner- bzw. Node-IDs und die Nutzerzuordnung, keine frei eingegebenen Serverpfade.
- Die erste Ausbaustufe beschränkt sich auf vom Nutzer auswählbare Ordner im Nextcloud-Dateibereich. Gruppenordner und externe Speicher werden separat geprüft und erst nach erfolgreichem Berechtigungs- und Lasttest freigegeben.
- Ein Status zeigt gewählte Bereiche, Katalogfortschritt, letzte erfolgreiche Aktualisierung und bekannte Lücken.

### 2. Katalog asynchron aufbauen

Der Server katalogisiert Dateien unabhängig vom Import-HTTP-Request. Ein wiederaufnehmbarer Hintergrundjob arbeitet je Nutzer und Ordnerbereich in kleinen Portionen. Nextcloud empfiehlt die Files-Node-API als primären Zugriffspfad; der direkte Zugriff auf den Metadaten-Cache soll begründet bleiben. Ressourcenschwere Jobs können zeitlich verschoben und in ihrer Parallelität begrenzt werden. Die [Nextcloud-Filesystem-API](https://docs.nextcloud.com/server/stable/developer_manual/basics/storage/filesystem.html) und die [Dokumentation zu Hintergrundjobs](https://docs.nextcloud.com/server/stable/developer_manual/basics/backgroundjobs.html) sind dafür die maßgeblichen Referenzen.

**Metadatenphase:** Für unterstützte Bilder und Videos werden zunächst Nutzer, Bereich, Datei-ID, Größe, MIME-Typ, Änderungszeit, ETag und Katalogstatus erfasst. Der Kataloglauf speichert einen Fortschritts-Cursor und kann nach Prozessabbruch fortgesetzt werden.

**Hashphase:** Eine nachgelagerte Warteschlange berechnet vollständige SHA-256-Prüfsummen im Streaming-Verfahren. Jede Jobausführung hat ein Zeit- und Bytebudget, verarbeitet nur eine begrenzte Zahl paralleler Dateien und priorisiert kleinere Bilder vor großen Videos. Unvollständige oder noch nicht gehashte Dateien bleiben ausdrücklich „nicht geprüft“; sie gelten nicht als sicher fehlend.

Änderungen und Löschungen aktualisieren die Einträge über Nextcloud-Dateiereignisse, soweit sie verfügbar sind. Ein regelmäßiger begrenzter Kontrolllauf erkennt verpasste Ereignisse. Für externe Speicher muss die Cron-Verarbeitung der Instanz zuverlässig aktiv sein. Die Nextcloud-Dokumentation empfiehlt für Produktionsinstanzen system cron und weist auf den Bedarf regelmäßiger Hintergrundverarbeitung bei externen Speichern hin. Siehe [Cron-Konfiguration](https://docs.nextcloud.com/server/stable/admin_manual/configuration_server/background_jobs_configuration.html) und [Filesystem-Architektur](https://docs.nextcloud.com/server/stable/developer_manual/server/architecture/files.html).

### 3. Beim Import exakt abgleichen

1. Der Client erhält wie bisher die Inventarantwort und bereitet das Original für den Transfer vor.
2. Während des ohnehin nötigen Lesens der Originaldatei ermittelt der Client Byteanzahl und SHA-256, möglichst ohne einen zweiten Lesevorgang.
3. Der Client sendet diese Werte beim Upload-Prepare zusammen mit der Auswahl des Nutzers: `uploadAll` oder `skipExactMatches`.
4. Im Modus `skipExactMatches` sucht der Server im Katalog nach gleichem Nutzer, gleicher SHA-256 und gleicher Byteanzahl. Vor der Verknüpfung prüft er, dass Datei-ID und ETag weiterhin zum katalogisierten Stand passen.
5. Bei einem gültigen exakten Treffer wird kein PUT ausgeführt. Der Server speichert eine eigene Zuordnung zwischen Quell-Asset und vorhandener Nextcloud-Datei. Der Treffer wird als „bereits in Nextcloud vorhanden“ ausgewiesen, nicht als Connector-Upload.
6. Ohne exakten Treffer – oder wenn der Katalog unvollständig bzw. veraltet ist – wird im gewählten Modus normal hochgeladen. Der Status macht sichtbar, dass kein sicherer Treffer vorlag.

Dateiname, EXIF-Datum und Bildabmessungen können Kandidaten eingrenzen, beweisen aber keine Identität. Sie dürfen deshalb allein keinen Upload überspringen. Ein späterer optionaler Hinweis auf mögliche, aber nicht exakte Duplikate sollte eine Bestätigung des Nutzers verlangen.

## Daten- und API-Änderungen

Vorgesehen sind konzeptionell drei getrennte Datenbereiche:

- **Katalogbereiche:** Nutzer, ausgewählte Nextcloud-Ordner-ID, Scanstatus, Cursor und Zeitstempel.
- **Katalogdateien:** Nutzer, Nextcloud-Datei-ID, Bereich, MIME-Typ, Größe, Änderungszeit, ETag, Hashstatus und gegebenenfalls SHA-256.
- **Asset-Verknüpfungen:** Nutzer, PhotoKit-Quell-Asset, vorhandene Nextcloud-Datei-ID, exakter Abgleichnachweis und Prüfzeitpunkt.

Die bestehende Tabelle bestätigter Connector-Uploads bleibt bestehen. Verknüpfungen zu extern vorhandenen Dateien werden nicht als fingierte Upload-Ziele gespeichert.

Die Prepare-Anfrage und -Antwort benötigen eine versionierte Erweiterung oder einen neuen Endpunkt. Die Antwort muss mindestens `uploaded`, `presentExact`, `possibleMatch` und `catalogPending` auseinanderhalten. Der Status-Endpunkt sollte eine Katalogfähigkeit und deren Protokollversion ankündigen. Ein alter Client bekommt dadurch keine unklare Teilantwort.

## macOS-Oberfläche

Vor jedem Import wählt der Nutzer:

- **Alle Dateien hochladen**
- **Exakte Treffer überspringen**

Während des Laufs erscheinen getrennte Zähler für hochgeladen, exakt bereits vorhanden, noch nicht geprüft und fehlgeschlagen. Die Auswahl bleibt für den gesamten Lauf stabil. Die Albumzuordnung läuft auch für verknüpfte externe Dateien.

## Datenschutz und Betrieb

- Katalogdaten und Hashsuche sind pro Nextcloud-Nutzer isoliert.
- EXIF wird nicht vollständig gespeichert. Für optionale Kandidatensuche werden höchstens normalisiertes Aufnahmedatum und Bildabmessungen gespeichert; GPS und Kameraseriennummern bleiben außen vor.
- Gehasht werden nur explizit unterstützte Bild-/Video-MIME-Typen und Endungen. Dateiendungen allein sind kein Vertrauensnachweis.
- Dateiinhalte werden ausschließlich über Nextclouds Dateisystemabstraktion gelesen. Direkte Pfade in `data/` oder direkte SQL-Abfragen gegen Nextclouds Datei-Cache sind ausgeschlossen.
- Der Katalog löscht oder verändert keine Nutzdateien. Ein Administrator kann einen Bereich pausieren, neu katalogisieren oder seinen Katalogeintrag löschen.
- Jeder Job protokolliert Dauer, Anzahl, Bytes und Fehlerklasse – ohne Dateinamen, EXIF-Inhalte, Hashes oder Zugangsdaten.

## Risiken und offene Entscheidungen

1. **Hashkosten:** Ein vollständiger Erstlauf liest alle unterstützten Datei-Bytes. Vor Freigabe sind Durchsatz, CPU, Speicher, Datenträgerlast und Laufzeit auf einem leistungsschwachen Nextcloud-Host zu messen.
2. **Große Videos:** Sollen sie im Hintergrund vollständig gehasht werden oder zunächst nur beim Import? Empfohlen ist ein niedriger priorisierter Hashlauf mit Bytebudget; bei Import bleibt ein noch ungehashter Treffer unbestätigt.
3. **iCloud-Originale:** Das Hashing setzt voraus, dass der Client die Originalressource bereitstellt. Dies kann vor dem Überspringen einen iCloud-Download auslösen, spart aber anschließend den Netzwerk-Upload zu Nextcloud.
4. **Ordnerabdeckung:** Festzulegen ist, ob geteilte Ordner, Gruppenordner und externe Speicher zur ersten Version gehören. Empfohlen: zunächst persönliche, explizit ausgewählte Ordner.
5. **Mehrere identische Dateien:** Bei gleichem Hash in mehreren Nextcloud-Pfaden muss die Zuordnung deterministisch oder mit Nutzerauswahl erfolgen. Dateien werden nicht zusammengeführt.
6. **Änderungen während des Abgleichs:** ETag und Datei-ID werden unmittelbar vor der Verknüpfung erneut geprüft. Bei Änderung wird der Treffer verworfen und der normale Uploadpfad fortgesetzt.

## Umsetzung in Etappen

1. **Machbarkeitsprototyp:** Ordnerauswahl, Nextcloud-Node-Traversierung, begrenzte Portionen und messbare Fortschritts-/Lastwerte. Insbesondere prüfen, ob sehr große flache Ordner ohne vollständiges Einlesen in den Speicher durchlaufen werden können.
2. **Katalog:** Migration, Metadatenindex, wiederaufnehmbarer Job, Hashwarteschlange und Änderungsinvalidierung.
3. **API:** Versionierte Prepare-Erweiterung, exakter Abgleich, getrennte externe Asset-Verknüpfungen und saubere Idempotenz.
4. **macOS-Client:** Hash beim Staging, Modusauswahl, eindeutige Zustände, Albumzuordnung und verständliche Kataloghinweise.
5. **Freigabe:** Integrations- und Lasttests mit synthetischen Daten, danach gestufter Test mit 100 und mehreren tausend Assets auf der dedizierten Testinstanz.

## Abnahmekriterien

- Ein vorhandenes Byte-identisches Asset im ausgewählten Ordner wird im Skip-Modus ohne PUT verknüpft; im Modus „Alle hochladen“ wird es regulär übertragen.
- Gleicher Dateiname bei anderem Inhalt wird niemals als exakter Treffer behandelt.
- Verknüpfte externe Assets bleiben für Albumzuordnungen verfügbar und werden nicht als Connector-Uploads gezählt.
- Teilscan, Prozessabbruch, Wiederaufnahme, Dateiänderung, Umbenennung, Löschung und gleichzeitige Imports sind getestet.
- Nutzergrenzen gelten für Katalogsuche und Verknüpfungen.
- Auf einem kleinen Testhost bleiben Speicher und parallel laufende Hashjobs innerhalb dokumentierter Grenzen; unvollständige Scans sind im Client sichtbar.

## Quellen

- [Nextcloud 35: Background Jobs](https://docs.nextcloud.com/server/stable/developer_manual/basics/backgroundjobs.html)
- [Nextcloud 35: Filesystem API](https://docs.nextcloud.com/server/stable/developer_manual/basics/storage/filesystem.html)
- [Nextcloud 35: Filesystem-Architektur und Scanner](https://docs.nextcloud.com/server/stable/developer_manual/server/architecture/files.html)
- [Photos Connector Server: ContentIdentityRepository](https://github.com/frake65/photos-connector-server/blob/main/lib/Db/ContentIdentityRepository.php)
- [Photos Connector Server: UploadTargetService](https://github.com/frake65/photos-connector-server/blob/main/lib/Service/UploadTargetService.php)
- [Photos Connector Client: AssetInventory](https://github.com/frake65/photos-connector-clients/blob/main/shared/InventoryCore/Sources/InventoryCore/AssetInventory.swift)
