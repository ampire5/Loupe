# Autonomous photo motion cadence

Apple M4 Max, macOS 27.3, an active 60 Hz display. The debug window uses
80% of the display's visible frame and two generated 6144 × 4096 JPEGs.
The manual-step replay uses Optical Flow Raw (600 ms), MetalFX magnification,
and a 1400 ms base Director move. Actual drawable presentation timestamps,
the sampled motion timestamp and main-thread CPU per UI tick are recorded.
Pauses and the adjacent photo transition are excluded from the moving-frame
intervals.

## Reproduce

Use an isolated Loupe configuration directory, an active display and two
disposable, same-size photos. The cadence probe creates its own temporary
thumbnail batch using links to the fixture. Keep the probe window key.

```sh
Loupe --cinematic-bench --use-renderer-receipt --cadence-probe --cadence-manual --cadence-stall --cadence-short photo1.jpg photo2.jpg
Loupe --cinematic-bench --use-renderer-receipt --motion-probe photo1.jpg photo2.jpg
```

`--cadence-short` runs two quiet routes and two routes with a Home thumbnail
batch and two deliberate 45 ms main-thread stalls per route. Omit it for
eight routes. The debug-only `--cadence-main-clock` selects the former
main-thread sampling path for a differential experiment. The regular probe
requires each injected stall to include a new sample actually presented by
the render clock. The motion probe similarly tests a discrete zoom, mouse
pan coast, edge spring and right-button zoom coast to a 100% detent. Set
`zoom-animation=800` in its isolated configuration. It also checks motion
handoff, hiding the viewer and covering it with the grid. `ViewerMotionTests`
checks the anchored curve, edge/spring termination, preservation of the detent
result and late presentation receipts from a replaced flight.

## Diagnosis and measures

In the original manual-step pass, even quiet routes occasionally had a 33 ms
presentation interval. A separate five-second, 1 ms `sample` capture found
299 inclusive samples in `CinematicController.tick`, 281 in the full session
notification, 71 in `updateStatus` and 39 in `StatsBar.measureFullZoom`.
Renderer and main display links used independent phases. The original
renderer late-latched to the main-thread transform updates, so delayed
delivery could skip a motion sample even when the GPU was ready.

The same four-route controlled-load debug replay gives:

| Case | Main clock | Metal clock, full UI | Metal clock, targeted UI |
|---|---:|---:|---:|
| Late presentations during two stressed routes | 7 | 0 | 0 |
| Longest stressed presentation interval | 66.67 ms | 16.67 ms | 16.67 ms |
| Typical main tick CPU, median (range across routes) | 1.64–1.97 ms | 1.84–2.02 ms | 0.54–0.72 ms |
| Main tick CPU p95 (range across routes) | 3.19–3.43 ms | 3.28–3.39 ms | 2.19–2.50 ms |

Each stressed route completed 24 actual thumbnails. The injected stalls
delayed main ticks by 51–61 ms with each driver, but did not delay the
camera's Metal samples after moving the clock. The later replay of the
generalized flight also passed all four stall assertions and settled every
route; it had occasional 33 ms presentation intervals under concurrent
system activity. The benchmark establishes independence from main-queue
delivery; external GPU and system load remain variables.

The generalized motion probe presented two, two, three and two new frames
during the injected delay on the discrete zoom, pan coast, edge spring and
zoom coast respectively. The zoom ended at 150%, the spring offset at zero,
and the zoom coast at the 100% detent. The cached round-trip camera/late
SmartZoom test passed on an isolated repeat after an initial timeout.
The final motion replay also verified interruption by another zoom and
visibility loss. The integrated slideshow replay passed camera-enabled,
transition-enabled, reduced-motion, pause, resume, error and final-photo
cases. The core pass had one thumbnail-cover timeout; that suite and the
motion tests passed in the isolated 176-test repeat. The final shared-solver
pass reported 78 tests without failures.

## Concurrency review replay

After isolating presentation receipts per flight and making retirement
identity-specific, the focused Swift 6 pass completed 38 tests. The real
window motion probe presented three, two, three and three new frames during
the 45 ms main-thread stalls on the four motion types, and passed handoff,
visibility and grid-cover assertions. The four-route Cinematic replay
completed both 24-thumbnail batches and passed every injected-stall
assertion. The two stressed routes had two and zero late presentations
(maximum 33.33 ms), with main tick CPU medians of 0.60 and 0.70 ms. The
quiet routes had nine and zero late presentations.
