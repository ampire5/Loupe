# Viewing context in Zoom Lab

Design proposal for the next experiments. The [architecture map](architecture.md#context-editor)
describes the running prototype. This proposal keeps the open grid as its only source.
Continuous travel across sets, folder entry and Collections entry are separate decisions.

## What the user controls

Context decides which photos the director may use and what a navigation gesture moves.
The user owns the pace. Opening a context never starts a clock. A long pause in the
middle of a cut is a valid viewing position.

| Toolbar position | Cursor | Material | What survives a reversal |
| --- | --- | --- | --- |
| Single | Current grid item | One photo, including multiple crops | Reverse the current composition sequence before leaving the photo |
| Window | Grid anchor and fractional travel toward an adjacent anchor | A configurable neighborhood in grid order | The same shots exchange the same roles in reverse |
| Compilation | Time in a frozen edit | Selected chapters from the open grid | The same images, crops, seams and opacity at the same time |

## Controls in Zoom Lab

The toolbar chooses the context and detail level. The Collage page also
sets Window size. Width and detail persist across launches. The viewer
opens in Single.

| Window size | Neighbors on each side in the middle of the set | Regular steps in Balanced, Detailed and Study |
| --- | --- | --- |
| 3 | 1 | Up to 1 |
| 5 | 2 | Up to 2 |
| 7 (initial default) | 3 | Up to 2 |
| 11 | 5 | Up to 2 |
| Adaptive | 1–5 | Up to 2 |

Adaptive narrows to three or five near changes in action or subject mix.
It expands to eleven for stable subjects or near-identical framing and
uses seven when evidence is weak. Saved fixed widths stay fixed.

Quick takes one step per anchor. Balanced skips duplicate combinations.
Detailed adds inspection steps spread across groups of two or three anchors.
Study spends extra steps on the current photo and one partner when distinct
details survive projection. Auto keeps an already tight photograph intact
in a bridge and gives it a separate stop above Quick, even in a window of
three. On the dedicated stop a near-frame detection with more precise
interior targets can admit a width-filling crop that retains those targets. Count a screen once per source, regardless of how many crops it shows.

In Single with static Smart Zoom Auto, Quick shows the complete photograph.
Balanced permits up to two supporting details. Detailed and Study allow up
to three and six compositions respectively. The number depends on available
resolution, meaningful targets and how much the crops overlap. If a paired
region blocks every supporting crop, Auto first tries shifting the frame
without changing magnification. It can then try one additional doubling
within the pixel budget. Both passes retain the face and pair guards.
An intact photograph remains the fallback.

### Scene changes and matched views in Window

Quick and windows of three use regular steps. From five onward, the
director looks for a new action on two consecutive photos. Without an
action label, a localized subject must be present twice after two analyzed
photos without that subject. The first hint occupies a supporting cell on
the exit. The arrival gives the full photograph the lead. Auto keeps the
previous photograph alongside it. Standalone close shots keep their own
bridge. The debug readout labels these cuts Next and New scene.

Between changes, Detailed can show one matched series and Study up to two
with distinct subjects. The director compares the shift in center and size
across consecutive photos, selects a local peak and projects each subject
into its own equal-width column. The strip respects a two-cell limit and
skips fixed layouts above three. A tag without a location cannot anchor
a crop. Reverse navigation derives the same choices from the same window.

### Scale and rhythm in Window

Detailed and Study keep the selected detail targets in Auto. When both
supporting views project at nearly the same magnification relative to fit,
the director tries a medium view for one. The smaller subject and a detail
of the lead get priority for close framing. A wider opening follows a
dense accent or scene cue. Longer inspection runs can start wider and
tighten toward the exit. Returning through a run reuses the planned
ceilings. Manual framing still takes precedence.

### Series layouts in Auto

Each group of five grid positions can host one dense composition. A run
of four related views permits a lead with three supporting cells. Seven
in reach adds a five-view strip, centered lead or film layout. Detailed
and Study can compare two subjects across three photographs in aligned
rows, then return to a quiet overview. Eleven in reach allows an occasional
two-by-four recap when eight views share a moving subject. Scene changes
take priority. An inset can introduce a new subject in free space and a
diagonal or soft division can mark the arrival. Fixed counts stay in force.

**Window size is editorial reach.** With seven photos in reach and one panel, the
director can choose a more compatible exit crop for the current photo. With seven
in reach and three panels, the best answer can still be a single frame in Auto.
A locked still layout retains its geometry. Several panels may use different crops
of one source. Skip an automatic insert when it adds no information.

For Window, keep the anchor visible and dominant at rest. Advance by one composition
per discrete step. Exhaust the useful variations at this anchor before moving
to the next grid item, including near duplicates. Clamp the candidate range
at either end and fill from the other side when available. A preview from ahead
does not count as a visit. Reverse direction without changing the chosen edit.
Fast travel can skip intermediate presentations. Never queue animations to catch up.

For Compilation, shorten or lengthen *travel through the edit* by assigning a
duration to each shot. A held shot gives the viewer more room for fine control.
A fast wheel sweep crosses several shots. Fine input can stop inside a handoff.
Show chapter marks on a time-proportional progress line. Offer previous/next
shot and chapter actions to keyboard and assistive input. Try soft detents at
chapter boundaries only after testing free scrubbing. Respect Reduce Motion.

### Switching without losing the viewer

- Single ↔ Window preserves the committed grid item and its manual transform.
  Keep window size per tab. Re-entering a mode should feel like resuming it.
- On first entry to Compilation, open at the current photo if included, otherwise
  at the first chapter. Save the grid anchor independently. Resume the last time
  when the same edit returns. Returning to the grid restores its saved anchor.
- Offer **Go to this photo** for an explicit jump from any panel. During a handoff
  the selected panel supplies the identity. Keep ordinary file commands bound to
  an unambiguous visible source and disable ambiguous destructive actions.
- Changing the theme creates a new edit. Changing a seam, camera preference or
  panel ceiling preserves the chosen sequence. A new layout changes placement.
  A new take changes the edit. Keep those commands distinct.
- Pin a gesture to its owner until end or cancel. Cancel an unfinished Window
  step on a context switch. Discard momentum from the previous owner. Preserve
  existing zoom, pan, layout and Cinema gestures where they do not conflict.

## What makes a cut feel intentional

Plan the exit of A and the arrival of B together. Before deciding, consider the
next arrival at C. A beautiful A → B dissolve is a poor choice if it leaves no
usable way to reach C. Start with two portraits and one wider shot. Make that
sequence work before expanding the layout library.

Example with A, B and C in consecutive grid positions, a three-photo window
and an automatic two-panel ceiling:

1. A establishes the scene. B offers a different scale of the same subject.
   Keep A full until the viewer moves.
2. During A → B, reveal a detail from B beside A. Keep the subject in A clear
   of the moving seam. B grows from that same panel into the lead position.
3. At B, retire A once it stops adding information. Avoid reopening B with a
   second zoom that repeats what the handoff already showed.
4. C changes the scene. Let B resolve to a stable composition, then cut cleanly
   to C. A third split would weaken the change of scene.
5. Scrub back from C through B. The exact same B must be reachable from either
   side, even if new catalog analysis has since arrived.

Freeze one resting composition per anchor and one reversible transition per
adjacent pair. A transition must evaluate to those resting compositions at
its endpoints. Use the union of the two windows only while crossing the edge.
A shared photo keeps its layer identity as its crop and panel change. Resolve
ties deterministically from source identity, revision and take. A cache eviction
must not change the edit.

| Evidence | Preferred cut | Reason to reject it |
| --- | --- | --- |
| Same subject, compatible eye line, different scale | Match cut at a stable screen position | Weak correspondence or a protected crop |
| A detail in B explains A | Introduce B as an insert, then promote it | Repeated framing or insufficient resolution |
| Two independent viewpoints | Hold a diptych and replace one side at a time | Both panels compete for attention |
| A short progression with distinct poses | Build a strip, then resolve to one frame | Near duplicates or unreadable panels |
| Strong change of scene | Clean cut or brief dissolve on a resting frame | Dissolve produces double contours |
| Uncertain analysis | Fit and a simple cut | Never force a complex handoff |

Use hard constraints first: valid source revision, panel bounds, protected
subjects, readable projected size, explicit layout and transition settings.
Then compare compatible candidates by screen-space attention travel, change
of scale, directional continuity, new information and recent repetition.
A shared category alone cannot establish a person's identity. Confidence
in a label measures evidence, never narrative intensity.

## Building a compilation

Separate the user’s **theme** (what qualifies) from the **arc** (how it develops).
Use multi-label evidence, neighboring runs, visual similarity and camera cues.
Keep shot order inside a coherent run unless the selected arc explicitly changes
it. Collapse near duplicates only here. Prefer the strongest useful version,
while preserving a pair if the change between them is the point.

Start with three arcs using the same material:

- **Progression** establishes a situation, develops it in short series, reaches
  a peak, then leaves enough room to read the result. Reserve the ending before
  allocating the middle. Skip unsupported phases.
- **Alternation** introduces two motifs separately, trades matching shots, then
  brings them together in one composition if the evidence supports it.
- **Variations** returns to a recognizable composition after contrasting details.
  A return must add information. Finish on a changed view of the opening motif.

Use an ordered list of local rules for explicit stages. Allocate scarce shots to
their most specific stage before filling broad stages. Avoid consuming the only
ending in the introduction. Let the user inspect chapter counts and missing
phases before choosing a new take. With no useful labels, offer a chronological
visual edit and explain the lack of semantic matches.

## Implementation order and exit criteria

| Stage | Deliverable | Advance when |
| --- | --- | --- |
| 1. Navigation | Per-tab cursor, remembered window and compilation position, gesture routing, clear active source | Repeated switches, rapid reversals, grid ends and cancellation never move the wrong cursor. |
| 2. One cut | A → B → C with one or two panels and manually chosen correspondences in Zoom Lab | Both directions agree at endpoints and intermediate samples. The common photo stays recognizable. Compare against a plain cut. |
| 3. Native rendering | Carry per-panel source, revision, orientation and color through RenderPages and TileRenderer. Keep one-image fast path. | No blank lead, stale photo or duplicate transition under cold reads, resize or mixed orientations. Profile memory and frame time before adding panels. |
| 4. Window direction | Rank candidates over neighboring anchors with CinematicPath and MontageEdit. Reuse a bounded cache of planned edges. | In blind comparisons the chosen cuts improve readability over grid order with plain cuts. Increasing reach can improve a one-panel edit. |
| 5. Compilation | Freeze chapters, runs, durations and shot identities. Binary-search cumulative time. Preserve time through relayout. | Replaying any timestamp reproduces the same composition. Missing stages, overlapping labels and sparse analysis produce understandable results. |
| 6. Layout and polish | Add asymmetric triptych, strip and one-sided replacement where a sequence calls for them. Integrate tuning, shortcuts and accessibility. | Each new layout solves a demonstrated case. Explicit limits, reduced motion and manual framing remain usable. |
| 7. Source expansion | Define folder and collection snapshots, boundaries and resumption separately | Only after the same-set experience is stable and the launch behavior is agreed. |

### Engineering checkpoints

The Zoom Lab implementation uses the viewer's Metal render loop for up to
eight sources or crops. Window reads a bounded neighborhood. The director
chooses a sequence of targets using both adjacent edges. Story preserves playlist order within one folder. Themes filter the story.
Compilation groups multiple folders by motif or ordered themes in the current
playlist. Folder boundaries are a proxy for sets. A dedicated source picker
remains separate work. Quick and Balanced change timing. Detailed and Study
also add inspection beats when the analysis supports them.

In SmartZoom → Collage → Viewing context, Two panels changes a paused
pair immediately. Automatic follows the director. Grid, Diagonal, Rounded
overlay and Circle overlay are manual comparisons. A masked insert may
fall back to an ordinary split if the displayed crop adds no detail.
Window, Story and Compilation use the viewer transition by default.
A new viewer restores
the last explicitly selected mode on a local multi-file photo list,
paused and without a theme filter. Play Best Moments is temporary. Show shot details reports
the chosen edit. Continuous scrubbing stays under direct control.
Seam softness also
controls the inward feather of an inset, narrowing at detected subjects.
Set it to zero for a hard boundary.

Window size controls the candidate pool. Adaptive examines nearby changes
in action and subject continuity, independently of Detail. Either setting
rebuilds scripts for the current anchor and its neighbors. During ordinary
navigation each step uses the prepared script until it needs a new block.
Preview and arrival depend on evidence across adjacent frames. A confirmed
change needs two successive frames and a reach of at least five, outside
Quick. The five-anchor planning block limits dense accents. Its boundary
does not imply a scene ending.

Close-ups offers Follow profile, Balanced, Prefer close and Off. The last
choice removes extra inspections. Prefer close allows a prominent pair
after a single opening view and considers alternate regions in Detailed.
It keeps native resolution and projected duplicate checks. An explicit
preference leaves the chosen camera profile and window size unchanged.
SequenceLab checks the session cache for reusable textures and compressed
bytes. ImageIO navigation previews are capped at 1920 pixels. Visible panels
request sharper versions within the composition budget.

### Cache reuse and Swift concurrency

The [first measurements](bench/2026-12-22-montage.md#context-cache-audit)
cover warm reversals, partial replacement and bounded decode scheduling.
The checklist below remains open for end-to-end presentation, physical I/O,
cold storage and cancellation under sustained load.

1. **Trace one visit end to end.** Correlate input, plan, cache lookup,
   queue wait, file read, decode, GPU upload and actual presentation by
   visit, anonymous source ID, revision and requested resolution. Record
   why a hit was rejected, including orientation, profile, stamp and level.
   Separate the intentional refinement delay from time waiting for work.
   Use bounded debug counters and signposts without file paths.
2. **Audit reuse across owners.** Follow ViewerSession, ImageCache,
   ThumbnailStore, SequenceLab and TiledImage through a cold visit, warm
   revisit, reversal and mode switch. Count physical reads, bytes, decodes
   and uploads per revision. Check concurrent misses for the same source,
   repeated crops, promotion of prefetched work and eviction under pressure.
   Account for retained texture snapshots after cache eviction, counting
   shared allocations once. Compare requested limits with actual residency.
3. **Audit task lifetimes.** Map indexing, preview, refinement, prefetch
   and playback to owner, actor, priority, cancellation site and publication
   guard. Use Instruments Swift Concurrency and Time Profiler to inspect
   MainActor work, actor queues, priority inversion, synchronous ImageIO
   blocking cooperative workers and task groups waiting on obsolete jobs.
   Force a slow completion after a reversal, reindex, hide and close.
   Check that foreground requests progress and stale work cannot publish.
4. **Make the findings repeatable.** Extend PhotoTransitionBench and cache
   tests with a counting reader and controlled slow decoder. Assert zero
   source reads on valid complete byte hits, zero new decodes or uploads
   on compatible sufficient texture hits and correct fallback after a
   revision change. Check that pending work stays bounded through repeated
   scrubs and drains after close. Add these checks to the review checklist
   for changes to context loading or scheduling.

Run Single as the control, Window Adaptive and 11 in Detailed and Study,
and Compilation with long seeks. Include Cinema Flow, rapid forward/back
steps, a five-anchor block crossing and shared photos in multiple cells.
Repeat with cold and warm caches on local and network storage at 6K.
Start with the reported memory setting of 5 GB, 40 compressed files and
20 previews, then repeat under a smaller budget to expose eviction.

Record p50, p95 and worst input-to-preview and input-to-sharp times,
main-thread CPU, dropped frames, peak resident bytes and in-flight work.
Keep a stage breakdown for the slowest visit. Publish anonymized results
in the bench notes with machine, sample count and one before/after row per
fix. Mark untested cases explicitly. Verify reverse geometry and idle
behavior alongside latency before changing limits.

In Compilation, retain compact decisions and cumulative
times, resolving detailed geometry near the cursor. Never keep a decoded set.
Use the existing foreground cache and let speculative work yield to input.
On late analysis, refine only unvisited material or offer a new take. If a
source disappears, preserve the time position and avoid showing a stale image.

Reuse PhotoScrubGesture for axis ownership and MontagePlayback's source-time
sampling conventions. Its short phrase history cannot provide arbitrary random
access across a set. Keep PhotoShowController independent. One component owns
the transition at a time so the renderer never dissolves an already moving split.

### What to compare in the next lab build

Keep the same source, take, viewing size and motion settings. Compare plain cut,
matched crop and panel handoff on the same three-shot sequence. Test a near
duplicate burst, a strong scene change, mixed aspect ratios, a sparse catalog
and a slow source. Record where the eye had to search again, which insert
repeated information, and whether a reversal changed the perceived subject.

Measure first and repeat switches, input to first presented preview, time to
sharp lead, dropped frames, peak resident memory and idle work. Separate main
thread CPU from decoding and GPU time. Include an Intel Mac before adopting
production limits. Keep private images, labels and test paths outside the repo.

## Shared event map and Best Moments

Choose Single (photo), Window (stack), or Story / Compilation (film) in
the viewer toolbar. The same selection lives in SmartZoom → Collage →
Viewing context. One folder selects a chronological story. Multiple folders
select a themed compilation. Show shot details displays the arc number,
event role and strongest supported accent when the map is ready.

Play Best Moments opens the timeline and jumps directly to a fixed
selection. End with Best Moments opts into the same ending for regular
playback. The latter is off on first launch. Changing the width limits the
replay pool and leaves the main story intact. Detail sets four, five, six
or seven seconds per selection at normal speed. The first 16 percent
establishes the full image. A smooth move occupies the middle and holds
for the remainder. The native pixel ceiling, face protection, motion
accessibility preference and 1.35 minimum gain still apply. A photograph
without a credible target stays still. The set ranking uses metadata and
composition changes and cannot judge artistic merit directly.

For the synthetic regression, add `--event-map` to the 6K context audit.
It exercises Story → Window → Story, entering a replay, a reverse step
across the boundary and returning to Single without another map build.

### Offline composition audit

Run `swift test --filter ContextReplayTests` with `LOUPE_REPLAY_CATALOG`
pointing to a local catalog, `LOUPE_REPLAY_PROFILE` naming an installed
profile and `LOUPE_REPLAY_FOLDERS` listing numeric folder IDs separated by
commas. The test opens the catalog read-only. It preserves gaps in subject
coverage and uses filename order, automatic layout, Adaptive width and a
6144 × 3456 display at 2×. It evaluates planned compositions, before texture
availability, manual reframing, seam mirroring and final crop rejection.

Each SET row gives the set ordinal, shot count, shots with a focus and shots
with an interaction. Each EDIT row gives the ordinal, mode, detail level,
screen count, solo screens, portrait solo overviews without a matched crop,
inspection screens, overlays, longest run of identical slot geometry,
potential consecutive repeats, portrait solo overviews with focus, those
with multiple lenses, screens with at least three full-height cells,
inspection detail cells and inspections with at least two details.
A repeated template can still have a different subject or scale.
