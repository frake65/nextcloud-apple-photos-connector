# Nextcloud calendar and contacts backup

## Status

Implemented standalone bulk SSH/PHP backup for the inspected PostgreSQL Nextcloud
installations. Source: `root@192.168.0.5`; target: `root@192.168.3.3`; Nextcloud user:
`Frank`. Both reported `35.0.3 RC1` (`35.0.3.0`). Existing Apple Photos Connector
modules are unchanged. Production writes remain disabled until explicit release.
See [validation](VALIDATION.md) for measured results and remaining limits.

## Installation

Requirements: Python 3.9+, OpenSSH and an SSH key with Docker access on each host.
The container requires PHP and a Nextcloud installation root (`nextcloud_root`,
default `/var/www/html`) containing `lib/base.php` and `occ`. No pip packages or
Nextcloud app installation are needed. Copy this entire directory to the machine
that will orchestrate backups; protect it and its reports from other users.

`config.json` contains pinned instance identities and nine collection mappings;
six new calendar mappings are proposals awaiting review after the user intentionally
trashed the previous targets. Earlier target identities remain recorded for audit. `ssh_identity_file` is a **path**, never key material. Adapt the path on
another machine. Keep private keys in SSH configuration/agent or protected key
files. SSH is noninteractive with strict host-key checking. Verify host trust
independently; unknown host keys are not enrolled automatically. SSH user `root`
and Nextcloud user `Frank` are different accounts. Docker runs PHP as `www-data`.
The supplied access needs broad Docker privileges; deployment may instead use a
restricted SSH account and an operator-reviewed command wrapper.

## Commands

Run from this directory:

```sh
./nextcloud-sync --report reports/inventory.json inventory
./nextcloud-sync --report reports/mapping.json mapping
./nextcloud-sync calendars --dry-run
./nextcloud-sync contacts --dry-run
./nextcloud-sync all --dry-run
./nextcloud-sync verify
./nextcloud-sync status
```

Options `--config PATH`, `--report PATH` and `--run-id ID` precede the command;
`--dry-run`/`--apply` may follow it. Dry-run is default. `mapping` writes an
**unreviewed proposal**, never changes the active configuration. Review every
source collection and every adoption/new-collection decision. Dry-run previews
unreviewed mapping entries and lists them as requiring review; apply rejects them. Confirmed mappings
use source instance/owner, collection kind, source ID **and URI**, and target ID
and URI. Names and filenames never establish cross-server identity. A new source
collection stops planning until its mapping is reviewed; duplicate names are safe.

After successful tests, review the dry-run and obtain explicit production release.
Only then set `production_approved` to `true` and use:

```sh
./nextcloud-sync --report reports/first-apply.json all --apply
```

The supplied configuration leaves this flag `false`. Backend hashes and versions
must also match the successful regression qualification. After any upgrade,
re-inventory, rerun isolated tests and review qualification before applying.
Exit codes: 0 success; 2 CLI misuse; 10 configuration/protocol/storage error;
20 inventory incomplete; 30 mapping/approval/remote-plan failure;
40 transport timeout; 50 verified remaining differences.

## Architecture decision

| Variant | Integrity | Performance | Maintenance/version risk | Safety/recovery |
| --- | --- | --- | --- | --- |
| occ export/import + repair | Supplied evidence: 37 exceptions lost despite successful import | Fast export; repair adds work | Import behavior must be checked per version | Complete-resource validation and durable repair required |
| Complete-resource internal backends | Selected; byte-exact five-VEVENT and vCard regression passed | One bulk SSH stream per phase/collection, local backend calls, no HTTP DAV loop | Installed methods and backend source inspected; hashes/version pinned | Target preimages, DB transactions, event/index/token maintenance, receipts and read-back checks |
| Database transfer | Selected for reading only | Bulk streaming reads | Explicit PostgreSQL schema adapter | No direct INSERT/UPDATE/DELETE; raw writes rejected because hooks/index/cache consistency cannot be established |

