# Director coverage replay

## Directed shot search

Replay seven local sets (231 leads) on an Apple M4 Max, Debug, projected
6144 × 3456, depth 100, creativity 75, standard timing, no preference
examples. Use LOUPE_STUDY_ONLY=1 and LOUPE_FEATURE_REPLAY=1. Point
LOUPE_FILL_PREVIEWS at the local thumbnail database for read-only in-memory
completion. Grids and masks were available for 230 leads after completion.
Use LOUPE_LEGACY_EDIT=1 for the control and unset it for search. Run each
with LOUPE_WOW_AUDIT unset and again with it set to 1. Compare the same
cached inputs in both arms. This tests the previous decision path in the
same executable. It does not benchmark decoder throughput or display FPS.

| Mode | Profile | Steps before → after | Unique crops | Repeated panels | Mean ms per set |
| --- | --- | --- | --- | --- | --- |
| Sequence | Normal | 1960 → 1962 | 1901 → 1885 | 833 → 789 | 474 → 625 |
| Sequence | Wow | 1989 → 1987 | 1907 → 1845 | 844 → 732 | 492 → 655 |
| Story | Normal | 1259 → 1261 | 1305 → 1317 | 223 → 213 | 207 → 299 |
| Story | Wow | 1264 → 1249 | 1273 → 1258 | 234 → 195 | 221 → 311 |

PLAN_TIME is elapsed planning time over all anchors in each set, averaged
across sets in a single pass. SEARCH reports Story and Wow flags, draft
length, offered alternatives, selections and full-screen promotions before
downstream editing. With eight paths, twelve positions and eight recent
stops, Sequence chose 182 alternatives in Normal and 537 in Wow. Story
chose 165 and 344 respectively. SHOT adds nominal milliseconds, the manual
skip flag, spotlight, episode role and layout to VIEW. No neighboring
pages had identical rounded geometry in either arm. Repeated panels
include intentional holds. Inspect per-set regressions separately.

Use a local read-only catalog with a fixed folder order and profile. Set
`LOUPE_REPLAY_CATALOG`, `LOUPE_REPLAY_FOLDERS` (comma-separated numeric IDs),
`LOUPE_REPLAY_PROFILE`, and `LOUPE_REPLAY_PREFERENCES` (preferences domain).
Set `LOUPE_REPLAY_PITCH` to the display pixel pitch in mm for consistent quality
limits. Keep all logs outside the repository. Run the first line before
and after a change, saving the first run as before.log.

```sh
scripts/director-replay.sh > "$HOME/Codex/after.log"
python3 scripts/director-regression.py "$HOME/Codex/after.log" \
  --baseline "$HOME/Codex/before.log" --per-set --changes "$HOME/Codex/changes.csv"
```

ContextReplayTests runs Story and Sequence (window) separately. The first
pass varies depth, the second varies Solo. DirectorCoverage checks that
every source gets a lead and crops are finite and visible. VIEW records
use one-based source and step numbers, with slot and visible crop x, y,
width, height in thousandths. The CSV compares layout and geometry per
lead, ignoring renumbering. Use a new output filename for each comparison.

- Unique counts distinct crops per source at a 75% overlap threshold.
  Multi counts sources with two or more such views.
- Returns counts new crops after at least one intervening step without
  that source. A cut is an explicit editorial transition.
- Repeats counts cells with over 80% slot overlap and similar framing
  (87% threshold) in five steps. REPEATS splits overview and detail
  cells and counts adjacent details separately. A held comparison anchor
  can legitimately repeat. Inspect its partners in VIEW before editing.
- Joint counts cells aimed at a localized group. Check losses alongside
  Solo results and changes in per-photo coverage.

For the 231-source reference run at 6144 × 3456, distinct views at depth
40 / 70 / 85 / 100 were 401 / 940 / 1133 / 1159 in Story and
627 / 1273 / 1589 / 1612 in Sequence. The five-page history and bounded
alternative scales were evaluated against this replay. At depth 100
same-position repeats changed from 257 to 208 and 716 to 699 respectively.
The comparison is profile-dependent. These counts estimate static layout
using consistent standard slots across runs. They exclude live camera
motion, final mirroring and fresh decoder readings. They do not establish
visual quality or guarantee monotonically increasing coverage for each source.

## Phrase acceptance

