# Collection analysis on Apple silicon

M4 Max, 36 GB, macOS 27.3, debug build, 60 Hz, 21 December 2026. Local models, one
worker at a time. The preview worker consumes at most 32 frames per invocation.
The child checks a device hint between images and before expensive inference. The existing
200 ms Process cancellation poll publishes changes only while the child runs. The hint
is an atomic UTF-8 file named device in the private job directory with values ne, gpu
and pause. A worker can ignore it if it has no accelerator options.

## Navigation

Run --passive-bench with a JSON array of 48 local JPEG paths and a configured preview
worker. Eight rounds, four per mode, 188 next-photo actions per mode. Local 640 px
previews at 45 ms intervals. Times in ms, median / p95.

| Passive | Entry ready | Main thread CPU |
| --- | --- | --- |
| Off | 9.05 / 13.51 | 3.55 / 6.59 |
| On | 9.69 / 13.11 | 4.03 / 7.10 |

A step after the child had started reached the next entry in 8.55 ms and observed
cancellation at 23.76 ms. All 48 files received scores after the idle delay.
Continuous navigation defers inference. This measures cache entry readiness, not presentation.

## Camera

Run --cinematic-bench --cadence-probe --cadence-short --cadence-manual
--use-renderer-receipt with two 1728 × 2592 and 2592 × 1728 JPEGs. Repeat with an
independent preview worker continuously running on the Neural Engine, deliberately
bypassing the normal motion pause. Four moves per run, the final two also requesting
24 thumbnails each. Count gaps over 1.5 refresh periods between presented moving frames.

| Worker | Moving frames | p95 gap, all rounds | Worst gap | Late gaps |
| --- | ---: | ---: | ---: | ---: |
| Off | 587 | 16.67 ms | 33.33 ms | 1 |
| Running | 587 | 16.67 ms | 16.67 ms | 0 |

A short stress check, insufficient to infer a speedup. The first longer run lost
key-window focus and was discarded. No Intel or sustained thermal test.

## Reviewing a set

With a local manual analyzer and LibraryReviewProvider configured, run the debug app
with --passive-bench MANIFEST --review. Twelve JPEGs produced twelve records for the
selected provider with ten scores each in both device modes. The first manual judgment
survived the second import. Opening the review window took 44.6, 13.2 and 10.2 ms of
main thread CPU over three visits, excluding asynchronous image loading. A separate
32-photo worker run switched from NE to pause to GPU without losing records.

The review threshold applies to the selected label in this sheet only. Precision and
recall include only manually judged examples. Use Hide scores and review all frames
in order to avoid bias from selecting likely matches. Manual marks survive a new
analysis of unchanged files. They are part of the local catalog and are lost if it
is cleared. Manual workers with LibraryAnalyzerPreviewFallback enabled receive an
optional base64 previewJPEG for formats outside JPEG, PNG and WebP.

## Archive reanalysis

With --review --archive the bench packs the same photos into a temporary ZIP under
a nested directory, exercises the indexing picker and checks that including both
the directory and ZIP selects the archive once. The first pass starts with the
archive file URL. The second uses the set URL returned by the catalog map. Each pass
checks the original member preview and saved predictions. The unchanged member keeps
its judgment on the second pass. LibrarySearchTests covers duplicate leaf names
in different archive paths, stored and deflated JPEGs and a directory named folder.zip.
