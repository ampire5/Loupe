# Zoom Lab 7.1 folder navigation

Apple M4 Max, macOS 27.3, arm64 Release, visible window and local fixtures.
Use an isolated configuration directory and launch with
`--native-folder-bench`. Run once with each flag below, then without flags.
The Swift test build ran concurrently, so timings are a smoke check only.

| Scenario | Result |
| --- | --- |
| LOUPE_CHAPTER_BENCH=1 | Overview moved to a neighbor and back, three samples available, reversal restored the scroll offset, forward and backward navigation passed |
| LOUPE_RAPID_PAIRS=1 | Click pairs passed at 60, 100 and 140 ms |
| LOUPE_RMB_PROBE=1 | Viewer zoom, 1.54 ms median and 1.97 ms p95 main-thread CPU |
| Ordinary run | Six tab changes between folders, 15.27 ms first visit and 19.32–25.79 ms subsequent main-thread CPU including layout |

The ten direct chapter input steps took 0.017–0.145 ms of main-thread CPU
each. This excludes asynchronous listing, texture preparation and presentation.
The probe injects signed deltas into the grid. Thirty residual wheel events
before preview and twelve at the held preview did not change location.
A second direct gesture committed navigation. FolderChapterTests separately
exercise the phase-less continuation after a pause. These checks do not
measure physical wheel spin-down, remote disk latency or perceived smoothness.