Use the settled edit from before phrase planning as the reference. With
the same catalog and profile, compare both passes together.

```sh
python3 scripts/director-regression.py "$HOME/Codex/after.log" \
  --baseline "$HOME/Codex/before.log" --check-phrases
```

The combined reference fixture must exercise all nine techniques. This
condition applies to the audit only. Individual folders need no effect quota.
The check compares every VIEW and DEPTH record and all four Solo policies.
SOLO_MOTION records changes that affect only transitions. PHRASE records
stage, length, held views and callback gap. ATTENTION records the sum of
area-weighted nominal seconds, held appearances and returns. A return in
ATTENTION requires an absence, while DEPTH also requires a distinct crop.
A persistent source showing a new detail can gain coverage without a return.
In the default reading budget a pair of equal cells held for four seconds
costs two screen seconds per source. Two cells of the same source share the
four seconds. This estimate excludes user pauses and transition timing.

The replay samples five phases of each edge, checks finite crops, checks
the eight-tile limit and probes a 7 × 5 grid for holes. PhraseTests covers
equal-width chains, horizontal and vertical strips, cooldown and opt-out.
MontageRendererTests checks topmost pixel ownership with synthetic textures.
These are geometry and rendering checks, not a frame-rate benchmark.

The reference replay used 7 folders and 231 photos. Across 56 depth runs
all 8,568 settled steps matched the pre-phrase trace, including the
quantized geometry. All 56 Solo rows matched after separating changes to
transitions. There were 1,431 phrase starts and 1,449 edges. At depth 100,
Story had 149 starts and Sequence had 368. Of 89 rolls at that depth, 9
used a film strip. A matching source and crop in another slot can move
without creating a new view. The equal-window shift tests exercise this
case explicitly at two, three and four columns. The catalog can also supply
an entirely new row, which rolls in over several increments.

## Screen share and motion replay

After accounting for nominal cell area in partner selection, the same
231-photo replay has 8,645 settled steps across 56 depth rows. At depth
100, Story has 144 starts in 1,169 steps and Sequence has 339 in 1,698.
Promotions fell from 28 to 8 and from 111 to 12 respectively. Full-row
rolls and cascades now incur 14 points of fatigue per remaining step of
the ten-step recency window, up from 9. Compared with the overlap and
area changes alone, this last adjustment removed only one Sequence start.
Of 123 rolls, ten used a film layout. The style weights are preferences,
not guarantees of a specific mix. Check chapter resets when reviewing
similar effects close together.

To exercise PhraseMotionBench, use ContextReplayTests.compositions with
LOUPE_MOTION_ROOTS pointing at a private JSON array of local directories in
replay order. The default opens a floating window with the source images.
LOUPE_MOTION_OFFSCREEN=1 instead measures GPU commands and emits anonymous
POSE geometry plus aggregate changes on a 64 × 36 grid. LOUPE_MOTION_PICK
accepts comma-separated set-mode-step keys. LOUPE_MOTION_ROUNDS defaults
to two passes, one forward and one backward. Use an awake display for
presentation timestamps. The bench projects planned visits to the cell
aspect ratio and preloads each pair separately. It excludes normal viewer
prefetch, interactive overrides and colour grading.

On an M4 Max at 60 Hz, a 1536 × 864 point test window presented 6144 ×
3456 Metal drawables. Across 20 selected edges covering nine techniques
in both directions, 1,398 presentation intervals averaged 53.77 fps.
Median and p95 intervals were 16.67 and 33.33 ms, with 112 intervals over
25 ms and a worst gap of 133.33 ms. Median time to first presentation was
107 ms excluding source preparation. On a separate offscreen run, 1,806
GPU samples had median 3.70 ms and p95 6.04 ms. All 40 start samples
matched their preceding page on the sparse green-channel grid after
preserving single-image margins. These measurements precede the final
fatigue adjustment, which changes selection only. They do not establish
full-screen playback performance.

## Fullscreen replay and readiness

On M4 Max, use LOUPE_MOTION_FULLSCREEN=1 with the above motion replay on
the native 6144 × 3456 display at 60 Hz. The test checks the screen frame
and backing size, then times confirmed visible presentations of the moving
composition. HOLD reports the interval from the last confirmed stationary
submission to first movement. MOTION includes startup latency measured
from the request to that movement. No intervals within the moving sequence
are trimmed. Decoding and the 550 ms test setup precede each pair.

