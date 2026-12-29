# One-window tab experiment, pilots 38–40

## Scope and reproduction

Debug only. No migration of the release window registry. The control runs the
Pilot 37 native-tab architecture with the same bench driver and the viewer hover
fix. One ViewerWindowController and NSWindow per folder in a native group, one
browser document per controller. This is a new Debug measurement, not a comparison
of Release binaries. The laboratory uses one controller, one window, a fixed list
of 20 folder sessions, one MissionTabStrip and either one or three DirectFolderHost
instances. Each host includes its own BrowserTab, sidebar, header, WKWebView and
source adapters. Thus the experiment changes both AppKit and WebKit ownership.
It cannot assign the whole difference to WebKit.

Use --web-file-bench and the disposable WebFileBench fixture, LOUPE_COMPARE_PROBE=1,
LOUPE_COMPARE_ONLY=direct and LOUPE_STRESS=classic, single, pool or state. Set
LOUPE_LAB_VISIBLE=1 for a foreground run. Set LOUPE_COMPARE_MEMORY=1 for the
post-close sampling interval. Keep measurement and GUI smoke runs separate.
The app identified as local.loupe.tab-lab-40 starts the interactive 3-slot
experiment and uses the sibling worktree's .build fixture. Leave that bundle
inside build. --lab-smoke drives five switches in this bundle. The experiment
is for browsing the lab folders. It is not the regular app. Tab creation,
closing individual tabs, overview, pinning and dragging are disabled in this
fixed deck. It omits tab preview generation, normal per-window viewer commands
and complete routing for plugins. Do not use it as a production browser.

### Session contract

LabDeck.Session retains the folder, browser history and SessionSnapshot.Browser
including the selection bookmark, filter, recursion flag and scroll anchor.
LabTabPool selects stable slots by last use. On a miss the previous physical
slot is rebound, a different location replaces its listing, and the logical
session supplies the new state. A hit simply resumes the existing grid. On
closure, free the slot and tear down the corresponding host. There is no
screenshot overlay. All results require the correct folder, generation, list
size and an image with a nonzero naturalWidth intersecting the viewport.

The eviction replay initially returned to pixel 0. A cached listing can arrive
before the reused page becomes visible. The Debug adapter now reapplies a saved
anchor once the intended collection has rows and is visible. The regression run
restored both selected items, an active kind and name filter and y=2186 at
index 48 after three other tabs. The intervening folders had independent
selection and filter. Per-session sidebar expansion, text editing, focus,
rapid interrupted navigation and arbitrary non-folder surfaces remain unproven.

### Measurements

Apple M4 Max, Xcode 27.3. Each launch visits 20 distinct local folders of
100 synthetic JPEGs each, in order. The persistent catalog and system caches
are warm. The same 1100 × 609 point WebKit viewport is used in all arms.
The 22 switches include nine returns to one of the three most recently used
tabs and thirteen visits outside that set. Hot and cold labels always refer to
this one reference sequence. The single-slot arm rebinds on all 22 switches.
The classic arm retains all tabs. Intervals include polling. DOM readiness does
not establish frame presentation, flicker or absence of stale content in transit.

### Memory

Physical footprint in MiB, one foreground-requested run per arm using an isolated
LaunchServices bundle. The host and all attributed WebContent, GPU and Networking
processes were sampled together roughly every 100 ms. No failed reads in these
three runs. Ready and switched are medians of the first 2.8 seconds of each pause.
After closing is the median 2–10 seconds after the final marker. The measured
peak can miss short spikes. Shared allocations can overlap in the sum. Native
group visibility was mixed during switching, so the ready checkpoint with all
20 folders opened is the primary comparison.

| Architecture | WebContent at ready | All processes | Ready | Switched | Peak | After closing 19 |
|---|---:|---:|---:|---:|---:|---:|
| Pilot 37 architecture | 20 | 23 | 2391.7 | 2557.4 | 3190 | 345.4 |
| One window, 1 view | 1 | 4 | 227.3 | 224.5 | 753 | 231.1 |
| One window, 3 views | 3 | 6 | 392.0 | 383.3 | 1152 | 224.8 |

The three-slot pool used 165 MiB more at ready than a single view. In this
sample the single view reached recent tabs in 33.7 ms and distant tabs in
33.2 ms. Three views yielded 20.0 and 49.7 ms respectively. First startup
varied widely. A single view took 1329 ms for the very first folder on this
launch. The record is insufficient to generalize first-open latency.

### Timing without sampling

Separate foreground-requested launches without Instruments or footprint polling.
One replay per arm. Values are median elapsed ms to the observed image condition,
except the second column (sum of the 20 sequential opening intervals). Each
opening includes constructing a new host if needed. The first viewer controller
and base window were already created in all arms.

| Arm | Open 20 (s) | Last three | Outside last three | All 22 | Main CPU per switch |
|---|---:|---:|---:|---:|---:|
| Classic | 7.54 | 38.40 | 72.57 | 62.04 | 58.16 |
| Single | 1.11 | 33.24 | 34.21 | 33.38 | 18.54 |
| Three | 1.65 | 20.26 | 49.37 | 47.20 | 30.80 |

Both virtual arms reported visible on every observation. The control reported
visible for all 20 openings but only 8 of 22 switches. Do not interpret the
control times as visible frame latency. The single document is a promising
default for this workload. Retaining three is attractive for repeated local
switches. This is a folder-only result, with no cold network, viewer or Intel trial.

### Instruments

Separate Xcode 27.3 recordings used Time Profiler, xctrace show and triage.
Classic reported six microhangs, the virtual arms one each. Native tab insertion
had 1.82 s inclusive main-thread sample weight across the classic launch.
BrowserDocument.load had 318, 19 and 47 ms inclusive in classic, single and
three respectively. Each had zero self samples. Recordings overlapped other
build work. These diagnostics are not the source of the timings above.

### Decision

Keep the release architecture unchanged. Next compare a full session on one
page against an optional warm page, including multi-selection, sidebar expansion,
viewer transitions, keyboard focus and real display timestamps. A single view
still needs isolation from slow data sources. Reusing slots does not by itself
provide fault isolation or guarantee memory savings for large live models.
