# Cinematic SmartZoom

The camera should lead the eye to a useful resting frame. A photo with one strong subject may need
only one move. A photo with several subjects may benefit from a wider view, a detail and a final
composition that explains how the subjects relate.

## Editorial reference — a visual rhyme inside a scene

Preserve this pattern when tuning Window and Story. A recurring subject gives the viewer a reason
to compare different photographs. The sequence borrows a moment from the surrounding scene,
then returns to it with a visible change. Judge the whole passage, including the pages on either side.

1. **Introduce.** Establish the subject in a readable composition. A pair can connect the current
   photo to a previous one before the closer comparison.
2. **Compare.** Keep one visual cue stable, such as a gesture, gaze or silhouette. Align its scale
   or position across sources. Each additional panel should reveal a change in expression, angle,
   movement or context. Drop near-duplicates even when they come from different files.
3. **Hold.** Give the viewer time to scan the page. A still comparison can carry the entire beat.
   Increase detail by revealing a second relationship only when it adds information.
4. **Resolve.** Carry one element into a wider composition or show the consequence of the gesture.
   Avoid immediately reversing the pair, repeating the strip, or resetting to fit on the same photo.

Review the same passage forward and backward. Check whether the subject is recognizable without
reading the labels, what changes between the sources, and how the next page advances the scene.
If no distinct comparison survives crop protection and quality checks, let the strongest photo stand alone.
In Story, keep comparisons within material already introduced in the chapter. Wider context provides
more candidates without imposing a panel count or a fixed number of steps.

In automatic Detailed and Study edits, look for these combinations.

- **Variation → Rhyme** holds the wide view while a detail changes angle across photographs.
  **Response** uses a related second subject in the same setting. The pair uses existing stops.
- **Double rhyme** places two related subjects in separate strips. Within a row, compare the
  scale and legibility of the subjects. Check that the second row adds a different observation.
- **Reprise** gives an existing return a longer reading interval when the subject has changed
  after an intervening theme. **Resolution** holds an available wider view after the comparison.

These choices depend on the available photographs. To review a change, compare the same passage
in Window and Story, including a reverse pass. Check that switching to Smart Zoom during a hold
stops the clock and leaves the current context available for manual navigation.

For regressions, inspect theme selection in `SequenceTheme.swift`, comparison and release in
`SequenceScene.swift`, screen time in `SequenceExposure.swift`, and the final submitted layout in
`SequenceLab.swift`. Preserve this editorial outcome across planner changes. The sequence above is a
review guide, not a mandatory four-step template.

## Try it

Choose a workflow in the viewer toolbar or at the top of the SmartZoom sidebar.

- **Manual** leaves zoom and position under your control.
- **SmartZoom** frames each photo without playing a camera route.
- **Cinema** selects Auto framing and starts a route on the current photo when available.
  Step to the next or previous photo to play another route after the transition. Holding a key
  or browsing rapidly defers movement until the final photo has been visible for 240 ms.
  A key press at the folder edge preserves the current route. If analysis takes longer than
  two seconds, ordinary SmartZoom can still frame the untouched photo when results arrive.
  If display confirmation is lost, Loupe requests a fresh frame once. A second failure
  applies the available ending directly without animating an unconfirmed frame.

**⌥S** toggles Manual and the active profile’s preferred setup. **⇧Z** reapplies framing
when active. In **Camera**, choose a style (Subtle, Cinematic or Explore). Changing style
does not switch workflows. **Preview** plays once from the visible view, even in SmartZoom.
**Stop** or manual input takes over at the displayed frame and leaves the workflow selected.
Adjust the zoom ceiling and strength inline.
**Final crop** in the Camera panel requests 0–100% extra magnification for SmartZoom Auto
and the last subject or group shot in Cinema. At 30%, a single subject at 2× normally requests 2.6×.
For a nearby pair named in a Director context rule, the centre moves toward the middle of their
combined bounds if both are visible and at least one is selected. The extra zoom tapers to keep
both in view. At 30%, a 2× pair shot requests 2.375×, with 10% breathing room on each side
when space allows. Proximity is a framing cue and cannot establish what the subjects are doing.
Subject protection
and the profile zoom limit can reduce this increase. Cinema also respects **Zoom limit**.
At 0% you get the original result, including any automatic close-up. The slider uses the same base
each time. Pan, manual framing, learned SmartZoom crops, Overview and Original View stay unchanged.
Save the camera settings to keep the value with a detector profile.