`inventory.php` discovers version, schemas, collection metadata, occ commands and
backend signatures. `worker.php` reads complete original `calendarobjects`/`cards`
through `OCP\IDBConnection` and Nextcloud query builders. PostgreSQL bytea streams
are decoded correctly. A repeatable-read, read-only transaction provides each
source snapshot; header, resource checksums, unique addresses and completion/count
markers are checked before planning. No incomplete export can authorize deletion.

`engine.py` matches one-UID resources within their explicitly mapped collections,
compares full semantic trees, and transfers only changed payloads to the target.
Master events, exceptions, VTODO, VJOURNAL, VTIMEZONE, alarms and vCard data remain
together in their original resource. Resource URIs may differ between servers;
a collision with a different UID is allocated a deterministic address, never
silently overwritten. Duplicate UIDs/multi-UID resources require manual review.

Writes use installed `CalDavBackend`/`CardDavBackend` methods. Inspection confirms
these maintain denormalized fields, ETags, timestamps, change logs/sync tokens,
search properties and typed events. The sole deliberate exception is the generated
birthday-calendar listener: it is replaced with a no-op **inside this PHP process
only**. All other events remain active; no persistent setting is changed. Each
apply batch archives and fingerprints the generated birthday calendar, then
asserts it is unchanged before commit. Listener invocation is verified for card
writes. Backend, birthday listener and birthday service source hashes are pinned.
Collection names use backend `PropPatch`.
The backend code hash is rechecked before writes. A trashed UID conflict is
rejected instead of allowing the backend to permanently replace that trash item.

## Names and scope

The target **display name** is the exact source display name, including Unicode
and trailing spaces. An internal URI such as `migrated-frank` remains an address;
the visible name is `Frank`. No `migrated`, `Import` or `Backup` prefix is added.
Calendar collection timezones are copied and updated through the internal property
API, including removal. Target capabilities must cover all source component types;
incompatible existing collections stop safely. Original calendar components and
creation color are carried over; subsequent
synchronization of color, ACLs, shares, subscriptions and scheduling delivery is
outside this backup's scope. Existing unrelated target collections remain untouched.

Only collections owned by the configured principal are read. Automatically
generated `contact_birthdays` and addressbook URIs starting
`z-server-generated--` are excluded by explicit URI rules. Imported personal
collections such as `migrated-contact_birthdays` remain included. Extend these
reviewable rules in `collections()` if the deployment has other generated books;
never infer generated status from a display name.

## Deletion policy

`delete_objects` and `delete_collections` are separately configurable and both
false by default. Extra target resources are retained and reported; verification
returns 50 if differences remain. Enabling deletion affects only reviewed managed
collections after a complete source snapshot. Collection absence with deletion
disabled remains a reported difference. Calendar trash uses Nextcloud's configured
retention; addressbook deletion may be permanent. Preimages precede either.
Nextcloud files are never deleted. No Photos album memberships are changed.

## Concurrency, recovery and restore

Local runs sharing a configuration use an exclusive lock. Target runs use a
private filesystem lock. PostgreSQL locks the four base collection/object tables
in `SHARE ROW EXCLUSIVE` mode during precondition checks and writes. Every affected
collection must match its planned fingerprint before the first write. Lock
acquisition times out after 10 seconds; other DAV/background writers may wait
while a transaction is active. Reads remain available. Transactions cover each
collection batch; failed writes in that collection roll back. Each collection
uses a fresh SSH/PHP process. Earlier successful collections remain committed if
a later batch fails; their receipts and pending batch ID are retained locally and
on the target, so a fresh dry-run resumes from actual target hashes. Nextcloud events are dispatched by the
backend; external side effects of event listeners cannot be rolled back by SQL.

Before writing, the worker saves complete affected-collection preimages and the
request in `<datadirectory>/.nextcloud-sync/<run-id>.preimage.json` (0700 directory,
0600 files). Pending/committed receipts are saved there too. Every payload is
read back through the backend and independently from database rows before commit;
a fresh SSH snapshot verifies the final managed scope after apply.

