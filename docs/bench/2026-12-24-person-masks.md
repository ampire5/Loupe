# Person masks and composition

M4 Max, Apple silicon, 2026-12-24. Measurements use oriented JPEGs already
in the thumbnail cache. Run one analyzer serially in the existing passive
worker. A clean person-instance result takes one request. Missing, dense
or noisy results also run balanced person segmentation. The worker never
decodes a full original to get this mask.

A standalone optimized Swift build of ForegroundAnalyzer used a new process
per folder. Time starts after reading the JPEG and includes Vision and packing.
Values in milliseconds, truncated per sample.

| Images | First | Median | p95 | Sum |
| ---: | ---: | ---: | ---: | ---: |
| 40 | 397 | 17 | 21 | 1033 |
| 225 | 380 | 17 | 19 | 4101 |

The person-instance request alone took about 8.6 ms warm with automatic
device selection and 8.9 ms forcing the Neural Engine in an earlier probe.
Keep automatic selection. The cold start makes a synchronous first request
during navigation unacceptable.

ContextReplayTests on five folders (500 images, 6144 × 3456 viewport,
automatic width, Window and Story, Detailed and Study) produced 6,624 beats.
38 used a curved boundary and 9 used a silhouette inset. The adjacent exact
repeat check found zero. All Detailed inspection choices remained in Study.
These checks measure decisions and geometry. They do not score artistic quality.

The isolated photo transition context check on bundled artwork measured
0.41–0.91 ms main-thread CPU switching to Window and 0.82–0.92 ms switching
to Story across three rounds. Window presentation took 64–80 ms wall time.
This check does not measure disk reads, scrolling large originals, or Intel.