**Profile settings** shows the active camera values, including unsaved edits. Each bar uses
the range of its own slider. The rule counts describe the profile priorities. A group is a rule
that combines multiple categories.

When a local style catalog is available, open **Style builder** and choose a scene and mood.
**Try in Cinema** applies a draft to the selected named profile. **Revert** discards its
unsaved camera and scene changes. If the scene specifies priorities, the builder previews the
first three matching rules. It can move a combination ahead of individual subjects and change
their relative weights. Rules absent from the recipe keep their order after the ranked rules.
**Save to profile** includes the scene priorities. **New profile** opens an independent copy
with the selected recipe and its proposed priorities. Review those priorities before saving.

With a local sample, the chart also counts simulated Cinema endings on the same set of
previously detected regions. Wide is below 1.3× Fit, Mid runs from 1.3× up to 2×, and Close
starts at 2×. This comparison uses a fixed 6144 × 3456 viewport, automatic subject selection
and the first route variation. An individual visit can differ.

**By finals** ranks the selected subjects or combinations by how often they receive the last
frame. The left column shows the number of intermediate holds and the mean seconds per hold.
**By hold time** ranks by cumulative seconds and shows the number of holds alongside the total.
Each group has its own row and counts once. Travel, uninterrupted passes and the open-ended
final frame add no hold time. The orange bars show the fraction of all final frames. Teal bars
are relative to the largest hold value for the current sort. Expand the list to see every target.

For a named profile, use the two menus in each chart row to tune a subject or a combination.
The left multiplier scales its scheduled pauses. Zero skips the wait. The right value ranks
available final shots. The highest value wins and ties preserve the default ending when
possible. Zero makes a shot the last choice. Overview and Original remain fixed.
Both menus range from 0 to 3×. Choose 1× to clear an adjustment. The chart replays the
local sample automatically. **Save to profile** keeps the changes and **Revert** discards
the current draft. These adjustments affect Cinema playback.

Expand **Timing** to set the movement and pause durations. Director and routes with cinematic attention use these as base durations.
Before per-row adjustments, the multi-stop pause ranges from 40% to 160% of the setting, so zero stays off.
Travel time varies by up to 10% around the usual distance-based duration, capped at six seconds per move.
Director can join two overlapping moves in the same direction. The camera passes through the
intermediate frame and slows down more for a stronger subject. It keeps the combined travel time
and skips the intermediate pause. Slideshows keep separate moves.
Auto zoom keeps the full range through 1.9× Fit. With a higher camera limit,
it eases off later (up to 3× Fit) if the extra zoom still reveals detail.
Above 1.9× Fit the camera spends only the available source resolution.
At full intensity with close-ups enabled, Automatic can tighten the last shot
by up to 25% within the camera limit. It checks visibility and protected context
and scores detail gain and the profile's reference geometry.
The profile's native scale limit and crop protection still apply. The camera compares the projected short side with 20% of
the viewport height. A modest zoom that reveals detail earns more time than
a much tighter crop showing the same detail. This estimate uses box geometry
and does not measure pixel sharpness. These are playback heuristics. Reference images describe composition and subject frequency,
without recording elapsed time. Slideshows keep their usual timing. The View menu offers the same one-shot preview.

### Saving a camera setup

In a named profile, changes in **Camera** preview in the current tab. **Save to profile**
in Camera writes just the camera settings to that profile in `detector.conf`. **Revert**
discards the pending camera edits. Switching profiles keeps each preview separate until the
tab closes. Saving from Framing or the profile editor includes the camera with the composition.
A new profile starts with the current camera settings.

