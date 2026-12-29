# Director cold set and archive recovery

Apple M4 Max, macOS 27.3.1, arm64 Swift debug tests. Run
`PassiveLibraryTests.coldMarkupPublishesBeforeNextPreview` with
`LOUPE_MARKUP_BENCH=1` for real Vision requests. The ordinary test
substitutes empty masks and asserts ordering independently of elapsed time.

The fixture registers 40 copies of a generated 1280 × 960 JPEG with an
empty catalog, a 512 px preview limit and a single passive worker. It then
leaves the set to exercise the folder pass, without priority requests from
an active viewer. Timing starts at worker enable and includes the idle delay.
The classifier records entry to its first call. No external model runs.
These are separate single runs, not estimates of total indexing time.

| Change | First mask notification | Photos read by notification | First classifier call |
| --- | ---: | ---: | ---: |
| Original | 7.03 s | 32 | unmeasured |
| Publish first result and retain original mask scheduling | 2.80 s | 1 | 8.23 s |
| Classify before remaining masks | 2.35 s | 1 | 4.39 s |

A separate five-second sample at 2 ms intervals showed 789 samples on one
worker in ForegroundAnalyzer, including 676 in the person instance request
and 100 in segmentation. The largest application leaf by self samples was
JPEGScans.endOfDCScans (121). The serial folder pass waited for 32 Vision
calls before sending the first classifier batch. It now waits for one, then
uses the retained previews to finish masks. Concurrency and batch size stay
unchanged. The first notification invalidates future plans without moving
the displayed composition.

SequenceArchiveTests reads an actual ZIP entry at 512 and 2400 pixels and
stages a preview while the original is unavailable. It checks both persistent
failure and an archive restored just after frame submission.

The windowed `--photo-transition-bench --director-navigation` replay used
the five icon assets as in [the navigation bench](2026-12-28-director-navigation.md).
All eight manual steps presented in 51–104 ms. Three Classic returns took
142, 69 and 66 ms. Story returns took 83, 82 and 81 ms. These numbers measure
presentation, not optical sharpness or physical input latency.
