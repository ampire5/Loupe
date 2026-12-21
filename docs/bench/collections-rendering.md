# Collections presentation on M4 Max

The local catalog test used 565 indexed folders, including 557 ZIPs. A sample of three
ZIPs (99, 100 and 510 photos) resolved back to archive entries, yielded a cached mosaic,
and returned readable bytes for the first matched photo. All archive names in this
fixture provided a complete date. Unknown month and invalid dates have unit fixtures.

The first debug enumeration took 4.23 seconds, then 154 ms with warm caches. After
switching the folder query to an existence check, the warm enumeration took 136 ms.
The first cold measurement has no matched after-run. All enumeration is asynchronous.
The separate reader avoids holding the thumbnail actor during SQL ranking.

The former SwiftUI renderer's debug --library-bench exercised a 940 × 640 window and a 540 × 600
compact layout with four generated test photos. The first Collections visit
took 91 ms of main-thread CPU through layout and returns took 69 and 63 ms.
Switches to the year selector, month feed and set map took 6–28 ms in three
rounds. The bench checks a three-photo subset with a gap, a four-photo full
folder and Back to the same set. Image loading and asynchronous queries are
excluded from the CPU numbers. Intel measurements are still pending.

## Local HTML experiment

A separate AppKit executable loaded the local prototype and its assets in one
nonpersistent WKWebView at 1180 × 770. The window was transparent and behind other
windows. Launch to a decoded first image (naturalWidth queried every 25 ms) took
349 ms. Each transition rebuilt the page from in-memory data and read scrollHeight.
Numbers include the JavaScript round trip. They exclude presentation and waiting for
all thumbnails. The Mac was building a release in parallel.

| Route | First, ms | Following three, ms |
| --- | ---: | ---: |
| Categories | 51 | 44, 42, 56 |
| Studios | 4 | 3, 3, 5 |
| People | 74 | 26, 25, 27 |
| Sets | 59 | 53, 62, 54 |
| Home | 19 | 19, 25, 22 |

The native window bench measures main-thread CPU on synthetic photos. Direct timing
comparisons against the above wall-clock DOM numbers would be misleading.

## Integrated Svelte trial

The same cached library and the same 1180 × 770 window were used on the M4 Max.
Each run opened a new debug process. The second pair reversed the order. Both
renderers used LoupeCore to enumerate all 565 sets, including the 557 archives.
In each process, open Sets and return to Home three times. During the third visit,
scroll down 6,000 points over three seconds. The release app is separate from the
test process. The comparison predates removal of the SwiftUI renderer. Run the debug
Loupe executable with `--collection-web-bench` to repeat the Svelte measurements.

| Metric | SwiftUI | Svelte / WKWebView |
| --- | ---: | ---: |
| First usable image in a new process, ms | 243–244 | 502–513 |
| Sets, median of six visits, ms | 34.5 | 56.5 |
| Home, median of six returns, ms | 60 | 29 |
| Scroll interval, median, ms | 16.7 | 17 |
| Scroll interval, p95, ms | 16.7 | 25–26 |
| Scroll intervals over 33.34 ms | 0 | 0 |
| Maximum sampled footprint by run, MiB | 196, 173 | 739, 745 |

Native readiness uses the first thumbnail assignment, WebKit polls for the target
page and a loaded image every 8 ms. These are proxies for first display. The
scroll test samples CADisplayLink callbacks in AppKit and requestAnimationFrame
in WebKit. Neither proves every frame actually reached the screen. Vitals samples
include the new WebContent, GPU and Networking helpers, isolated by their process
IDs before and after launch. WebKit host alone measured about 70 MiB. The sum is
an observed high sample, not an exact peak or steady-state prediction. Early
occluded runs that stopped delivering frame callbacks are excluded. The controlled
runs used a foreground floating window. Test on Intel, high-refresh displays,
multiple tabs and cold network folders before choosing a default for distribution.

Collections uses Svelte for browsing and keeps the combined label editor,
photo grid, viewer and file handling native. Swift owns navigation and provides a checked list of set IDs,
thumbnail requests, and subset commands. In the interaction probe, hovering a real
100-photo set showed frame 54. Clicking the track selected frame 54, and the count
opened a four-photo subset. The debug `--library-bench` also sends synthetic AppKit
back and forward button events through ViewerWindow.

### Follow-up