| 40 passes across seven folders | FPS | Intervals over 25 ms | Median startup ms |
|---|---:|---:|---:|
| Initial fullscreen | 59.15 | 23 / 1600 | 48 |
| One stationary submission | 59.55 | 13 / 1713 | 71.5 |
| Two stationary submissions | 58.74 | 35 / 1677 | 105 |
| Presentation receipt and direct fragment path | 59.97 | 1 / 1740 | 102 |

The baseline sample found 1306 of 1333 render-thread samples in the run
loop waiting for messages. Twenty-two of 23 late intervals were the first
pair of presentations. Neither overriding frame latency nor skipping the
first callback reliably cleared that gap. The selected approach waits for
a receipt from the previous composition on this flight, with a four-tick
ceiling to bound startup when the compositor discards a drawable. At 6K,
the median of per-transition GPU medians fell from 10.36 to 7.25 ms.
The remaining 33.33 ms gap occurred inside a reverse film roll. The
compared edits may select different edges as direction and catalog change.

A separate debug app replay uses --photo-transition-bench --context-fullscreen
with local photos. The viewer enters native macOS fullscreen and checks the
6144 × 3456 viewport. READY records five stops per mode. CELL records panel
index, projected long edge capped at source size, retained edge and native
insert flag. Across seven nine-file subsets, 70 stops supplied 126 cells.
124 met or exceeded the projection, two requested 8193 and retained the
8192 decode ceiling. None used a thumbnail in place of a cell. This check
uses the actual viewer loader, unlike the preloaded timing test. It does
not cover every possible layout, custom crop or cache pressure scenario.

Eight more passes of the affected film edge recorded 543 intervals and
one 33.33 ms interval on forward playback. All four reverse passes were
clean. Combined with the receipt run, 2,281 of 2,283 intervals took one
refresh. The two gaps were at different positions in the movement. These
are measurements on the test system, not a guarantee for uncached media.

With motion memory active, the depth-100 replay uses exactly the same
accepted pages for the before/after comparison. RHYTHM counts phrase starts,
then cascades and non-film rolls. Story went from 146 to 142 starts and
from 43 to 39 strong movements over 1,169 steps. Sequence went from 332
to 283 starts and from 163 to 133 strong movements over 1,698 steps.
The replay verifies equality with the result after the window join. An
earlier pass inside each five-anchor block failed that check in six folders.
The final join now precedes annotation, keeping all 8,648 VIEW rows equal
to the pre-join-change trace across four depths in both modes.

## Camera and roll timing

CAMERA reports the folder, mode, depth and page count, then the counts of
establishing holds, detail holds, joined approaches, joined withdrawals,
cross-photo pushes, sustained details, pullbacks and resting views. The
last value counts non-rest cross-photo routes that resolve from a fitted
source with the catalog guard in Explore. Joined moves use the last live
submission and therefore have no simulated starting texture in this test.

Seven folders with 231 sources at 6144 × 3456 yielded these counts with
the local profile. Each row combines both modes. The replay covered all
nine phrase kinds and 318 rolling edges in 8,437 pages. Stage counts and
candidate zooms are planning measurements. Real playback can reject a
move on fresh quality evidence or a change of geometry.

| Depth | Pages | Joined in | Joined out | Cross-photo routes | Resolved |
| --- | ---: | ---: | ---: | ---: | ---: |
| 40 | 947 | 0 | 0 | 4 | 3 |
| 70 | 1,911 | 6 | 0 | 10 | 10 |
| 85 | 2,627 | 17 | 3 | 73 | 73 |
| 100 | 2,952 | 112 | 33 | 41 | 41 |

At depth 100 the reference had 91 joined approaches in Story and 21 in
Sequence. The longer sequence of push, sustained detail and pull was
exercised by the synthetic shared-action test only. The catalog most
often supplied two related shots before a change of layout. Static
repeats still include held comparison cells. Changes to the catalog
or profile make older totals unsuitable for a controlled comparison.

PhraseTests checks the intermediate stops on a full row and a film.
Each intermediate hold gets twice the movement time, typically 0.84 s
for a 0.42 s shift before speed, dwell and playback budget limits. The
test also checks that the outgoing cells retain their share of screen
seconds during the pause. A one-cell shift keeps its existing page budget.

### Semantic episodes

