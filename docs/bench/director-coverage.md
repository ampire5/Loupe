# Director coverage replay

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
