# Browser opening and far scrolling, Pilot 30

Apple M4 Max, arm64, Xcode 27.3 build 27C47, Swift 6.4.4. Debug probes with the
[previous fixture and invocation](2026-12-17-browser-comparison.md). Each new
process opened 10,000 local JPEG entries with a warm persistent catalog, then
returned three times via a 100-entry folder. The fixture uses hard links. The
1100 × 720 pt test window floated during the run because occlusion caused
timeouts in preliminary runs. All included selection checks reported visible.
These timings exclude window creation, Instruments and memory sampling.

## Median wall time and main-thread CPU in milliseconds

The control uses Pilot 29 code with the same added endpoint checks as the two
other builds. Three launches each of control, index only and combined, followed
by combined, control, control, combined. Five first opens and 15 returns per
endpoint build, three first opens and nine returns for index only. Each cell
shows elapsed / main CPU. Opening milestones accumulate from startBrowsing.
Picture readiness means positive naturalWidth on the expected DOM image.
It includes polling and does not measure display presentation.

| Action | Control | Index only | Combined |
|---|---:|---:|---:|
| First dispatch | 82.78 / 56.18 | 80.19 / 56.50 | 78.19 / 57.35 |
| First full listing and visible IDs | 456.31 / 213.27 | 416.12 / 172.32 | 406.33 / 171.33 |
| First selected picture | 609.23 / 239.88 | 434.57 / 180.70 | 467.00 / 189.99 |
| First jump to last picture | 22.91 / 6.43 | 31.75 / 6.40 | 18.69 / 6.53 |
| Return selected picture | 207.91 / 84.83 | 199.05 / 82.93 | 205.52 / 82.94 |
| Return jump to bottom IDs | 22.02 / 8.77 | 15.53 / 2.50 | 1.67 / 1.35 |
| Return jump to last picture | 45.85 / 13.84 | 38.46 / 7.09 | 25.77 / 5.88 |
| Return jump back to first picture | 22.62 / 3.99 | 23.65 / 4.35 | 21.54 / 3.99 |

First picture variability remains high. The slowest control took 1420 ms and the
slowest combined run took 1562 ms. The small samples cannot establish an improvement
in worst-case latency. The two changes have different goals. Preparing streamed
listing indexes off the main actor reduces CPU at opening. Sending demand before
DOM changes and coalescing disjoint jumps in a microtask removes a frame wait.
The viewport budget and one-in-flight range policy are unchanged. Cached restores
still pay synchronous indexing cost. No Intel, network-share or trackpad timing here.

## Instruments

Separate Time Profiler recordings using xctrace record --launch for both builds.
Used toc, list tracks, show --calltree Profile --top-functions and the main thread
CPU summary, then show --source on the regular call tree. Main thread total sample
weight went from 1.06 s to 901 ms across the scenario. Average main CPU was 16.9%
over 7.21 s and 15.0% over 6.88 s. Both runs returned no hang rows with triage
--style hangs. The profiled control also logged a Metal drawable allocation warning
and conflicting AppKit constraints, so these traces cannot validate presentation.

| Main thread symbol | Control inclusive / self ms | Combined inclusive / self ms |
|---|---:|---:|
| FolderBrowserSource.remember | 222 / 0 | 109 / 0 |
| FolderBrowserSource.sendRequest | 47 / 0 | 24 / 0 |
| BrowserDocument.load | 20 / 0 | 18 / 0 |
| ListingIndex.init inside remember | — | 100 / 1 |

Nested weights overlap. Zero self means no leaf sample. The largest remaining
synchronous index node had 21 ms each on ID lookup and insertion and 30 ms on
file stamp insertion. Next investigate sharing indexes on immediate restores.

## Process footprints

One separate LaunchServices launch per variant, isolated bundle and resource coalition.
At approximately 100 ms intervals, enumerate all WebKit helpers attributed by coalition
or responsible PID and sum their phys_footprint with the host in that sample. Both signals
agreed and all readings succeeded. One WebContent, GPU and Networking instance each for
the web runs. Native had none. Settled values are medians 2 to 11 seconds after the
MEMORY marker, emitted one second after the last round. MiB, rounded independently.

| Variant | Host settled | WebContent | GPU | Networking | Total settled | Sampled peak total |
|---|---:|---:|---:|---:|---:|---:|
| Native reference | 235.9 | 0 | 0 | 0 | 235.9 | 476.2 |
| Control | 164.8 | 71.7 | 30.3 | 4.8 | 271.6 | 1035.3 |
| Combined | 154.4 | 72.6 | 32.9 | 4.9 | 264.8 | 1041.0 |

At the combined peak 3.10 s after launch request, the host accounted for 445.7 MiB,
GPU 421.2, WebContent 168.6 and Networking 5.5. Sampling can miss shorter peaks.
Per-process charges can overlap shared resources. A single run per build is insufficient
to infer a memory improvement. Profile the transient GPU and host allocations together
before changing cache sizes.