After connection loss, do not infer commit from the SSH error. Rerun dry-run:
current hashes reveal committed updates. Newly created collection IDs can be
recovered from authoritative target receipts, including the commit/receipt crash
window: a recorded PostgreSQL sequence ID must still exist with the recorded URI.
No name-based adoption is used. Missing/recreated mapped targets stop safely.

To review restoration of an existing affected collection from a preimage:

```sh
./nextcloud-sync --run-id RUN_ID --report reports/restore.json restore
./nextcloud-sync --run-id RUN_ID --report reports/restore-apply.json restore --apply
```

Restore defaults to dry-run, requires the original target identity, retains extra
resources unless deletion was separately enabled, and needs production approval
for writes. Deleted/recreated collections require manual identity review/Nextcloud
trash restoration first; the tool will not guess a replacement. New collections
created by the backed-up run are not removed by preimage restoration. Current preimages (format 2) include collection timezones. Earlier development
preimages (format 1) require manual metadata review. Preimages
contain exact original resource bytes for operator-controlled recovery as needed.
Keep journals until the operator's retention policy permits secure removal; there
is no automatic journal purge. Include the journal directory in host backups.

## Tests and performance

```sh
python3 -m unittest discover -s tests -v
php -l inventory.php
php -l worker.php
./self-test
./benchmark
./cleanup-tests
```

`self-test` writes only new UUID-scoped test collections: an actual source series
with five VEVENTs/four exceptions, duplicate display names and a synthetic vCard
with photo/custom fields/groups. It checks update, exact names, no-change planning,
stale-target rejection, injected post-rename failure/rollback and deletion.
`benchmark` clones the entire source into isolated UUID collections, preserving
original display names, and measures first sync, no-change repeat and two changes.
It also checks authoritative receipt recovery. The unchanged scenario uses the
captured immutable source snapshot; a fresh live-source read is timed and any
concurrent live-source change is separately reported. These tools **do write isolated
test data** and clean it up; they do not need production approval. Failure leaves
private journals for diagnosis. `cleanup-tests` removes only test collections
proven by target-side `test_only` preimages and a strict UUID URI rule. It never
selects an arbitrary collection merely because its name looks like a test.

## Scheduling and limitations

After release, a scheduler can invoke an absolute executable/config/report path:

```sh
/absolute/path/nextcloud-sync --config /protected/config.json --report /protected/latest.json all --apply
```

Run under the account owning the SSH key; use a restrictive umask and monitor
nonzero exits. Preserve reports per run if audit history is required. `status`
prints local policy and metadata from the report selected by `--report`; the target journal is the durable
source for recovery, not a local cache. No scheduler is installed automatically.

Snapshots are streamed over SSH, but planning retains parsed metadata and source
payloads in memory with a 64 MiB wire-response ceiling. PHP is limited to 256 MiB.
Exceeding a limit fails closed; large deployments need partitioning. Unchanged
source data is still bulk-read/transferred/hashed each run, while target writes
and transmitted apply payloads are incremental. This is not a sync-token delta
export. A remote watchdog terminates phases after 570 seconds; SSH has a 600-second timeout. Data tables are not blindly copied.

Embedded attachment/photo data is preserved. External ATTACH/PHOTO/LOGO/SOUND
references are retained and counted; referenced binaries are **not downloaded**.
They may remain dependent on the original server. Full Nextcloud file/attachment
backup is a separate requirement. Canonical comparisons ignore line folding,
property/component order and harmless serialization differences supported by
Sabre; remaining mismatches are reported for review, not labelled automatic loss.
Reports and preimages contain personal data; temporary SSH output is private and
automatically unlinked. Remove local reports when no longer needed; do not commit
them. No passwords, private key contents or object payloads are written to console.

A historical test-only birthday-link correction helper, `repair-test-birthdays`,
accepts only journal-proven test origins, confirmed original addressbook identities
and exact matching contact UIDs. It archives the generated calendar and preserves
all resource bytes while returning addresses to the original books. Normal backup
runs never invoke this helper. See the validation incident record.
