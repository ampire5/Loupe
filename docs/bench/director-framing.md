# SmartZoom profile and route checks

On an Apple M4 Max, the debug app ran five rounds of `--smartzoom-bench` with nine
local director profiles. The first window used a 340 pt slot and subsequent windows
used 440 pt. Measurements are main-thread CPU milliseconds including layout and
transaction flush. No physical Intel Mac was available.

| Action | Maximum ms |
|---|---:|
| Show in first window | 100.852 |
| Show in subsequent new windows | 69.778 |
| Return to existing panel | 7.156 |
| Switch profile in the panel fixture | 5.047 |
| Change subject | 2.382 |
| Change workflow | 6.982 |
| Camera page, including returns | 11.705 |
| First visit to Framing | 37.027 |
| First visit to Tools | 27.502 |

The fixture measures control updates with a synthetic selection. It excludes image
decoding, detector inference and file writes. Use a disposable `LOUPE_CONFIG_DIR`
with a copy of your own detector settings to exercise the director-specific controls.

The optional `localDirectorReplay` test reads `detector.conf` and `photos.json`
from `LOUPE_DIRECTOR_REPLAY`. Supply a JSON array of records containing a CGSize
under `size` and a Codable SubjectBoxes under `boxes`. Keep these inputs outside
the repository. A local run of 87 records across nine profiles exercised 783 cases
in 2.45 s in a debug build. The comparison holds the candidate views fixed when
testing route changes and checks preservation of the last stop. The run measures
changes in behavior, not viewer preference.

The camera retains at most four stops. Keeping the endpoint fixed bounds the search
to 16 ordered subsets and at most 16 distinct directed transitions from the start or
between views. Both the route and framing scorers fall back on the original policy
for more than 64 relevant objects. This is a safety cutoff rather than an optimal
performance threshold.

## Director routing and visual comparison

On the same M4 Max, a debug replay across 783 photo/profile combinations produced
612 plans with multiple target views. The first two rotation positions gave 393
different paths, including 359 different final transforms. The first target view
was the endpoint in 635 Cinematic and 469 Director cases. The first target can
itself be a detail. Nine Director cases had no move. Median plan and first choice
time was 2.14 ms, p95 5.15 ms. Detector time is excluded.

Use the optional replay fixture above with the CinemaDirectorTests filter.
The new selector is limited to three moves and two extra protected proposals.
It prefers the baseline by 0.015, considers alternatives within 0.12 of the
best rating, and permits up to 0.15 extra distance and peak movement only for a
different Automatic ending. These exploratory tolerances were exercised on the
replay set. The scoring path uses box clipping as a proxy for joint risk and
omits unavailable skeleton graph terms. No additional inference is started.

Five fresh windows in the SmartZoom panel bench measured at most 93.7 ms for
first show, 7.9 ms for panel return, 10.7 ms to request the comparison and
8.0 ms to request it again (main-thread CPU). The asynchronous estimates and
subsequent layout are outside those request timings. The bench separately
checks that nine rows appear and are reused on reopening.

## Automatic ending eligibility (2026-12-20)

A reported hand close-up was reproduced from cached detection boxes. Its target
was a small region occupying about 2.5% of the image and touching the photo's
boundary. The automatic Director route ended at that crop on three of five
visits. After filtering independent fragments and constraining automatic endings,
all five visits ended at the intact leading subject, alternating two scales.

The same machine replayed 99 local records with nine profiles (891 cases), using
`sampleDirector` and the cached boxes from `LOUPE_DIRECTOR_REPLAY`. The table
compares the first two variations at each photo/profile combination.

| Measure | Before | After |
|---|---:|---:|
| Plans with multiple target views | 297 | 297 |
| Different Director routes | 202 | 144 |
| Different Director final transforms | 194 | 130 |
| Director endings at first composition | 210 | 228 |
| Director cases with no move | 441 | 441 |
| Median first plan and route time (ms) | 1.86 | 2.06 |
| p95 first plan and route time (ms) | 5.39 | 5.88 |

These debug-build measurements exclude detection and image I/O. The decrease in
variation reflects the restriction on secondary endpoints. The replay measures
route changes and invariants; visual acceptance of every crop requires inspection.
`CinematicSubjectSelectionTests` covers hand-only targets, hand-and-object context,
border fragments, anonymous foreground patches, weighted primary subjects and the
four-view budget when anonymous targets precede a recognized subject.
