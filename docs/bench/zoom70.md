# Zoom Lab 7.0 native transitions

## Setup

Apple M4 Max with 14 physical cores, macOS 27.3, arm64 Release, active 60 Hz
display. The input fixture creates 260 local JPEGs. This is a scheduling test,
not a network, HDR, variable refresh rate or 100 MP decode benchmark.

Run the app with `--native-folder-bench`, an isolated configuration directory,
`LOUPE_TRACE59=1` and `LOUPE_RETURN_COUNT=12`. Collect stdout to a separate log
for each process. For the baseline also set `LOUPE_RETURN_BASELINE=1`. This
override is limited to the bench. Alternate process order, use a visible
window, and avoid compiling during measurements. Run
`python3 scripts/report-return.py <logs...>` for each group separately.
The report rejects incomplete runs and frames without a terminal receipt.

The same binary draws both variants. Only the return driver changes. The frame
trace groups events by flight and frame, restricts analysis to reverse flights,
checks GPU completion against the display-link target, and distinguishes
zero presentation timestamps from intervals between successful presentations.
A zero timestamp counts once even if it is the first submitted drawable.
Gaps never span separate transitions. At 60 Hz the long-interval threshold
is 23 ms. First presentation is measured from the start of the reverse flight,
not the physical mouse press. A single process tests repeated returns to the
same grid and checks that the animated image and restored grid actually appeared.

## Diagnosis and design

Some initial GPU completions arrived well ahead of the target. Metal delivered
zero presentation timestamps for already submitted drawables, sometimes
together. Normal callbacks continued at display cadence. Completion does not
guarantee presentation. The trace establishes the boundary of the loss, not
a specific internal WindowServer decision.

The queue depth, display-link latency, explicit transaction flushing, a 20 ms
delay and extra warm frames were tested separately. None reliably removed
50 ms return gaps without other costs. Shortening the drawable queue to two
still discarded 14 of 306 frames. Flushing and delaying each discarded 15 of
153. Warm rendering increases work while otherwise idle. Those workarounds
are absent from the application.

A CAMetalDisplayLink owns its layer's presentation schedule. The system
rejected explicit timing on its drawables and direct acquisition while the
link was paused in exploratory builds. In the shipped path the render thread
invalidates and releases that link before acquiring its own drawable. One
view display link drives only the reverse flight, using the same CAMetalLayer,
command queue, image and grid atlas. The render thread requests presentation
at the target plus 0.88 of the measured display period. In exploratory trials
of 33 returns each, that lead and the earlier timing both dropped 6 of 561
submissions. The lead had 4 intervals above 23 ms versus 9 for earlier timing.
Completion, interruption and shutdown relinquish the temporary clock. Normal
zoom and scroll use the existing Metal display link.

## Composition and controls

The projected image and grid thumbnail share a crop and one transform. When
a compatible viewer image is available the two overlap from progress 0.08 to
0.54. Until then the renderer keeps the existing texture. The grid fades into
the configured viewer background by progress 0.82. No readback, second window
or full-size intermediate screenshot is required.

Run `LOUPE_CHAPTER_BENCH=1` with the native bench to check opening the pressed
card, overview depth, cached sibling samples, reversal, extended wheel travel
without automatic navigation, confirmation in both directions, cancellation
of Tab Overview and activation of another logical tab. A sibling preview holds
at most twelve existing JPEGs, enough for three rows of four on a wide display.
No speculative folder enumeration of the destination or thumbnail generation
is required to preview it. A free-running wheel has no reliable physical
release signal. A pause can arm a preview, never open a folder. Explicit click,
Return or right drag up is required to open it.

## Final A/B results

Four processes per driver, twelve returns per process. Order was ABBA followed
by BAAB. All eight runs completed with all submitted frames accounted for.
Both variants include the same image composition. No compilation was in
progress for these measurements.

| Return metric | CAMetalDisplayLink | Temporary view display link |
| --- | ---: | ---: |
| Submitted drawables | 816 | 816 |
| Discarded after GPU completion before target | 36 (4.41%) | 5 (0.61%) |
| First presentation median | 61.07 ms | 43.93 ms |
| First presentation maximum | 112.78 ms | 69.99 ms |
| Inter-presentation median / p95 | 16.67 / 16.67 ms | 16.67 / 16.67 ms |
| Intervals above 23 ms | 21 of 732 | 21 of 763 |
| Intervals above 42 ms | 13 | 1 |
| Longest interval | 50 ms | 50 ms |

The count of gaps above 23 ms was unchanged. The new path reduced the number
of long stalls and the time until the first frame. It did not eliminate missed
refreshes. Forward navigation uses the normal driver in both groups. The
separate input run passed all three rapid double-click pairs, both directions
of folder navigation and logical tab selection. The zoom input probe measured
1.29 ms median and 1.85 ms p95 on the main thread. These figures measure
event processing, not end-to-end display latency.
