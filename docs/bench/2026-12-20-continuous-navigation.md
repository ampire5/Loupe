# Continuous photo navigation

This replay checks what the window actually presents. Opening A, stepping to B
and returning should end with B selected and hittable in the confirmed grid.
The original return could animate only A. After one step it restored the same
viewport without animation. After 36 steps the selection was outside the viewport.

## Reproduce

Use a Mac with an active display and Reduce Motion off for the animation assertions.
Build baseline `1d816fd` (the probe on top of `10c7915`) and candidate `2eb4df5`
in separate clean checkouts with HomeScreenKit 0.20.0. Run each from its root.

```sh
LOUPE_ZOOM_LAB=1 scripts/make-app.sh
mkdir -p .build/nav-config
open -n -W 'build/Loupe Zoom Lab.app' \
  --stdout "$PWD/.build/navigation.log" --stderr "$PWD/.build/navigation.err" \
  --env LOUPE_CONFIG_DIR="$PWD/.build/nav-config" \
  --args --native-folder-bench --navigation-probe
grep -E '^NAV |^REVERSE |^INTERRUPT PASS|Native grid failure' .build/navigation.log
```

Use a fresh log per launch. Check the log even if Launch Services succeeds.
The baseline should report a destination mismatch. Require five successful
Metal returns, matching targets and INTERRUPT PASS on the candidate. For
separate focused checks replace `--navigation-probe` with `--navigation-window`
and add one of `--env LOUPE_RAPID_PAIRS=1`, `--env LOUPE_COLD_OPENING_BENCH=1`
or `--env LOUPE_RMB_PROBE=1` before `--args`. Let the window take focus.
The replay uses an auxiliary window so a separate fullscreen app can remain visible.

## Method

Apple M4 Max, macOS 27.3, 60 Hz. One new process and a generated folder of
260 local 1600 × 1067 JPEGs per launch. Each file has the same image content
and a unique URL. The window measures 1040 × 720 pt. Each process opens and
returns without stepping, steps once, then runs three bursts of 36 Next
actions with a 28 ms sleep after each action. Timing starts before dispatch
through ViewerView.perform. No physical keyboard latency is included.

CPU uses CLOCK_THREAD_CPUTIME_ID on the main thread. The first visible positive
Metal presentation timestamp per URL gives input-to-photo time. The probe
waits for the final photo before requesting the grid. Return CPU covers the
synchronous browse command. First return measures the first reverse drawable,
which can still look like the full photo. Grid time includes the motion and
waits for a confirmed hit map. Selection without a visible target fails.

For each build use order A B B A. A is the baseline. The table gives the
median of the six burst medians and the median of the six burst p95s per
variant. Return timings use the median of the six returns. The two versions
can start later bursts at different indices because the original grid kept
its old anchor. The samples are too small to infer a change in tail latency
from a few milliseconds.

## Release replay

| 36-step burst | Baseline | Candidate |
|---|---:|---:|
| Photos presented / admitted | 216/216 | 216/216 |
| Step CPU median / p95, ms | 3.16 / 4.28 | 3.02 / 3.47 |
| Input to photo median / p95, ms | 63.31 / 69.76 | 64.48 / 70.97 |
| Return CPU, ms | 22.17 | 20.34 |
| First reverse drawable, ms | No reverse | 129 |
| Confirmed grid, ms | 137 | 396.5 |
| Correct visible target | 0/6 | 6/6 |

The median burst p95 for input CPU fell by about 19%. No reduction in
input-to-display latency was demonstrated. For a single step the candidate
showed the first reverse drawable at 111 ms and confirmed the destination at
378 ms in both runs. Both interrupted returns resumed at the same fraction
recorded immediately before the key event (0.344 and 0.355). While waiting
for the destination or reversing, the user can reopen the photo. Grid hit
testing only reflects confirmed content.

### Per-burst release observations

| Run | Step CPU p95, ms | Input to photo p95, ms | Confirmed grid, ms |
|---|---|---|---|
| A, before | 3.55, 4.32, 4.62 | 74.62, 66.07, 67.67 | 131, 143, 144 |
| B, after | 3.79, 3.25, 3.53 | 73.35, 72.16, 69.77 | 415, 396, 396 |
| C, after | 3.41, 3.28, 3.73 | 72.90, 69.02, 69.38 | 395, 397, 397 |
| D, before | 3.47, 4.26, 4.29 | 71.85, 74.77, 65.74 | 131, 162, 129 |

## Debug replay

| 36-step burst | Baseline | Candidate |
|---|---:|---:|
| Photos presented / admitted | 216/216 | 216/216 |
| Step CPU median / p95, ms | 3.54 / 4.38 | 3.05 / 5.22 |
| Input to photo median / p95, ms | 64.25 / 69.23 | 63.80 / 71.44 |
| Return CPU, ms | 26.20 | 22.29 |
| First reverse drawable, ms | No reverse | 136.5 |
| Confirmed grid, ms | 147.5 | 403.5 |
| Correct visible target | 0/6 | 6/6 |

The original restored a different part of the grid earlier. The new route
presents the current photo in its card after a 260 ms full reverse. Both
zero-step returns stayed animated in each build. The candidate also animated
both adjacent returns. The debug p95 increased for step CPU and photo latency.

