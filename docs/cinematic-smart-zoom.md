# Cinematic SmartZoom

The camera should lead the eye to a useful resting frame. A photo with one strong subject may need
only one move. A photo with several subjects may benefit from a wider view, a detail and a final
composition that explains how the subjects relate.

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
Expand **Timing** to set the movement and pause durations. Director and routes with cinematic attention use these as base durations.
On multi-stop routes the pause ranges from 40% to 160% of the setting, so zero stays off.
Travel time varies by up to 10% around the usual distance-based duration, capped at six seconds.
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
weights preserve alternatives. Lower-weight details can help tell the story along the way.

The equivalent global settings in `loupe.conf` are

```ini
cinematic-motion=yes
cinematic-style=cinematic
cinematic-ending=automatic
cinematic-close-ups=no
cinematic-move-duration=1400
cinematic-pause-duration=300
cinematic-max-zoom=2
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