**Settings → Interface → Cinematic Motion** supplies global defaults. Vision uses those defaults
with a per-tab playback override when choosing a workflow. A named profile inherits each missing key, so existing profiles need no migration.
The camera keys below are valid inside a named detector section. It may also set `smart-zoom`
to `frame` or `pan` as its preferred enabled behavior. Manual keeps playback off and saving
while in Manual preserves the previously stored preference.

### Starting zoom and close-ups

- **Auto framing** starts a camera step to a new photo at centered Fit, even when cached boxes
  have already resolved the normal composition. A grid opening can start at its landing view.
  The destination is calculated relative to centered Fit. Replaying from an enlarged or offset
  view cannot accumulate the previous move's zoom or pan. An explicit replay already parked
  on a magnified subject may pull back to Fit and approach it again.
- **Pan only** uses the ordinary scale, including aspect memory. If the photo already fits
  there may be no room to pan. The profile can allow widening to protect subjects.
  The explicit Overview ending still selects Fit. The crossing effect stays off in Pan.
- **Manual** disables camera playback and keeps the selected profile.
- **Favor close-ups** works with Auto framing. Try **Explore** with **Primary Subject** to
  visit details and end on the favorite. Individual subjects use full target size with a
  stronger approach at partial strength. The group retains its own target size. Profile zoom,
  camera zoom relative to Fit and crop protection still limit the result. With a tight cap
  there may be no distinct detail to show. A combination-only rule stays together.

| Camera style | Intended rhythm | Maximum moving legs | Design target at the default pace |
| --- | --- | ---: | --- |
| Subtle | One quiet approach, optionally through a group | 2 | 2–4 s |
| Cinematic (default) | Establish context, reveal a detail, settle on the subject | 3 | 4–7 s |
| Explore | Visit more distinct subjects before settling | 4 | 6–12 s |

The time ranges describe full routes. Short routes end early. Loupe never pads a visit to fill time.
The movement setting is a base time per leg. Longer moves and final approaches get more time.
Each move is capped at six seconds. Pauses are separate. Slideshows allow two legs and wait for
the displayed endpoint. Reduce Motion or a zero movement time applies the destination immediately.
No usable subjects or zero strength leaves the current frame alone.

### Final framing

| Choice | Destination |
| --- | --- |
| Automatic (default) | Subtle keeps the first composition. Cinematic and Explore favor a unique, highest-weight member of the opening group when it has a usable close-up. A tie or multiple instances of the favorite keep the group. |
| Primary Subject | The highest-weight member eligible for individual framing. Profile order breaks ties. Falls back to the first composition. |
| Primary Group | First usable profile composition, including a single subject if no combination leads. |
| Overview | Centered Fit, showing the entire photo. |
| Original View | The actual starting position and scale, including carried zoom. |

For example, suppose a profile tries **cat+ball**, then **ball**, then **cat**. If the cat has
the higher weight, Cinematic can establish the pair, show the ball, then settle on the cat.
At equal weights Automatic keeps the pair together at the end. Primary Subject favors the ball
in that tie. A member omitted from the standalone chain never gets its own close-up.

The profile chain chooses eligible subjects. Weights influence the group center and the favorite.
The ending choice sets the destination without modifying the ordinary saved view.
In Director style, Automatic can vary the route and the framing of the leading composition.
For a group, its highest-weight individually eligible members can also end the route; equal
weights preserve alternatives. Director scores the resting frame separately using visible detail,
profile weights, a second readable subject and visible faces. A user-supplied detector can declare
classes that indicate a rear view with an optional global line such as `director-rear = tail` in
`detector.conf` before the first section. Choose class names defined by your own model. A matching
target in the active chain gives its compositions more emphasis later in the route and makes them
eligible for Automatic endings. A missing face alone never triggers this cue. Explicit endings
still take precedence.

To keep a detail in context, set two optional global keys in `detector.conf` above the first section.
For example, with a model whose classes include `cat`, `dog` and `ball` you could use

