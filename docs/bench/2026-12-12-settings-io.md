# Settings activation and persistence

The debug `--settings-reload-bench` workload launches a viewer window with an isolated state database, cache and settings directory. It measures the application delegate after an unchanged return and after an external edit to `loupe.conf` and `input.conf`. It dispatches five quick changes through the native Zoom menu. It also checks that an external edit selects a custom PNG and that removing the setting restores the bundle icon.

Run on the M4 Max with macOS 27.2.1, with the fixture on local APFS. The fixture is generated before the measured startup, so the launch row measures a fresh process with recently created files. Wall time and thread CPU use separate clocks. The activation handler ends once it has requested a settings read and refreshed folder listings. Applying the new settings and notifying observers are measured separately.

| Action | Before, main wall / CPU (ms) | Activation-only, main wall / CPU (ms) | Serial writes, main wall / CPU (ms) |
|---|---:|---:|---:|
| Startup read and parse | 1.641 / 1.357 | 1.055 / 1.046 | 0.966 / 0.964 |
| Return, unchanged | 1.387 / 1.386 | 0.064 / 0.064 | 0.024 / 0.023 |
| Return after external config and input edit | 2.192 / 2.192 | 0.020 / 0.019 | 0.012 / 0.012 |
| Five quick menu actions, range | 1.786–2.057 / 1.772–2.041 | 1.554–4.945 / 1.532–4.902 | 0.193–0.533 / 0.193–0.533 |

Before the change, unchanged activation spent 0.320 ms on detector and config files, 0.646 ms on input, 0.013 ms on applying configuration, and 0.346 ms notifying observers. An external edit raised those figures to 0.339, 0.944, 0.014 and 0.847 ms. A five-second `sample` captured main-thread configuration and detector `open` calls and atomic `renameat` under `Settings.change`.

With activation-only changes, the unchanged return spent another 1.26 ms applying and notifying on the main thread after the worker read completed. The external edit spent another 1.68 ms. The final menu run coalesced five updates into one worker write, taking 2.778 ms wall and 2.492 ms worker CPU. The final value, the manual comment and the effective keyboard mapping were verified together. A four-second post-change sample found the settings file reads and atomic rename under the serial settings worker.

The custom PNG took 1.541 ms to prepare on the worker, 0.122 ms to construct on the main thread, and 1.185 ms to assign as the AppKit application icon. The temporary launch bundle intentionally has no ICNS and exercised the generic system icon fallback. Its worker preparation took 195.064 ms. Main-thread `NSImage` construction took 4.923 ms, and the AppKit icon assignment took 90.227 ms. The activation handler returned in 0.006 ms. Intel timings were unavailable.

The targeted tests gate a read, change the detector preference while a read is pending, gate a write while an unrelated key changes externally, replace the same key twice, reject a read-only file, and drain running and queued writes on quit. The file worker keeps one active operation and the latest pending edits per key. A merge retries when the file changes before the final compare. An external editor can still write independently during the final atomic replacement interval. The explicit input binding editor retains its own `input.conf` write path.

The `--quit-settings` variant sends Command-Q through AppKit after registering a menu action that queues two strip height changes immediately before termination. The process exited and the retained fixture contained the second height and the unrelated manual comment.

With `--quit-settings-read-only`, the first write failed and termination waited at a visible Retry or Quit Without Saving alert. The fixture still held its previous value. Restoring write access and choosing Retry saved the second height, preserved the manual comment and completed the same quit request. Additional tests exercise a Settings zoom stop checkbox against manual tokens and a delayed save that overlaps a detector profile update.