The seven-set replay (231 photos, both modes, 8,437 planned stops) counted
each episode once at its opening. EPISODES reports hundredths of a second.

| Depth | Episodes | Median seconds |
| --- | ---: | ---: |
| 40 | 117 | 20.10 |
| 70 | 199 | 23.00 |
| 85 | 242 | 24.66 |
| 100 | 227 | 26.21 |

At depth 100, Story grouped 851 of 1,173 stops in 133 episodes. Sequence
grouped 773 of 1,779 in 94. In the 23-photo JXL set only 16 of 107 and
22 of 160 stops qualified respectively. These are nominal reading times
including peak holds, independent of stalls and user speed. The planner
leaves gaps where the visible subjects or actions change.

CONTINUITY reports returns, calm, flowing and brisk episode counts,
match cuts and the subset with a gesture cue. Across the eight edits
per set, 52 of 785 episodes returned to a theme after an intervening
episode. There were 397 calm, 11 flowing and 377 brisk episodes.
Of 16 matching cuts, one used pose evidence. Only 27 of 231 sources
had pose data. Synthetic cases exercise a reversed head direction, a
large projected displacement, changed and unchanged returning subjects,
forward and reverse forecasts, timing conservation and reading floors.

### Deferred navigation and large JPEG XL sources

On an M4 Max (14 physical cores, 36 GiB) the debug photo transition
bench used a 6144 × 3456 offscreen viewport and a 23-file network
playlist of approximately 145 MP per source. Use --context-audit and
--director-steps. The bench calls step 60 ms after readiness, checking
submitted crops, not key dispatch or display presentation. The separate
--director-burst check issues +1,+1,+1,-1,+1 during Story indexing and
requires step four. The test playlist uses the bench profile so its
layouts differ from the catalog replay above.

| Sequence run | Ready states before a 12 s timeout | First 35 states p95, ms |
| --- | ---: | ---: |
| Ordinary viewer cache | 35 | 2728 |
| Compressed data during panel playback, per-job autorelease pool | 62 | 1142 |

A process sample during the baseline stall showed ImageIO thumbnail
creation alongside a separate full JXL decode in ImageCache. Removing
only neighbour decodes still timed out after 38 states. With the hidden
viewer's decode suppressed, no successive submitted states in 62 had
the same source numbers and geometry. The 63rd was waiting for two
panel refinements. Serialising them still timed out at that step, so
the existing worker limit remains. A single run per variant cannot
separate cache warmth, system pressure and network latency. These results predate the following foreground activity change.

### Foreground JPEG XL work

A new offscreen baseline timed out after 65 Sequence states. A sample
around the slowdown showed three simultaneous SequenceLab ImageIO
thumbnail calls even though the final state awaited a single refinement.
Cancelling a Swift task does not interrupt a running ImageIO call.
One shared JXL slot across speculative and visible jobs timed out after
59 states. Keeping the bench active for its entire run allowed both
modes to finish. This is consistent with scheduling effects on a hidden
window. It does not establish the cause of every interactive delay.

The first implementation held a user-initiated activity allowing idle sleep only
during foreground JXL reads and decodes. Manual speculative batches
including JXL wait 180 ms (the preparation notice threshold) so the
60 ms rapid scan can skip work. Automatic play starts warming immediately.
The final bench has no benchmark-wide activity and retains the original
12 second deadline and panel quality gate. Two complete runs follow.
Times include initial opening. The later run includes the final changes
to subject matching and rhythm.

| Run | Mode | Ready states | Median ms | p95 ms | Maximum ms |
| --- | --- | ---: | ---: | ---: | ---: |
| 1 | Sequence | 69 | 2 | 1006 | 2981 |
| 1 | Story | 37 | 1958 | 3183 | 3611 |
| 2 | Sequence | 69 | 2 | 989 | 2853 |
| 2 | Story | 37 | 1941 | 2663 | 2799 |

No adjacent source and geometry signatures were identical in either
mode. In run 2 the slowest Sequence step after opening took 1002 ms.
The burst check reached step 4 during indexing and step 7 after three
more rapid inputs during staging. These measurements cover readiness,
not end-to-end fullscreen input or smoothness.

### Paced JPEG XL navigation

