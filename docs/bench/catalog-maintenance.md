# Catalog maintenance on M4 Max

Run CatalogMaintenanceTests.readOnlyAudit with LOUPE_AUDIT_CATALOG set to the
absolute path of an existing Catalog.db. It opens the supplied file read-only.
Tests of removal and optimization use disposable databases.

The development library contained 266,154 files in 7,412 folders, including
256,392 records on network shares. Sampling a single-worker run found readdir
on the waiting path. The final width uses one worker per four physical cores,
clamped to 1–3. A separate pool allows two additional occupied slots for
timed-out system calls. Cancellation stops launching probes and ignores late
answers. A blocked kernel call can still hold its own slot.

| Debug audit | Seconds | Checked | Protected | Candidates |
| --- | ---: | ---: | ---: | ---: |
| Initial serial, strict mount path check | 101.67 | 176,868 | 89,286 | 6,683 |
| Three workers, stop share on first timeout | 16.78 | 179,674 | 86,480 | 8,363 |
| Three workers, two timeout threshold, reserve slots | 73.65 | 217,069 | 49,085 | 13,152 |

The first run predated the APFS startup/Data mount fix. Availability, filesystem
caches and coverage varied between runs. The numbers are elapsed times for
different amounts of work. The last run kept 27,987 rows on unmounted volumes,
131 due to a timeout or busy lane, and 20,967 with inconclusive evidence.
Candidates are a preview. No cleanup was applied to the development library.

Reads avoid a per-file stat on the initial pass. An unchanged archive mtime
can only retain entries. Cleanup obtains a fresh snapshot and rechecks missing
names and folder identities, including case-insensitive filesystem lookups.
A missing folder requires a readable direct parent, an absent name there,
and a matching volume. An empty remote directory cannot prove deletion.
Inaccessible parents, ambiguous mount-point-only identities and invalid
archives are deliberately conservative. A server that silently hides files
and returns file-not-found even for explicit lookups can still be ambiguous.

The cleanup pass revalidates database revisions in transactions of up to
32 rows. Both databases use SQLite optimize and incremental vacuum in steps
of at most 64 pages, yielding to foreground activity between steps. Returned
disk space depends on free pages and WAL checkpoints. No full database rebuild
or immediate reduction in file size is guaranteed.