```ini
director-context = cat+ball, dog+ball
director-group-only = ball
```

When the named classes occur together or two distinct people or faces are detected, Director
prefers a composition containing the ball over a separate stop on it. For a broad opening group,
a tighter pair already in the profile chain can follow, in context-list order. An isolated target
is still available when no other named view can open the route. The camera uses detected boxes,
so co-occurrence alone cannot establish contact or a particular action.

The equivalent global settings in `loupe.conf` are

```ini
cinematic-motion=yes
cinematic-style=cinematic
cinematic-ending=automatic
cinematic-close-ups=no
cinematic-move-duration=1400
cinematic-pause-duration=300
cinematic-max-zoom=2
cinematic-final-crop=0
cinematic-intensity=0.8
```

Style values are `subtle`, `cinematic`, `explore` and `director`. Ending values are `automatic`, `subject`,
`group`, `overview`, `original`.

## How a route is built

1. **Compose.** Reuse SmartZoom's physical support circles, head expansion, class or instance
   weighting, protection margins, crop limits and pan policy. A leading combination opens access
   to nested details. A detail must gain at least 15% in scale after applying strength and protection.
   Test actual occupied rectangles so an object between group members remains eligible.
   The independent stops need a plausible subject. Isolated hands, small cut-off regions near
   the photo boundary when another intact subject is available, and small unlabelled patches
   inside a person can remain contextual. An explicit group can still frame a hand with an object.
   Saliency is a fallback when there is no recognized target, and an independent foreground
   object can support the route without replacing the recognized leading subject at its end.
2. **Choose the destination.** Reserve it before choosing intermediate views. Keep up to four
   candidates in profile order. A group can establish context before a detail. If the group is
   the destination, avoid showing it twice.
3. **Compare routes.** Search the bounded alternatives. Measure pan in fractions of the viewport
   at the wider scale and zoom in doublings. Reward new framing relative to the start, previous
   shots and endpoint. Discount later profile candidates. Penalize extra travel over a direct
   approach. Explore accepts longer detours. Skip near duplicates and allow a direct move to win.
