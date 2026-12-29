# Thumbnail generation and preparation ahead

Apple M4 Max, macOS 27.3, arm64. The test catalogs were disposable and local.
All SMB originals were read in place. No production catalogs were used.

## Generation throughput

Compared the existing November 29 release executable of `LoupeBench` with a
December 20 release build at `3ed523a`. Each run used `LoupeBench thumbs --limit 48`
with two reads, four decodes, 512-pixel thumbnails and F_NOCACHE. Each pair used
the same 48 JPEG files. The second pair reversed the build order. F_NOCACHE
does not control the SMB server's caches. The three sets are on an existing
network share and contain 89–101 images each.

| Set | Input MB | November files/s | December files/s | November read p50/p90 ms | December read p50/p90 ms | November/December decode p50 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| A | 717 | 12.36 | 12.88 | 143/222 | 138/203 | 90/91 |
| B | 820 | 10.19 | 9.93 | 186/226 | 185/257 | 124/124 |
| C | 634 | 6.08 | 15.58 | 303/466 | 125/155 | 90/92 |

All 288 requested thumbnails were created. Median decode time changed by at most
2 ms across each pair. Network read time varied substantially in set C. These
measurements do not establish a regression in the isolated image generator.

The matching parent directory returned 29 covers with four pictures each in
`LoupeBench thumbs --covers`. First 12 cold covers took 6.51 s in November and
7.14 s in December. All 29 took 16.10 and 23.79 s respectively. First 12 warm
covers took 0.11 s in both. Later repetitions varied substantially.

## Native File View work ahead

`a649917` (December 18) introduced the native File View with conditions on the
JPEG delivery callback that forced visible-only generation and disabled the
subfolder-cover queue, regardless of `thumbs-ahead=folder`. The same preference
had previously requested every photo in the current folder and the direct
subfolders of the folder cards in view.

`FileViewThumbnailAheadTests` exercises the real source with the native callback,
one visible photo, one visible folder card, 48 small PNGs in total and one nested
folder. The test keeps the viewport unchanged. Before restoring the preference,
after 3.02 s only the single requested photo was ready and the nested summary
was absent. After restoring it, 48/48 photos and the nested summary were ready
in 0.035 s. This timing is for the tiny local fixture. The existing thumbnail and
cover queues still own scheduling, resource caps and viewer priority.

## Avoiding SMB metadata requests during cover generation

A three-second `sample` at a 1 ms interval during the first December SMB cover
run recorded 494 `decode_mcu`, 460 `pread` and 482 `lstat` leaf samples. These are
wall-clock thread samples, including blocking system calls. The `lstat` stacks
were in Foundation's directory-type inference from `URL.appendingPathComponent`
inside `ThumbnailStore.folderCover`. The source listing already supplies that
type. Providing it explicitly avoids the filesystem lookup on the shared store
actor, including for catalog-derived samples and remembered picks.

Four further release runs on the same 29 SMB folders, alternating the change,
with the same sizes and two queue workers as above. Every pass completed 29/29
covers and 116/116 pictures. The first pair also included a 3-second sample
during cold generation.

| URL type | First 12 cold s | All 29 cold s | All 29 CPU s | First 12 warm s |
| --- | ---: | ---: | ---: | ---: |
| Explicit | 7.02 | 16.71 | 10.4 | 0.11 |
| Inferred | 6.61 | 16.28 | 10.4 | 0.11 |
| Inferred | 7.01 | 21.42 | 11.3 | 0.10 |
| Explicit | 6.44 | 15.54 | 10.2 | 0.11 |

The measured cold times overlap. The repeated profiles did not sample an
`lstat` leaf in either variant, so server-side caching and network variation
limit the inference about wall time. The explicit directory hints remove the
redundant filesystem operation independently of those timings. No queue limits
were increased.

## Passive classification on SMB

The app's configured preview classifier was used with the real `ThumbnailStore`
and 48 files from set A in a debug test build. Each mode used a new catalog,
four reader threads, the default two read and four decode slots, and F_NOCACHE.
The active request initially displayed 12 files. The full-folder modes let
the normal generator proceed to all 48. The viewport-only modes reproduce the
previous native browser's request. The jump modes request the last 12 files
at 12 s. The idle mode leaves the original viewport in place until all 48
thumbnails become available through passive classification.

| Mode | First 12 s | Ready at 12 s | Last 12 after jump s | All 48 s |
| --- | ---: | ---: | ---: | ---: |
| Full folder, classifier disabled | 3.94 | — | — | 15.60 |
| Full folder, classifier enabled | 3.79 | — | — | 15.55 |
| Viewport, classifier disabled | 3.91 | 12 | 5.02 | — |
| Viewport, classifier enabled | 3.73 | 21 | 4.89 | — |
| Viewport, classifier enabled, idle | 3.99 | — | — | 41.00 |

The idle mode started classification of its first 32 previews at 19.11 s
and completed that batch in 7.92 s. The remaining previews were ready at 41 s,
at which point the second classification batch was cancelled. Normal full-folder
generation keeps the classifier waiting until generation and catalog writes are
done. Its enabled/disabled results and the foreground jump show no measurable
slowdown in this run. The viewport-only request leaves other previews to the
classifier's serial preparation lane and its intervening classification batches.
This explains the reduced supply of ready thumbnails during browsing beyond the
initial viewport. The probe does not measure a jump during active classifier
inference; at 12 s it was still preparing previews.

Reproduce with `swift test --filter PassiveSMBProbeTests`, the normal decoder
build environment, `LOUPE_THUMB_PROBE_FOLDER` pointing to a folder with at least
48 images, and `LOUPE_THUMB_PROBE_EXECUTABLE` pointing to a compatible local
preview classifier. Run the probe by itself. It does not change the application's
catalog or persistent preferences.

## Verification

The final targeted app and core suites reported 218 tests, including two opt-in
benchmarks skipped by default. The actual native viewport test completed all
48 local thumbnails and the nested cover in 0.035 s. The existing offscreen
Metal cover-texture probe (`LOUPE_FOLDER_COVER_BENCH=1 LOUPE_COVER_TEXTURES=native`)
reached 16/16 textures at all five ranges in 66, 55, 315, 65 and 2 ms. The final
window-presentation check could not start rendering because the window was
occluded. The earlier visible-window check had reached all visible folders in
26–103 ms after the five scroll stops. Intel hardware was not available.