Prioritize Svelte for catalog composition. For large lists, test a virtual window
of visible rows, smaller decoded surfaces matched to requested card sizes, and
an explicit memory budget across hidden tabs. Repeat the same test including
helper processes. The SwiftUI catalog renderer has since been removed.

### Svelte-only integration, 2026-12-20

The debug `--library-bench --history-only` passed with the bundled Svelte page
and four generated photos in a disposable catalog. Main-thread CPU through
layout was 94.85 ms on first entry and 68.08 and 68.88 ms on returns. The
three result-grid actions measured 67.28, 65.95 and 63.91 ms. Route changes
measured 2.53–7.19 ms, excluding asynchronous document rendering. The bench
verified the retained page, navigation history, frame playlists, filtered grids,
Go to Set on Disk and adding a filter. Physical side-button input and Intel
performance were not measured in this run.

## Passive collection during viewing

Debug Loupe on M4 Max, 1180 × 770 AppKit viewer, 48 local full-size JPEGs
(374 MiB). Run with `--passive-bench` followed by a JSON array file of paths
and a trusted local preview classifier configured. The fixture uses one temporary
folder, a new store and image cache per round, and a 45 ms pause between steps.
The system file cache is shared. Order was off/on/on/off/on/off/off/on, giving
188 steps per condition. The second series included interruption. The following
numbers precede a final change to coalesce duplicate object IDs and honor
Pause Ahead, cache reset and process termination.

| Second series, ms | Off | On |
| --- | ---: | ---: |
| First entry with complete listing, median | 102.77 | 97.97 |
| Step to viewer entry ready, median | 5.604 | 5.643 |
| Step to viewer entry ready, p95 | 127.36 | 24.11 |
| Main thread CPU inside step, median | 2.140 | 2.147 |
| Main thread CPU inside step, p95 | 2.742 | 2.581 |

The first series gave median wall times of 5.674 and 5.548 ms, and median
step CPU of 2.164 and 2.121 ms. Entry readiness polls every millisecond and
does not include final display scanout. Step CPU excludes later callbacks.
The long tail is sensitive to prefetch misses and run order. No speedup is
inferred. Intel and live network playback remain unmeasured.

The last round resumed one second into a background job. One reverse step
took 12.44 ms to entry readiness and 13.53 ms from the action to the worker
reporting cancellation. This measures cancellation handling, not OS process
exit. After another quiet period both providers produced results on 48/48.
A separate read-only trial took 4.39 s for 32 cached JPEGs from one archive,
producing 64 records. Neither trial evaluates prediction quality.

A local test provider on 96 previews took 11.06 s and 2,146 MiB peak footprint.
Its CPU variant took 10.41 s and 610 MiB peak footprint with identical above-
threshold label sets (0.5) in all 192 records. Measurements use time -l and
include startup. Resident size including mapped data reached 2.12 GiB in
the CPU trial. One child and a 32-preview batch bound overlap and amortize
startup. The two pending queues use the same bound. Four quiet seconds is
a conservative scheduling choice to avoid starting during normal rapid
steps. The worker also waits for idle image cache, thumbnail jobs and writes.

### Completing a set after departure

On M4 Max, `--passive-bench` with `--two-only` used the same 48 full-sized
local images (374 MiB), a new disk cache, and a grid request restricted to
two visible files. After exactly two JPEGs were committed the request was
removed. At 13.56 s after removal the cache had 48 previews and the catalog
had scores for 48 distinct files, including the four-second quiet period.
The test measures coverage on a local copy. It does not establish the same
throughput for a network share, a ZIP or an Intel Mac.

PassiveLibraryTests holds the first background read while the viewer becomes
busy. Cancellation occurred before the hold was released. After idle the
worker completed all five files with one concurrent read at most. A missing
preview for an unclassified file uses the ordinary generator at background
cover priority. A completed classification survives thumbnail eviction.

## Genre filters and count filters

On M4 Max during a background catalog import, the debug web bench returned to
the collections page in 38 ms on its third pass. WebKit reported a hidden page
and suspended animation frames. In that state the bench checks a direct scroll
to 6,000 px and skips the frame timing measurement. It waits up to four seconds
for the tooltip image to decode before checking the selected frame and subset.
The scroll, preview, frame selection and subset checks passed. A visible window
is required for the frame interval distribution.

## Set timeline and frame strip