4. **Move.** Ease logarithmic zoom and derive the center from viewport size to keep a shared
   screen anchor stationary. At high magnification a long crossing can widen gently in the
   middle and recover at the destination. The amount is bounded by Fit, strength and the camera
   ceiling. Subtle and short pans keep the direct interpolation. This is a bounded heuristic
   inspired by [van Wijk and Nuij](https://vanwijk.win.tue.nl/zptvcg.pdf).
5. **Settle.** Stop the display driver between legs and at the endpoint. A change of photo,
   geometry, settings or manual input invalidates the visit. An adopted slideshow keeps an
   active leg and uses the remaining slot for the destination when possible.

## Composition and cinematography notes

A useful camera move reveals something, connects subjects or changes emphasis. The following
patterns guide evaluation. They are examples, not additional modes.

| Pattern | Example |
| --- | --- |
| Push in | Full photo → pair → lead subject |
| Explore | Context → supporting object → related detail → lead |
| Connect | Secondary subject → pair → lead |
| Reveal | Carried close-up → related group → full photo |
| Reframe | Small pan to recover headroom without an unnecessary zoom |

For a single subject, compare a centered frame with an off-center one. For a pair, try preserving
the space between them. Symmetry may carry the composition. Keep useful negative space and avoid
accidental cuts. If reliable gaze or action direction becomes available, test leaving room ahead of
it. A box alone cannot establish gaze. Treat thirds as optional candidates, with no automatic
preference over a strong central composition. See [Film Australia on framing](https://www.nfsa.gov.au/sites/default/files/2023-03/eds_cam_framing.pdf)
and [Amirshahi et al. on the rule of thirds](https://www.uniklinikum-jena.de/anatomie1_media/Inhalte/AmirshahiARTP2014-font-14.pdf).

Further experiments could score visual weight using confidence, visible area with diminishing
returns, salience and spatial relationships. Compare plausible groups before allowing unrelated
detections to compete for a stop. Consider a direct reversal penalty if extra travel alone still
allows visible zigzags. The separation of planning, selection and control follows the
[autonomous camera survey](https://la.disneyresearch.com/wp-content/uploads/Autonomous-Camera-Systems-A-Survey-Paper.pdf).

## Evaluation

Use neutral fixtures for deterministic checks. For local evaluation, pair a user's overview and
detail references by source and reserve whole sources for validation. Report opening error,
**actual final frame** error, nearest intermediate frame error, visibility loss, travel, reversals,
duration and manual interruptions separately. More stops alone can improve the nearest-frame
metric without improving the ending. Compare motion visually at the same pace and magnification.

See `CinematicPathTests`, `CinematicRouteTests`, `CinematicArrivalTests` and the debug
`--cinematic-bench` and `--slideshow-bench` entry points. The [architecture map](architecture.md#cinematic-motion)
describes presentation and cancellation ownership.

### Local verification on Apple M4 Max, macOS 27.3

The debug build's real viewer with `--cinematic-bench --use-renderer-receipt` took 0.268 ms
of main-thread CPU to request a preview and 3.236 ms to step to a photo. This measures the
commands, excluding asynchronous rendering and elapsed animation time. The renderer confirmed
the opening view, cached and late endpoints, input cancellation, Reduce Motion and idle state.

`LoupeBench settings --start strip --rounds 3 --settle 180 --icons 0 --edit-key cinematic-style`
reported 193 ms total main-thread CPU for the first Interface visit across multiple turns
(longest block 19 ms), then 14 ms median and 15 ms maximum on return. Changing the style through
the settings store took 8, 6, 6 and 6 ms. First-visit total exceeds the 100 ms target.
Intel measurements are outstanding.

The slideshow clock check passed. The full windowed slideshow run remains unverified.
The last attempt paused on loss of key window and application activation during its camera-off case.

### SmartZoom sidebar and camera verification

The native sidebar benchmark on Apple M4 Max with macOS 27.3 used five windows and a neutral
profile with 24 possible groups. The first slot was 340 pt wide and the rest were 440 pt wide.
The numbers below are main-thread CPU milliseconds measured with `CLOCK_THREAD_CPUTIME_ID`
in a debug build. The style action includes the panel update and layout with an in-memory
settings callback. It excludes file persistence.

| Action | Median | Maximum |
| --- | ---: | ---: |
| Show a new panel | 78.4 | 104.0 |
| Return to the retained panel | 2.9 | 10.8 |
| Switch camera style | 2.3 | 2.9 |
| First visit to Framing | 30.0 | 31.5 |
| First visit to Tools | 16.6 | 23.6 |

The profile editor opened in 143 ms for creation and 109–117 ms for editing. Creating a profile,
reopening it, changing priorities and weights, and cancelling a later change passed with a
disposable configuration and no installed model. Camera preview, revert, save, switching to Vision
and restoring the saved style also passed. The Metal camera check passed with cached
and late subjects, Reduce Motion, press and filmstrip cancellation, profile changes, ordinary
view retention and display-driver shutdown. Preview took 0.400 ms CPU and stepping took 9.172 ms.
These measurements cover Apple Silicon only.

## Collage controls

Open Collage in the toolbar in Manual, SmartZoom or Cinema. Choosing a grid
keeps the current mode. The same controls are also in the SmartZoom sidebar.
Choose Auto for a scene-dependent
count or 1–5 for a fixed still layout. In a moving sequence the count is a ceiling.
One panel returns to the normal viewer when Flow is off. New Layout changes
the arrangement without changing the photo. Flip reverses the layout. The seam
slider sets the blend width and the curve control changes the shape of the seam.

Under **Reflections**, **Follow profile** keeps edges only on resting frames.
In the contrast profile, **Follow profile** and **Auto** allow an interior
mirror only during selected transitions when two poses match across a
clear axis. The effect fades before the camera settles.
Select **Sharp reflections** to remove the blur and
dimming from reflected margins. **Edges only** preserves the original view
inside each panel. **Auto** looks for a cut beside the main subject in the
first panel, avoiding marked details. If there is no clear cut, it keeps the
edges-only treatment. **Left to right** mirrors the left half, **Top to bottom**
mirrors the top half and **Four-way mirror** repeats the upper-left quarter
across both axes. Pan the panel to choose what appears in the reflection.
These settings apply to collages with at least two visible panels.

An optional `montage-emphasis` setting in a local detector profile changes
how the camera uses a scene. Choose `wide` for an establishing view and
occasional inserts, `detail` for close studies and longer holds,
`narrative` for interactions and reactions (default), or `contrast` for
changes of scale, position and layout. Profile names are arbitrary.

In Behavior, choose the photo transition and duration. Play starts or resumes the
current sequence. Next Montage starts a different take. Flow continues on the
same photo until paused, interrupted or replaced. Saved Flow starts automatically only in Cinema.
Collage and camera tuning settings apply across windows and persist between launches.
Photo transition style and duration follow folder settings. SmartZoom toolbar
controls adjust speed, time spent on a subject during playback and magnification.
If analysis finishes while you have paused or moved a panel, the current
framing stays in place. The next plan uses the updated results. Use Next
Montage to try another opening on the same photo.

While the montage is playing, hold the right mouse button to pause and drag
horizontally to scrub. Releasing during a sweep lets time return gradually to
normal speed when inertia is enabled. Drag vertically to zoom around the pointer.
In Cinema, a horizontal drag starts a take on the current photo if there is no
timeline to scrub yet.
Drag with the left button to move a panel and stay paused. Right-click resumes
a paused sequence. In Manual and SmartZoom, drag horizontally with the right button
to preview a neighbouring photo. The first 20 points of horizontal travel do
not move the transition. Release before halfway to return, or go at least
halfway to keep the new photo. In a static SmartZoom collage, start by dragging
down and then sideways with the right button to try another arrangement. The regular wheel steps between photos.
Two-finger trackpad movement still pans, pinch still zooms, and the configured
navigation gesture stays available.

Enable **Keep layout across photos** to keep the current grid as you browse.
**Extra close-ups in Auto** allows detail inserts even when the original is
already a close-up, provided they reveal more at the available resolution.
Turn it off to keep the existing close-up together unless the photo has a
distinct additional subject.
The viewer remembers its shape and panel sizes and finds subjects on each new
photo. New Layout replaces the template. The preference persists across launches.
Each window establishes its own template. Cinema can still open and close panels
during a take.

Auto in Collage selects the panel count. Subject selection separately
determines which subjects the camera can frame. The grid uses detection
confidence, proximity, available pixels and subject shape. A new arrangement
can move the main subject to a different cell without changing which subject
wins. Configured pairs are framed together when their size, position and
detected owner agree. A configured detail can get its own panel if it is
visible in another view and can appear at least 1.6 times larger. Only one
detail of a given pair gets a simultaneous insert. Cinema can visit both in
sequence when a single subject and enough resolution are available.
Saved type weights still affect single-image framing. The chart controls
playback pauses and endings. Neither sets the number of cells. Auto drops an
insert if it would repeat a visible detail without a meaningful enlargement.
A fixed grid can use a continuous portion of the wide shot when there is too
little detail.

Auto favours a dominant subject and uses extra cells for distinct groups,
faces or other configured details. A wide subject can occupy a full-width row.
An upright subject tends to occupy a column. The layout considers the shape of
the inserts and the display as well as the source image. When Auto has too
little evidence it may use a single frame. Explicit three-panel layouts can
use smaller regions of a close-up. Very large sources allow tighter crops up
to native resolution. Landscape photos that already fit at native size can
zoom up to 1.55× Fit, or as far as 1.8× Fit when filling the width needs
more room. Subject protection and profile settings can stop the zoom earlier.
Small portrait and square images retain the 16% collage allowance above Fit.
