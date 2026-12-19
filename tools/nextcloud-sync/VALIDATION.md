# Validation and production handover

## Environment and scope

Validated on 2026-11-09 against `cloud.multivalenzen.de` (`192.168.0.5`) and
`backup.kettenbeil.de` (`192.168.3.3`), using SSH user `root`, container
`nextcloud-aio-nextcloud` and Nextcloud user `Frank`. Both installations reported
Nextcloud `35.0.3 RC1` / `35.0.3.0`, PostgreSQL, no maintenance mode and initially
no pending database upgrade. Installed backend methods, PostgreSQL columns and
source code were inspected rather than assuming version compatibility.

The successful full-size test used a consistent snapshot containing 4,462 original
resources: 3,728 calendar resources and 734 vCards in seven calendars/two books.
Logical write counts below refer to backend operations, not individual SQL statements.
The implementation writes through internal backends; no HTTP DAV operations or
raw SQL data writes are used. Production synchronization has **not** been applied.
The English document is the technical reference.

## Data integrity

| Original display name | Source ID | Resources | VEVENT | VTODO | Recurrence exceptions |
| --- | --- | ---: | ---: | ---: | ---: |
| Aufgaben | 14 | 1 | 0 | 1 | 0 |
| `"Urlaub "` (trailing space retained) | 20 | 4 | 4 | 0 | 0 |
| Geburtstage von Kontakten | 5 | 55 | 56 | 0 | 1 |
| Haus und Auto | 6 | 44 | 53 | 0 | 9 |
| Frank | 7 | 1,883 | 1,960 | 0 | 77 |
| Moni und Frank | 8 | 373 | 384 | 0 | 11 |
| Moni (Monika Rudolf) | 9 | 1,368 | 1,386 | 0 | 18 |

All rows matched the isolated target. Resource UID uniqueness was checked within
each collection; repeated UIDs in different calendars are valid and were tested.
The addressbooks matched 411 vCards (`Kontakte_ohne_gruppen`, source ID 3) and
323 vCards (`Kontakte`, source ID 4). Every newly written resource was checked
byte-for-byte through the backend and independent database read-back. A fresh SSH
snapshot then verified names, resource/component counts, UIDs, recurrence-instance
identities and semantic hashes for the entire isolated copy.

The unique five-VEVENT/four-exception regression fixture comes from source calendar
`Frank` (ID 7). All five original components survived together. Tests also cover
same UID in separate calendars, identical display names, Unicode/trailing spaces,
vCard images/custom fields/categories, unchanged repetition, resource deletion,
stale-plan rejection and rollback after a deliberately injected post-rename error.
The source collection timezone of `Urlaub ` is nonempty (453 bytes); its creation
and removal through the internal property API were separately verified, together
with reading the original timezone/resource bytes from a protected preimage.
The final full-size resource test preceded this additive timezone-property test;
the seven-minute import was not repeated solely for that metadata extension.

28 local tests pass, both PHP files pass syntax checks, and six read-only tests on
the installed Sabre version cover folding, line endings, property order, numeric
UIDs, vCard field groups and embedded binary photos. Actual transport truncation
is covered at protocol level; a real SSH connection was not deliberately killed
mid-commit. Lost local creation-state recovery was verified against target receipts.

## Performance

Measurements were taken on the supplied hardware, not extrapolated from a desktop.

| Scenario | Measured time | Writes | Measurement boundary |
| --- | ---: | ---: | --- |
| Source bulk snapshot | 3.648 s | 0 | 16,816,741 wire bytes, complete resources and metadata |
| Initial target snapshot | 27.475 s | 0 | Existing pre-test target inventory/resources |
| Full isolated first import plus verification | 393.309 s | 4,471 | Nine collection creations plus 4,462 resources; excludes the two preceding reads |
| Complete first cycle | approximately 424.432 s (7 min 4 s) | 4,471 | Sum of the preceding measured phases |
| Unchanged repeat | 28.946 s | 0 | Fresh source/target reads and planning |
| Two incremental writes plus verification | 30.597 s | 2 | Starts from the just-read snapshots; backend phase 9.969 s |
| Incremental cycle including reads | approximately 59.543 s | 2 | Composition of adjacent measured read/planning and incremental phases |
| Original five-component series in small regression | 3.437 s | 6 | Two isolated calendars, one test book, two copies of the series and one birthday-bearing synthetic vCard |

The small unchanged **planning-only** check took less than timer precision; it is
not presented as an end-to-end no-change runtime. The full unchanged measurement
above includes actual fresh reads. The real source did not change during the
successful full-size benchmark; its immutable captured snapshot was the test
reference. All active UUID test collections were removed afterward; Nextcloud may
retain deleted test calendars in its normal trash. Target journals remain private.

