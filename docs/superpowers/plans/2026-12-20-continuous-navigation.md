# Continuous navigation implementation plan

**Goal** Keep the current photograph recognizable through fast browsing, grid return and interrupted gestures.

**Base** Loupe `10c7915`, HomeScreenKit 0.20.0. Work on `continuous-navigation`. Read AGENTS.md and docs/architecture.md first. Resume at the first unchecked item. Commit each verified stage separately and keep measurement limitations in the bench report.

## P0 · Measure and remove navigation stalls

- [x] Add a repeatable `--native-folder-bench --navigation-probe` window replay in NativeFolderWindowBench. Use generated photos, measure admitted steps, actual photo presentations, input CPU and return to a confirmed hit map. Check a nearby destination and one beyond the original viewport.
- [x] Profile the baseline with sample. Separate input time, presentation and animation duration. Change a measured cost, rerun the same replay and document the result in docs/bench/2026-12-20-continuous-navigation.md.

## P0 · Return to the current photograph

- [x] Reproduce opening A, browsing to B and returning. Validate B by stable identity, active listing and confirmed viewport. Preserve the scroll position when B is visible.
- [x] Prepare an offscreen B through NativeFolderPresentation and Native55. Use the destination frame and texture together in ZoomTransit. Handle missing images, filters, changed geometry, Reduce Motion and delayed reads without waiting on the main thread.
- [x] Verify same-card, adjacent and distant returns through presentation receipts and cancellation tests.

## P0 · Interrupt transitions

- [x] Reverse from the last presented progress. Exercise return during opening, reopen during return, photo steps, zoom and pan. Reject late callbacks on tab changes, hide and close.
- [x] Check bounded work, return clock cleanup and input after interruption. Run rapid pairs, cold opening and the core suite. Update the architecture map and compare measurements.

## Follow-up · Photo transitions

- [x] Preserve the last presented live frame on grid opening. Keep Off first.
- [x] Check Adobe RGB transfer tables and equivalent ICC tags with paused arrow steps.
- [x] Expose debounce and resume intervals, folder toggle Y and global save Shift-Y. Verify saved settings while both off and on.

## Handoff

See the [replay procedure and results](../../bench/2026-12-20-continuous-navigation.md).
The baseline with instrumentation is `1d816fd`. The tested P0 implementation is
`2eb4df5`. Preserve AppKit toolbar and tab ownership and the single Metal
drawable shared by the viewer and grid. Rerun the navigation probe before
changing transition behavior. Input CPU improved in Release. Input-to-photo
latency is still around 64 ms on the tested display. Offscreen returns use
about 129 ms to the first reverse drawable and 397 ms through final presentation.

For the first P1 prototype start at NativeFolderPresentation.pick55, Native55's
confirmed hit map, ViewerView and ZoomTransit. Keep preview ownership separate
from a committed ViewerSession visit. Verify release, Escape, tab switching,
late cache completion, focus loss and no writes to Recent or folder position.
Do not reserve a gesture until checking the active input bindings. Measure
hold-to-first-frame and release-to-grid before choosing the interaction.

## Next stages, in order

- [ ] P1 · Temporary high-resolution photo preview from the grid. Release restores the original viewport. Explicit open commits the visit.
- [ ] P1 · Continuous semantic zoom between photo, neighbors, folder and parent with pointer anchoring and reversible soft detents.
- [ ] P2 · Wipe, blink and difference for two images or two treatments of one image.
- [ ] P2 · Interactive folder covers with cache-only hover and explicit deeper loading.
- [ ] P2 · Spatial tab previews with bounded resources and no idle rendering.
- [ ] P3 · Contact sheet and non-destructive shortlisting.

No magnifying-glass feature. Keep the existing high-performance zoom and pan. Future stages each need a measured baseline and their own implementation checklist.
