# Viewer, catalog and Collections measurements, 28 December 2026

Apple M4 Max, arm64, Swift 6.4.4. Local debug builds using the macOS 26
deployment target, compared with the working tree at 87b6fde including the
preceding archive fixes. The isolated baseline used the same SwiftPM mirrors
and codec archives. No physical Intel Mac was available. Times below are
component measurements with synthetic fixtures. They do not predict the
latency of a network volume or a particular photo library.

## Story and scheduling

| Check | Before | After |
| --- | --- | --- |
| S1, changing context and panel count together on PNGs | loading stayed set in 4/4 review runs and a fresh baseline | StoryLoadingTests checks loading, stepping and replacing the list |
| S6, retained indexing handle after recompose | present after completion | cleared, an existing lead is selected without a new task |
| S3, cancelled requests reaching the next stage, visible / utility | 30/30 and 30/30 | 0/30 and 0/30 |
| S5, independent B starts before delayed A completes | 0/30 | 30/30 |
| S7, cancelled consumers retaining arrays while registration is blocked | 100/100 | 0/100 |

S2 used SequenceDirectionTests fixtures with one insertion per input,
capacity reserved for twice the input, and a cropped page for each source.
The paired test compared the prior method with the production method
(exposed to the test in an isolated build). Each pair asserted equality of
all beats. Median of three trials in milliseconds.

| Input pages | Slice retaining the growing array | Copy of at most eight recent beats |
| ---: | ---: | ---: |
| 128 | 3.33 | 1.73 |
| 256 | 10.61 | 4.34 |
| 512 | 32.04 | 7.15 |
| 1024 | 120.12 | 14.68 |

The test isolates copy-on-write during insertion. It does not measure every
pass of timeline construction. A Swift -O harness for S3 and S5 used the
pool and the panel scheduling function with the former ordering as control.
With two slots, a 40 ms sleep in A and one request for B, B's median / p95
start delay was 82.31 / 110.06 ms before and 0.023 / 0.050 ms after. The
worker can finish an already started synchronous call before observing
cancellation. DecodePoolTests and SequenceLabTests check ownership, priority,
retry and overlap independently of that timing.

## Index and editor

S4 uses 8192 shots with distinct 12,800-byte mask payloads and 432-byte
quality descriptors, three create/drop cycles. Sampled resident memory
relative to the process before the loop, in KiB. The samples include event
roles and offsets. The residual includes allocator reuse.

| Cycle | Peak before | Peak after | After dropping, before | After dropping, after |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 159696 | 12272 | 159824 | 12304 |
| 2 | 162032 | 13072 | 162032 | 13072 |
| 3 | 162032 | 15008 | 162032 | 15008 |

The shared snapshot retained 100 MiB of mask bits before and zero after.
Compact metadata still grows with the list. Story retains one catalog batch
of detailed records (32, shared with SubjectIndex) plus the current page.
A separate 67-shot test compares edits across a chapter boundary and checks
eviction and pinned results. The memory loop measures the index in isolation,
excluding image textures, the live window and the cost of later SQLite reads.

S8 uses CLOCK_THREAD_CPUTIME_ID around construction and layout of the
Director editor with 2000 subjects. The sheet animation is excluded.
A sample of the original test process included DirectorEditor.init. The
subject menu now holds one item before expansion instead of 2000.

| Main-thread CPU, ms | Before | After |
| --- | ---: | ---: |
| First open | 279.46 | 158.88 |
| Median of next three opens | 208.22 | 104.67 |
| First visit to Subjects | 12.02 | 13.98 |
| First return to Subjects | 11.23 | 10.73 |

The first visit still builds the table model. Opening a menu materializes
its items. To rerun the two opt-in measurements use
`LOUPE_INDEX_MEMORY=1 LOUPE_EDITOR_CPU=1 scripts/test.sh --no-parallel --filter 'longSeriesResidentMemory|directorSubjectOpeningCPU'`.

## Library and web

F1 uses a gated mask analyzer and four unrelated thumbnail reads. The
original code failed the single-start assertion. F2 uses a Home viewport of
6, 7 and 8 with a priority provider. The old reader also fetched 5 and 4.
ThumbnailStoreTests checks the exact read set, an empty viewport and
ownership changes.

F3 uses a synthetic catalog with no scores to time the original
missing-previews and sequence queries, the new shared-order pass and the
revision check for a verified folder. Medians of three trials, with 100
different seed lookups per revision trial. Run
`LOUPE_PASSIVE_REVISIT_BENCH=1 scripts/test.sh --filter passiveRevisitBenchmark`.

| Files | Two scans, ms | Shared order, ms | Revision check, µs |
| ---: | ---: | ---: | ---: |
| 1000 | 8.00 | 5.89 | 3.05 |
| 5000 | 41.70 | 30.16 | 3.23 |
| 10000 | 90.38 | 60.91 | 3.28 |

This check is one part of a return visit. The worker retains up to one
batch of verified folder revisions and one ordered Director input list.
Incomplete measurements are retried. The sliding vector horizon still checks
for evictions. The table excludes those checks and new classification work.

F4, SQLite 3.54.0 in memory, direct label, 10,000 files with two matching
score rows per file, half mounted. Median of nine runs via the Python driver.
The old query delivered 20,000 rows in each case. With 0%, 50% and 100%
artwork coverage, early reset visited 11, 47 and 23 rows respectively,
returning the same candidate IDs. Time fell from 9.06, 8.70 and 7.85 ms to
0.008, 0.027 and 0.015 ms. EXPLAIN used library_by_label and primary-key
probes. Separate DISTINCT queries used two temporary B-trees. A sparse
unfilled quota can still require a full scan, and a union may still sort.

F5 runs a child which ignores termination and finishes writing after 1.4 s.
The old caller returned after 1.02 s with incomplete output. The new caller
waited for exit (1.45 s including setup). A child that never exits keeps
analysis paused. The UI and Swift executor stay available.

F6 restores exact page coverage for the 209 active keys. The legacy roller
step still parses and rejects invalid values.

F7, Node 26.15.1, title order, median of nine early page changes after one
warmup, 48 albums per page. The test compared every returned row with the
old implementation. This measures JavaScript preparation without rendering.

| Albums | Sort per page, ms | Reused order, ms |
| ---: | ---: | ---: |
| 1000 | 1.236 | 0.009 |
| 10000 | 19.124 | 0.005 |
| 50000 | 149.382 | 0.006 |

Changing the selection or sort still prepares a new order. Deep photo pages
still traverse preceding albums without expanding every matching frame.


## Verification

The full render run reported 190 tests including four opt-in skips. The
parallel core pass hit timeouts in PDF bookmarks, Home, thumbnail covers
and browser inspector tests. Its application log ended without a summary.
The serial rerun reported 2772 core tests (eight opt-in skips), 79 settings,
three inspector and 11 XCTest cases, with no failures. To ensure the entire
application suite completed, separate serial runs selected LoupeTests by
suite initial (A–F, G–O, P–R, S, T–Z). They reported 156, 105, 93, 145 and
113 tests respectively, including ten opt-in skips. All five groups passed.
Skipped checks require optional input files, models, live libraries or
explicit benchmark settings. The web and kit-script suites passed as well.
