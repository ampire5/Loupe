# Director manual navigation and Classic comparison

Measured on Apple M4 Max, macOS 27.3.1 arm64, Swift 6.4.4, debug build.
Use the debug executable with `--photo-transition-bench --director-navigation`
and five PNGs (the four alternate icon assets and the main icon). Use an
isolated LOUPE_CONFIG_DIR, separate LOUPE_GRAIN_PREFERENCES_SUITE and
LOUPE_DETECTOR_PREFERENCES_SUITE, and a visible desktop. The harness enables
Director in that process. It requests a 500 ms dissolve, opens Story with
Quick detail and checks the owner of each presented drawable.

The Single pass also checks wheel navigation during playback, a right-click
pause, an arrow step while paused, Play and a ring step. It waits for the
camera clock to advance after transitions. For fixtures from different
folders, put `smart-zoom=frame` and `cinematic-motion=yes` on separate lines
in the isolated loupe.conf. Each folder change reapplies the zoom profile.
An empty configuration works for copies of the five icons in one folder.
Both runs passed.

Before the change the wheel never set a manual duration in the Story test.
An isolated step, a reversal 300 ms later, a reversal another 100 ms later
and a repeated event all inherited the 500 ms configuration. With the
same timestamps the budgets are 500, 180, 160 and 0 ms. A two-second pause
restores 500 ms. This test checks the requested animation, not display time.

The real window test sends four wheel steps followed by four arrow events,
including a repeat. It waits for each visible target, then sleeps alternately
60 and 260 ms. These intervals include presentation and scheduling jitter.
The starting photo is number 1.

| Input | Target photo | Effect budget (ms) | First presented frame (ms) |
| --- | ---: | ---: | ---: |
| Wheel | 2 | 500 | 86 |
| Wheel | 3 | 0 | 54 |
| Wheel | 2 | 190 | 53 |
| Wheel | 1 | 0 | 54 |
| Arrow | 2 | 199 | 55 |
| Arrow repeat | 3 | 0 | 53 |
| Arrow | 2 | 190 | 102 |
| Arrow | 1 | 100 | 85 |

All eight steps landed on the expected stop without restarting playback.
Three round trips on the first photo measured elapsed time until the
harness observed a visible single page or montage again.

| Round | Classic (ms) | Story (ms) |
| --- | ---: | ---: |
| 1 | 153 | 97 |
| 2 | 66 | 85 |
| 3 | 47 | 68 |

The harness injects the logical inputs. It does not measure physical switch
latency, loading from archives or the perceptual quality of the blend.
