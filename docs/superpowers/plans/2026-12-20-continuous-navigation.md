# Continuous navigation implementation plan

**Goal** Keep the current photograph recognizable through fast browsing, grid return and interrupted gestures.

**Base** Loupe `10c7915`, HomeScreenKit 0.20.0. Work on `continuous-navigation`. Read AGENTS.md and docs/architecture.md first. Resume at the first unchecked item. Commit each verified stage separately and keep measurement limitations in the bench report.

## P0 · Measure and remove navigation stalls

- [ ] Add a repeatable `--native-folder-bench --navigation-probe` window replay in NativeFolderWindowBench. Use generated photos, measure admitted steps, actual photo presentations, input CPU and return to a confirmed hit map. Check a nearby destination and one beyond the original viewport.
- [ ] Profile the baseline with sample. Separate input time, presentation and animation duration. Change a measured cost, rerun the same replay and document the result in docs/bench/2026-12-20-continuous-navigation.md.

## P0 · Return to the current photograph

- [ ] Reproduce opening A, browsing to B and returning. Validate B by stable identity, active listing and confirmed viewport. Preserve the scroll position when B is visible.
- [ ] Prepare an offscreen B through NativeFolderPresentation and Native55. Use the destination frame and texture together in ZoomTransit. Handle missing images, filters, changed geometry, Reduce Motion and delayed reads without waiting on the main thread.
- [ ] Verify same-card, adjacent and distant returns through presentation receipts and cancellation tests.

## P0 · Interrupt transitions

- [ ] Reverse from the last presented progress. Exercise return during opening, reopen during return, photo steps, zoom and pan. Reject late callbacks on tab changes, hide and close.
- [ ] Check bounded work, return clock cleanup and input after interruption. Run rapid pairs, cold opening and the core suite. Update the architecture map and compare measurements.

## Next stages, in order

- [ ] P1 · Temporary high-resolution photo preview from the grid. Release restores the original viewport. Explicit open commits the visit.
- [ ] P1 · Continuous semantic zoom between photo, neighbors, folder and parent with pointer anchoring and reversible soft detents.
- [ ] P2 · Wipe, blink and difference for two images or two treatments of one image.
- [ ] P2 · Interactive folder covers with cache-only hover and explicit deeper loading.
- [ ] P2 · Spatial tab previews with bounded resources and no idle rendering.
- [ ] P3 · Contact sheet and non-destructive shortlisting.

No magnifying-glass feature. Keep the existing high-performance zoom and pan. Future stages each need a measured baseline and their own implementation checklist.
