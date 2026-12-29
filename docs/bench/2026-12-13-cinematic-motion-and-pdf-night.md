# Cinematic motion and protected PDF reading

Tests ran in native AppKit windows on an Apple M4 Max running macOS 27.2.1, with 2× backing scale. The fixture photos and PDFs were generated for the bench. Keyboard, mouse and filmstrip events were delivered by AppKit.

## Cinematic motion

The local C1 bench observed an unblended Fit drawable before camera movement. Cached and delayed subject results reached the same composition. Explicit framing persisted and an ordinary cut carried the pre-camera framing. The same-index filmstrip event cancelled the route once and the renderer returned to idle. The main-thread CPU time was 0.880 ms for the explicit preview and 9.971 ms for the photo step in this run.

The integrated replay used the production Metal receipt. The explicit preview used 0.588 ms of main-thread CPU and the photo step used 11.106 ms. At 6K the mixed-mode transition benchmark reproduced an approximately 333 ms worst first-visible sample with the transition effect Off. The trace showed an existing Auto SmartZoom subject wait of about 200 ms, followed by drawable presentation. The waiting path is unchanged from the previous integration. The timed main-thread p90 remained under 13 ms on all three 6K effect paths.

## Protected PDF night reading

The local P7 bench measured 0.160 ms of main-thread CPU to select Protect Photos. Page classification returned 12.074 ms after pressure cleared. At the sampled points the original Dark Paper changed grayscale photo components by up to 119, measured in 8-bit RGB. Protected mode changed them by 0. The independent photo window had 0 component delta while the PDF changed modes on the same display. Steady-state samples with and without preview backing were equal. The bench also verified cancellation, independent reader modes, saved-mode restoration and identical PNG exports.

The classifier has one shared in-flight inspection and one latest eligible request. The small local fixture exercised text, vectors, a grayscale image, a scanned page, a mixed spread, and a Form with internal drawing. A page outside the inspection limits or with uncertain content keeps its original colors in the protected mode.

The integrated PDF and photo windows were both visible on one display. The photo window again had 0 component delta. Protect mode used 0.155 ms of main-thread CPU and classification returned 11.107 ms after pressure cleared.