On the same M4 Max and 23-file network set, run the Debug photo transition
bench with `--context-audit --director-steps --context-paced`,
`LOUPE_STEP_MS=2400` and `LOUPE_STEP_COUNT=12`. Each mode measures the
first submission followed by eleven discrete steps, timed from input to
readiness. The offscreen viewport is 6144 × 3456. The bench sets the cache
to 5 GiB, 40 compressed files and 20 previews. A four-second process sample
at 5 ms intervals and a separate six-second Story sample showed ImageIO
thumbnail creation in AppleJPEGXL. Logs showed identical requests crossing
multiple cuts and restarting before the result was used.

| Story variant | Median ms | Maximum ms | Steps over 180 ms |
| --- | ---: | ---: | ---: |
| Original | 1076 | 1959 | 7 |
| Activity only for imminent JPEG XL | 16 | 3943 | 3 |
| Reuse only | 2945 | 6681 | 7 |
| One shared decode with activity | 5 | 787 | 1 |
| Plus reverse mip and retained-level accounting | 5 | 9 | 0 |

Each row represents a single run excluding the initial opening. Builds
overlapped some intermediate trials, so those timings are diagnostic.
Reusing slow background work without protecting it from throttling can
make navigation worse. The shared task uses the existing utility pool,
holds an activity only for its JPEG XL preparation and allows idle sleep.
The remaining 787 ms miss required 5031 pixels after warming 4796. Under
pressure, release one mip of a reverse-only panel before reducing the
imminent cut. Retain visible cells at their required resolution. Count
retained levels when forecasting because weak backing can disappear.

The final Sequence median was 3 ms and the maximum 10 ms, compared with
3 ms and 7 ms originally. First submission cost 2912 ms in Sequence and
1175 ms in Story, compared with 3102 ms and 1327 ms. Peak process footprint
sampled at readiness was 5148 MiB compared with 5262 MiB. All 24 submitted
panel and source tuples matched the original run at the logged precision.
The separate burst check reached steps four and seven. These measurements
exclude physical input, on-screen rendering and refresh rate.

At 1500 ms per stop the same 24 layouts gave Sequence 2 ms median and
245 ms maximum, Story 1 ms median and 7 ms maximum. The first three-panel
cut needed two serial JPEG XL jobs (839 and 750 ms) after the 180 ms
debounce. The second decode completed during staging. Initial opens took
3184 and 1015 ms respectively. Peak sampled process footprint was 5591 MiB.

#### Deferred enlargement of compact cells

Same machine, network set, cache and 6144 × 3456 Debug bench. Each row
combines the two modes for memory, sampled at each of 24 submissions.
Navigation medians and maxima exclude the opening of each mode.

| Interval ms | Forecast | Sequence median / max ms | Story median / max ms | Mean / peak MiB |
| --- | --- | ---: | ---: | ---: |
| 2400 | Episode | 3 / 10 | 5 / 9 | 4581 / 5148 |
| 2400 | Compact deferral | 5 / 12 | 5 / 17 | 4566 / 5201 |
| 1500 | Episode | 2 / 245 | 1 / 7 | 4657 / 5591 |
| 1500 | Compact deferral | 8 / 132 | 1 / 19 | 4611 / 5417 |

Each replay matched all 24 baseline source and geometry tuples. Each
submitted texture covered its projected long edge in both runs (44/44
per interval). The smallest demand was 2458 pixels. The unit test
`compactCellsUseTheFullProjectedResolution` covers the sub-1920 target
and rounding up fractional pixel demand. These checks measure submission,
not moving frames or perceived sharpness. The first three-panel cut
warmed one supporting source at 2753 instead of 6882 for a 2516-pixel
projection, then requested 6144 for its upcoming close-up. A second
decode can offset savings. The CPU sample still shows AppleJPEGXL.
Single runs show no consistent reduction in peak process memory.

#### Fast navigation and concurrent preparation

Same M4 Max (14 physical cores), 6K offscreen Debug harness and settings.
Wait 700 ms after each ready submission before advancing. Use 12 stops
in each mode for six network JPEG sets (3840 to 14000 pixels on the long
edge) and 16 for the network JPEG XL set. Timings exclude each opening.
P95 uses nearest rank. The user-visible transition runs separately.
The four-second sample during a baseline JPEG repeat showed ImageIO
thumbnail generation, AppleJPEG hardware decode, resampling and vImage
colour conversion. The forecast loop awaited each source in turn despite
two available utility slots in the existing three-slot pool.