The first full import is **not under five minutes**. Its cost is primarily the
installed per-resource backend/index/event work (373.024 s across creation batches).
Follow-up runs avoid unchanged writes. No directly measured speedup ratio over
the former DAV tool is claimed. PHP is capped at 256 MiB; responses are capped at
64 MiB; a remote watchdog limits each phase to 570 seconds and SSH to 600 seconds.

## Test incident and correction

An early full-data contact test exposed a Nextcloud `BirthdayListener` side effect:
card writes also regenerated entries in the excluded automatic birthday calendar.
A UID conflict there rejected the monolithic transaction. A subsequent collection-
batched test committed one isolated book before the second encountered that
conflict; 67 generated birthday resources then referenced the test-book URI.

Those 67 journal-proven addresses were returned to the matching original
addressbook/contact identities. The generated calendar was backed up before the
correction, and every resource payload/count was preserved byte-for-byte during
that correction. A byte-exact baseline of the generated calendar from **before**
the early tests was not captured; equality of historical generated timestamps is
therefore not claimed. The personal source/target collections were not overwritten
by test operations. The user separately confirmed intentionally trashing old
productive target calendars during the work.

The final adapter replaces only `BirthdayListener` inside its own PHP process.
It changes no global/user setting, preserves other typed backend events and checks
that the generated calendar fingerprint is unchanged before each commit. A
birthday-bearing vCard regression passed with this guard. The normal Nextcloud
listener remains installed; isolation applies only to this backup process. Final checks found no
active journaled test collections and no remaining test birthday references.
Detailed evidence remains in protected local reports and target preimages/receipts.
Legacy preimage format 1 requires manual metadata review; production preimages use
format 2 and include collection timezones.

## Reviewed source and proposed target mapping

The user first approved same-URI adoption. The final preflight found six mapped
target calendars trashed; the user confirmed those deletions were intentional.
They remain in trash. The user subsequently approved all six replacement
mappings and explicitly released the initial apply.

| Source ID | Exact target display name | Proposed target action |
| --- | --- | --- |
| 14 | Aufgaben | Keep target ID 14; correct display name |
| 20 | `"Urlaub "` | New calendar; preserve source collection timezone |
| 5 | Geburtstage von Kontakten | New calendar |
| 6 | Haus und Auto | New calendar |
| 7 | Frank | New calendar |
| 8 | Moni und Frank | New calendar |
| 9 | Moni (Monika Rudolf) | New calendar |
| Addressbook 3 | Kontakte_ohne_gruppen | Keep target ID 3; correct display name |
| Addressbook 4 | Kontakte | Keep target ID 12; correct display name |

New internal URIs have the form `ncsync-<source-identity-prefix>-calendar-<source-id>`.
These are storage addresses; they are not displayed as names. No `migrated`,
`Import` or `Backup` name prefix will be added. Previous target IDs/URIs remain in
the configuration for audit. No trash restoration or deletion is planned.

## Production initial apply

The completed current dry-run plans 3,740 operations:

- Six new calendars with exact original names and source calendar capabilities/timezone.
- 3,727 complete calendar resources in those six calendars.
- Three display-name corrections: existing `Aufgaben` and the two addressbooks.
- Four complete vCard updates in the existing addressbooks.

The user released the apply after the required Phase E review. All 3,740 planned
operations were written in 351.7 seconds. The independent final verification
returned `ok: true` with zero differences. A fresh follow-up dry-run planned zero
writes. Both deletion settings remained false and existing trash was untouched.

The new target calendar IDs are 56–61: source 20 → 56, 5 → 57, 6 → 58,
7 → 59, 8 → 60 and 9 → 61. Their display names match the source exactly,
including the trailing space in `Urlaub `. The existing `Aufgaben` calendar
and both addressbook display names were updated. All 4,462 calendar/addressbook
resources matched after verification; recurrence exceptions and VTODOs were
included.

Protected evidence: `reports/production-first-apply.json` and
`reports/production-post-apply-dry-run.json`.

Additional protected evidence: `reports/production-dry-run.json`,
`reports/benchmark-21f8c4d53c1f4f149ade03ca5ea2c5ab.json`, the qualified self-test
named in `config.json`, `reports/canonical-regression.json`,
`reports/birthday-test-link-repair-applied.json` and
`reports/birthday-test-link-check.json`. Reports are intentionally excluded from Git.

## Remaining limits

Seven URI references were detected in `Frank`; referenced files are not downloaded.
Resource bytes retain those links, but an offline restore may still depend on the
source file server. Relative/other URI schemes are not comprehensively resolved.
A file/managed-attachment backup remains separate. ACLs/shares and scheduling
messages are not replicated. Source-authoritative deletion requires separate
configuration; it is disabled. Restoring deleted/recreated collections requires
manual identity review. Source export is a bulk full read, not sync-token delta
export; target writes are incremental. These limits are explicit, not hidden by a
successful importer exit code.
