# Zoom Lab 6.7 measurements

Apple M4 Max, arm64 Release. Compare the encoder with its 6.6 predecessor on the same
Mac. Each run warms up for 20 frames, then samples 120. Values below are the median of
three run medians in microseconds of thread CPU time. The offscreen fixture uses a
1280 × 800 sRGB target and 48 local JPEG thumbnails. Preparation runs on the atlas
worker. Encoding runs on the render thread.

| Fixture | Encode before | Encode after | Prepare before | Prepare after |
| --- | ---: | ---: | ---: | ---: |
| 96 plain cards | 17.67 | 11.38 | 12.42 | 14.08 |
| 96 mixed cards with captions | 68.42 | 42.75 | 39.08 | 48.42 |
| 96 placeholders with captions | 66.38 | 38.62 | 35.46 | 42.96 |
| 240 overlapping cards | 145.17 | 88.62 | 92.88 | 102.79 |

Twenty BGRA comparisons per run matched exactly, including clipped, faded and lifted
cards. Metal API and shader validation passed. Empty encode changed from 4.42 to
4.58 µs. These figures describe CPU encoding cost. GPU execution time varied.

## Window transitions

Run the Zoom Lab app on an active display with LOUPE_TRACE59=1 and
--native-folder-bench. The fixture writes 260 synthetic 1600 × 1067 JPEGs into a
temporary directory. Three repeated visits per launch use a cold thumbnail store
on the first visit. The trace records presentation timestamps and skips zero receipts.
The reported round trip includes deliberate test waits.

In an early 6.7 build the first opening showed a 200 ms gap when switching from grid
to viewer detail. Another profiled launch showed up to 50 ms. Return restored the
grid immediately because the original card identifier differed from the normalized
playlist path. After keeping the identifier and using bilinear sampling while moving,
three launches showed 17–18 presented frames per opening, with the largest observed
gap 33.3 ms on opening and 50 ms on return. All nine returns used the Metal path.
These trials do not isolate shader cache warming from the sampling change.
The 6.6 window probe did not exercise transitions. There is no direct comparison
of end-to-end latency with that release.

This fixture does not measure network storage, high-resolution JPEG XL or Intel.