## Profiling and rejected changes

A separate 6 s sample at 1 ms during the baseline caught 91 inclusive samples
in ViewerWindowController.updateStatus. Repeated AppKit cell measurement
appeared under both preferredWidth and layout. ViewerToolbarStatusView now
reuses the widths for the current status and invalidates them on a status or
window change. The viewer avoids writing an identical native window title.

Deferring the entire status update reduced CPU inside a key press but often
pushed presentation into the next refresh. That experiment was removed.
Forcing a frame latency of one or reducing drawable count did not consistently
improve the replay. Keep the system defaults. The destination grid now starts
its first demand on layout when idle. Missing textures can wake it through
the existing resident-image callback. A 180 ms deadline bounds that wait.

## Interruptions

The window probe reverses a partial opening, presses Return during the reverse,
checks the retained file, zooms to 150%, pans, and verifies the obsolete
completion cannot hide it. It also steps during an opening, reopens a new
destination, hides the window during return and switches logical tabs during
opening. GridFlightTests cover the start, endpoints and monotonicity of
partial flights. The turn preserves displayed position. Speed eases from
the new starting point. It does not extrapolate gesture velocity.

Additional debug passes covered double-click pairs at 60, 100 and 140 ms,
a four-second delayed reader and cancellation, and right-drag zoom.
Hardware trackpad feel, Intel, ProMotion, network volumes, raw files and mixed
resolutions remain outside this fixture.

## Returning during a listing or viewport change

The follow-up `--navigation-return-probe` uses the same generated folder and
adds a nested folder of 260 photos. Open a card, move to the last photo,
and then browse the new folder and the previous folder from distant photos.
The probe also switches logical tabs with a viewer open and exercises the
recursive grid. It requires the actual last photo to be selected and visible
in a confirmed frame, and a completed Metal reverse. Run it with
`--native-folder-bench --navigation-probe --navigation-return-probe` in the
isolated lab configuration described above.

On the M4 Max debug build, the original code failed two of three returns.
The same-folder return consumed its scroll request before a refreshed listing
changed the final row. A subsequent prepared scene omitted the requested card
and cancelled the reverse. The new-folder return received its listing after
the synchronous return command, so it selected the photo but stayed at the top.
The previous-folder return succeeded.

The corrected page retains the current photo's ID through listing and layout
updates, reapplies the scroll ahead of the old anchor, and clears the request
when the verified grid presents the card. The reverse waits asynchronously
for current geometry and a ready texture. In the five-scenario debug pass,
all returned to the target with animation in three consecutive runs (15/15).
The existing continuous navigation replay also completed all five reverse
flights and the interruption checks after the change. Four measured returns gave the
following main-thread command and first reverse drawable times:

| Destination | Return CPU (ms) | First reverse drawable (ms) |
|---|---:|---:|
| Same folder, last photo | 10.1 | 175 |
| New folder | 63.9 | 236 |
| Previously visited folder | 117.5 | 286 |
| Restored viewer tab | 102.8 | 272 |

An earlier successful new-folder replay reached 303 ms on return to the
previous folder. The 450 ms asynchronous budget accommodates those observed
prepared-frame times and bounds the wait when a share is slow. The scroll
request survives expiry and is cancelled when the user navigates elsewhere.
Cached-listing and tab restoration still include their existing synchronous
window setup cost. These fixture results do not measure SMB thumbnail latency.

## Verification

The full renderer run reported 172 tests, four skipped, with no failures.
The initial core run and its repeat failed in
`queuedReadyDecodeIsAbandonedNotAwaited`, which passed three times in isolation.
The trace event for joining the queue could also describe a decode that
immediately took the slot. The fixture now releases the second read only
after the first ready decode holds the slot and checks that the second job
is still waiting. The cache implementation is unchanged. The final core
run reported 2,645 tests, six skipped, with no failures.

## Paused photo steps with ICC profiles

M4 Max, macOS 27.3, Debug, Optical Flow Smooth 600 ms, Cinematic Motion off.
The debug photo bench used generated JPEGs with an Adobe RGB (1998) profile,
a local cache and a single right arrow. The baseline rejected the outgoing
frame before the step, even on small images. The candidate waits one second
after confirming the outgoing capture to model a deliberate press.

| Input and drawable | Before | Presented intermediate frames | GPU p50 / p90 |
| --- | --- | ---: | ---: |
| Small pair, equivalent matrix profiles with different metadata, 1880 × 1216 | Cut at retag | 34 | 0.50 / 0.91 ms |
| 89 MP pair, matching profiles, 6144 × 3132 | Same profile gate, no large baseline timing | 34 | 7.22 / 8.67 ms |

These are single successful runs. The large pair took 124 ms from input to first
visible blended pixels. They measure the display path, excluding network reads
and real-world image complexity. Focus loss cancels a transition and invalidates
a run. Use a separate configuration directory with the effect on and run
`--photo-transition-bench A.jpg B.jpg C.jpg --configured-step --paused-step`
on an active display. Add `--six-k` for the large surface. The first two images
must use the intended profiles. Inspect the last fraction as well as frame count.

The Release navigation replay after the ICC changes showed all 108 photos across
three 36-step bursts. Return to the correct grid card took 415, 411 and 414 ms.
All five returns matched the target and the interruption check passed.
