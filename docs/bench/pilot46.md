# Mission 46 pilot review

## Scope

The application target can opt in with LOUPE_LOGICAL_TABS=1 scripts/make-app.sh.
The logical window uses the existing native canvas and shares a WKWebView between
the folder grid and the HTML command row. The reference is Pilot 41, which also
uses one WKWebView. This comparison tests the cost of the integration.

## Method

Apple M4 Max, Xcode 27.3, debug probes. Use the WebFileBench fixture with Long
(10,000 images), 14 rolls of 100 images and LOUPE_COMPARE_SHARE pointing to a
mounted SMB directory. Pass --web-file-bench and set LOUPE_WEB_PILOT_FIXTURE,
LOUPE_COMPARE_PROBE=1, LOUPE_COMPARE_ONLY=direct and LOUPE_STRESS=mission.
Use --mission-qa separately to exercise duplicate folders, live toolbar switches,
the overview and a round trip through another controller. The app launch check
also uses --lab-smoke to exercise real viewer command dispatch.

Three alternating direct-launch pairs with an existing catalog. Times in ms are
medians, including scheduling and the 20 ms DOM polling interval. The first local
return interrupts an outstanding remote listing. Picture means a decoded image
in the current generation with matching row count. Verification requires a
non-provisional complete listing without more pages.

| Event | 41 | 46 |
| --- | ---: | ---: |
| First local picture after interrupting SMB | 185 | 190 |
| First picture after resuming SMB | 283 | 261 |
| Verified remote list, 6,089 entries | 465 | 438 |
| Local return dispatch | 39 | 37 |
| First local picture on return | 200 | 192 |

The direct probes passed all six runs. Treat small differences as noise. The
slowest direct verification took 3.88 s. Main-thread dispatch and visible content
latency are different measures. First local picture still exceeds 100 ms.

## Launch Services and memory

Measure launched bundles separately to attribute helper processes by process
responsibility. Sum physical footprint of Loupe, WebContent, Networking and GPU.
One-second samples, 26 seconds per run. Each run starts a new instance. The sample
at 26 seconds is during verification, not steady-state idle memory.

| Sample, MiB | 41 | 46 |
| --- | ---: | ---: |
| Sampled peak | 995.5 | 1071.1 |
| Host near peak | 610 | 619 |
| GPU near peak | 235 | 279 |
| WebContent near peak | 145 | 168 |
| Networking near peak | 5 | 5 |
| At 26 s | 347.2 | 345.1 |

One pair cannot establish a memory improvement. Investigate the transient GPU and
WebContent increase before rolling this out. The last bundle run showed a cached
picture after 171 ms and verified at 29.60 s. Earlier bundle runs exceeded the
45 s verification deadline. A four-second sample of the waiting 44 bundle showed
background directory open calls in the sidebar and cover paths in __open_nocancel.
The first picture does not prove freshness. The source of the system wait remains
unresolved. Recheck an interactive launch against the mounted share.

## Profile and launch checks

Instruments Time Profiler on Xcode 27.3 recorded the debug scenario. The main
thread showed 292 ms (41) and 310 ms (46) inclusive in activateMission with
zero sampled self weight, aggregated over the entire trace. The 46 trace also
ran additional style and duplicate-folder checks. These totals are diagnostic,
not per-switch timings. Use the paired unprofiled numbers above for comparison.

The signed Release app started independently. Its last five-second sample on
Start totaled 270.4 MiB across the host and three WebKit services. This is a
different workload from the 20-tab debug comparison. The sampler in
scripts/mission-memory.py takes a full executable path or --pid, plus --duration
in seconds. Launch through Launch Services so WebKit service ownership can be
attributed. Discard runs with no attributable WebKit processes.

## Regression gates

- MissionRelaunchBench runs in a disposable app identity with a separate store.
  Seed a Start page plus a pinned viewer, switch to labeled mode, quit through
  AppKit, launch again and check the file, pin, style, shared document and Start.
- Browser and viewer share a single view in the window hierarchy. The switch
  test checks object identity as well as the view count. Other plugin surfaces
  can still allocate their own views.
- Finder drag dispatch, full-screen menu behavior and multi-monitor tab dragging
  need manual input checks. Programmatic transfer covers the handoff itself.
- Keep the native fallback until unsupported routes, web process failure,
  inspector and browser recovery can survive its removal. The viewer command
  state still depends on native toolbar controls. Retain regression tests.
- Repeat on the supported Intel baseline. These debug results do not establish
  release timing on Intel.