The M4 Max debug web bench used a live catalog of 966 sets during background
classification. First image took 493 ms wall time. Three returns to the home
page took 53, 52 and 33 ms. WebKit reported the window hidden, so this run
has no frame pacing measurement. The strip showed nine neighboring images
and opened the fourth frame after a range input. A 985-frame map at 577 px
track width exposed a one-frame hover/click mismatch because WebKit supplied
fractional pointer coordinates and integer mouse coordinates. Both now land
on frame 591 at 60%, and the subset action returns the 369 matching frames.

Run `node Web/Collections/timeline.test.mjs` for exact hit selection, gap
rendering, score appearance and count aggregation. Use `--collection-web-bench`
for navigation and `LibraryCollectionTests` for frame order and duplicate scores.

## Photo and set labels

On the local Apple Silicon Mac, debug `--library-bench --history-only` opened the
popover three times in a 940 × 640 window with a four-image fixture. Main-thread
CPU through presentation was 44.5, 24.3 and 20.9 ms, excluding asynchronous
catalog reads. Each round waited for the previous popover to close. The bench
also checked that selecting the second image on disk opened frame 2 on the map.
Intel timing remains unmeasured.

The Cast and Genres fixture added a portrait label and a genre with a gap
in the four-photo sequence. On the same debug setup, label presentation took
25.2, 16.9 and 20.3 ms of main-thread CPU. Pinning took 1.2 ms before async
reads. The test followed the viewer from the second to the untagged third image,
checked a decoded Cast thumbnail, switched the genre from one set to three
photos, opened the last match at frame four and returned to Photos mode.
The directory and photo grids use pages of 48, half the web host's 96-entry
pending limit, leaving headroom during page switches.

## Draggable labels and grid Info

On the local Apple Silicon Mac, debug `--library-bench --history-only` reproduced one
empty list between two tagged photos before the change and zero afterwards.
The retained panel kept its dragged frame and cleared its rows on an untagged
photo. The bench sends AppKit mouse events through the window to the heading
in both presentations. It also checks that the embedded card collapses for
an untagged photo and drops its content when Info closes.

In the 940 × 640 fixture, main-thread CPU for mounting the floating view was
0.51, 0.31 and 0.73 ms. Pinning took 1.11 ms. These exclude deferred layout
and catalog reads. Grid Info through synchronous layout took 56.81, 4.34 and
5.06 ms. The first open slightly exceeds the 50 ms control target. Intel
timings remain unmeasured.

## Web filters and Web Images

On the local Apple Silicon Mac, debug `--library-bench --history-only` clicked
Sets, Episodes and Photos in the same retained WKWebView. Four files with
matches on 1, 2 and 4 produced one set, two episodes and three photo cards.
Main-thread CPU (ms) from each click through the DOM count check was

| Round | Sets | Episodes | Photos |
| --- | ---: | ---: | ---: |
| First | 6.16 | 6.74 | 6.13 |
| Second | 5.59 | 7.42 | 7.11 |
| Third | 6.31 | 5.59 | 5.18 |

A second WebKit fixture appended two synthetic Web Images rows, selected
portrait orientation and opened the second original at filtered position one.
Main-thread CPU was 0.18, 0.13 and 0.15 ms. The measurement excludes WebKit
child processes, network activity and image downloads. Intel remains untested.

## Genres and objects

On the same Apple Silicon Mac a read-only SQLite replay on a local catalog
snapshot with 883 label keys measured the directory query without thumbnail
I/O or WebKit. Ranking per file and adding object aggregates took 3.94 s.
Using the covering label index for counts and top candidates, then counting
distinct files for each object family took 0.28 and 0.29 s. The original
ranking query without object aggregates took 2.78 s. Scoped filters continue
to evaluate the eligible files first. The replay excludes mount resolution
and offline totals.

The debug library bench selects a genre and a two-object count, verifies
one result, then restores Any count and verifies three results with both
conditions retained. A separate read-only replay found identical distinct
file counts in the directory, topic and scoped projection across all 18
object families in the snapshot.

## Studio results and collection filmstrip

The debug library bench on Apple Silicon uses a retained WKWebView with
three studios and 350 matches. At a 640-point tile setting the first three
photo tiles come from different studios. The check changes date order,
selects a studio, advances one studio and jumps to page two. Returning to
the topic restores the last 12 matches and all three controls.

An ordered playlist fixture uses three folders with no active listing,
two indexed previews and one missing thumbnail. The original strip failed
to populate all visible cells within four seconds. With the selected viewer
visible, all three cells filled and stayed ready on stepping to the last
image. The fixture uses local JPEGs. Remote share latency and Intel
performance were not measured.