Use both slots for two near sources only when both projected textures
fit and no visible refinement is pending. Reuse useful JPEG and JPEG XL
jobs across steps. Retain a foreground slot. This measures the combined
effect of admission and reuse on JPEG. Single runs include variable
network and cache conditions.

| JPEG, 66 steps per row | Median ms | P95 ms | Max ms | >180 ms | >500 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Sequence, serial | 1.5 | 934 | 1462 | 14 | 8 |
| Sequence, concurrent | 3 | 687 | 1101 | 17 | 8 |
| Story, serial | 674 | 1510 | 7182 | 39 | 38 |
| Story, concurrent | 2 | 956 | 1234 | 18 | 12 |

JPEG total wait fell from 60.46 to 22.16 seconds. The slowest baseline
set also reached 6108 ms on a separate repeat. Its concurrent Story
maximum was 938 ms. Across all six sets peak sampled process footprint
rose from 8865 to 10218 MiB and mean from 6024 to 6416 MiB. All 144
submission tuples matched and all 268 submitted cells covered their
projected edge. Counts include the twelve opening submissions.

JPEG XL results include 15 transitions per mode. With two slots alone
the 700 ms run still had ten waits over 180 ms. Restarting a smaller
decode on every upward forecast revision raised that to twelve. The
final policy skips the 180 ms scan delay on consecutive steps spaced
180–1500 ms apart and rechecks the actual decoded dimensions before
scheduling a larger texture. This reduced the 700 ms count to seven,
but the one-second run had two stalls over 3 seconds when a speculative
texture fell short of a 6144-pixel cut. Defer undersized speculative
requests unless the next cut needs them. The final 700 ms run admitted
six pairs. The
shared pool limits jobs, not threads internal to the system decoder.

| JPEG XL at 700 ms | Median ms | P95 ms | Max ms | >180 ms | >500 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Serial | 5.5 | 807 | 1139 | 14 | 3 |
| Concurrent with cadence and reuse | 2.5 | 684 | 839 | 7 | 2 |
| Plus deferred undersized forecasts | 7.5 | 636 | 721 | 11 | 6 |

All 32 JPEG XL tuples matched and all 59 cell checks passed. Sequence
maximum fell from 1139 to 320 ms. Story maximum fell from 807 to 721 ms
but its median rose from 5 to 343 ms. Total JPEG XL wait went from
5.41 to 5.64 seconds.
Peak sampled process footprint rose from 4770 to 5148 MiB. Across seven
sets, waits over 500 ms fell from 49 to 26 in 162 steps. The bench waits
for readiness before starting each dwell and does not simulate a fixed
rate stream of input during stalls.

At 1000 ms dwell the original JPEG XL build took 0.94 seconds total
across 30 steps and 8.40 seconds on a repeat after the final run.
The final build took 3.43 seconds (Sequence maximum 10 ms, Story
maximum 924 ms). Baseline maxima were 622 and 3140 ms. The spread
precludes a reliable speedup claim at that cadence.

### Wow priority

Set LOUPE_WOW_AUDIT=1 for the catalog replay to override only the
selection priority. WOW rows contain set index, mode, depth, total stops,
featured stops, featured episode peaks, featured approaches and the sum
of featured holds in hundredths of a second. The latter includes the
episode's existing minimum-duration allowance.

| Seven sets, four depths, both modes | Saved priority | Wow |
| --- | ---: | ---: |
| Planned stops | 8,437 | 8,498 |
| Episodes | 785 | 801 |
| Lead appearances counted once per edit | 1,848 | 1,848 |
| Distinct visible crops per source summed across edits | 9,184 | 9,058 |
| Adjacent repeated detail cells | 499 | 512 |
| Identical consecutive full layouts and crops | 0 | 0 |
| Promotions | 32 | 40 |
| Match cuts | 16 | 20 |

The full layout comparison uses the ordered source, slot and crop tuples
from VIEW rounded to thousandths, within each set, depth and mode.
A comparison can hold one cell while changing the others. Wow featured
215 of 3,293 Story stops and 145 of 5,205 Sequence stops. Of the 360
featured views, 240 were episode peaks. At depth 100, an initial pass
featured 97 of 2,980 stops. Giving well-framed full-screen subjects
more weight and reserving peak time during planning raised this to 155.
These are plan measurements. The replay does not assess aesthetic appeal
or real-time playback.
