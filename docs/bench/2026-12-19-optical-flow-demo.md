# Optical Flow Lab prototype

Standalone AppKit/Metal experiment for evaluating transitions between files in a chosen folder. Build and open with `scripts/build-optical-flow-demo.sh`. The optional argument is an application bundle output path.

- Choose Folder selects a directory and lists its immediate image files in natural filename order. ImageIO decodes the first image of each file, applies orientation and fits the image to a 1920 × 1080 sRGB canvas. This prototype uses a fixed 16:9 canvas, including black bars when needed.
- Previous/Next selects adjacent photo pairs. Space or Replay animates the pair. Drag the progress slider to compare intermediate frames. Choose Optical Flow, Dissolve, Morph, or Optical Flow · Raw from the same pair.
- Optical Flow estimates both directions, filters outliers and reduces warping for inconsistent or low-confidence matches. Raw exposes unrestricted estimated motion. Adjust Warp to exaggerate or attenuate perceived motion. Analysis resolution and transition duration are selectable.
- Work runs only when opening a pair or changing analysis resolution. The current pair remains on screen during loading; a timer runs only during replay. No source photo is modified.

Implementation uses a 64-lane portable SAD search, full coarse search, compact finer-level search, median-like vector filtering, and three inverse-warp iterations in the final fragment. It is a FidelityFX-inspired experiment rather than a complete port of AMD's implementation. The estimate is integer-pixel at analysis resolution. No scene histogram, dedicated inpainting, subpixel estimation or finer-level four-parent search is implemented yet.

Run `Optical Flow Lab.app/Contents/MacOS/OpticalFlowLab --self-test` from a terminal with GPU access. On M4 Max the full bidirectional 960 × 540 analysis took 0.60–1.31 ms across two initial runs, with 7068/7068 interior synthetic blocks within two pixels of the expected motion. The composite passed exact endpoint checks and differed from dissolve in 1,855,629 pixels on the synthetic pair. A separate run decoded two repository PNG files, measured 0.54 ms GPU analysis and 38 ms total pair preparation, and verified exact endpoints. These are initial local checks, not production frame-pacing or real-photo quality measurements. Use the app to evaluate direct photo pairs.

## Resolution and rendering cost

Follow-up measurement on Apple M4 Max, using the same synthetic textures and current prototype, with a complete bidirectional estimation in each command buffer. Four warm-up rounds, 16 measured rounds interleaving the four resolutions. GPU timestamps include compute passes but exclude image decoding and CPU preparation. The desktop was active and other workloads were not controlled.

| Analysis resolution | GPU median / p90 |
| --- | ---: |
| 480 × 270 | 0.404 / 0.656 ms |
| 960 × 540 | 0.743 / 1.658 ms |
| 1440 × 810 | 2.187 / 6.777 ms |
| 1920 × 1080 | 3.134 / 9.190 ms |

An offscreen composite of the same pair at 50% progress, using the 960-pixel flow, 2 warmups and 10 samples per mode, gave the following GPU medians. These vary with GPU scheduling and include the rendering pass only.

| Output resolution | Dissolve | Optical Flow | Optical Flow Raw |
| --- | ---: | ---: | ---: |
| 1920 × 1080 | 0.079 ms | 0.414 ms | 0.282 ms |
| 3840 × 2160 | 0.478 ms | 1.540 ms | 1.764 ms |
| 6144 × 3456 | 0.973 ms | 3.288 ms | 1.270 ms |

Analysis is done once for the pair and resolution. Duration controls the number of composite frames, roughly 18 at 300 ms or 120 at 2000 ms at 60 Hz. Actual presentation count depends on the display and scheduling. Allocation size is independent of duration. Suggested evaluation starting point on M4 Max is 1440 pixels; 960 pixels remains a conservative default. Raw bypasses the confidence and color-similarity attenuation in the fragment, preserving much more deformation, including uncertain motion. A future variant can retain Raw's expressive movement while suppressing only extreme local outliers and protecting boundaries.

## Smooth Raw variant

Initial visual feedback favored Raw because the confidence-attenuated mode produced discontinuous-looking movement and strange intermediate artifacts. In the original shader, confidence depends on the reprojected sample position, which changes with progress; it affects both displacement and blending, so the apparent motion can change sharply during the transition.

Smooth Raw (mode 4, default in the second app) retains both estimated fields and adds a weighted 3 × 3 smoothing pass once per pair. It evaluates the motion field at the fixed screen position, applies a small confidence correction and a soft boundary guard only to the displacement, and uses an eased, continuous motion trajectory for both photos. It avoids computing confidence at moving sample positions and repeatedly feeding warped coordinates back into the vector field. This is a deliberately artistic variation; fixed screen-domain vectors may be less geometrically accurate under complex motion. The original Raw, confidence-attenuated Optical Flow, Dissolve and Morph remain available for comparison.

M4 Max synthetic check at analysis width 960: full pair GPU 0.57 ms, 7068/7068 blocks within two pixels, exact Smooth Raw endpoints, and 1,902,978 midpoint pixels differed from dissolve by more than four levels (raw: 1,918,140). Real-photo visual assessment remains the purpose of the prototype.

## Adjustable smoothing and bidirectional playback

Lab 3 exposes Smoothing (0–200%) in Raw and Smooth Raw. Zero samples the original estimated field, 100% samples the existing weighted 3 × 3 pass, and 200% samples a second pass. Intermediate values interpolate fields in the render shader, with independent presets for Raw (0%) and Smooth Raw (100%). Fields are prepared once and the slider can be changed at any playhead position without restarting analysis. Smooth Raw still uses its stable screen-domain trajectories and soft edge guard at zero smoothing.

Navigation now uses the visible position within adjacent pair A/B. Right advances toward B, left toward A. At an endpoint the next pair loads so the visible photo is retained as its start, and an in-progress direction change plays from the current fraction. Replay follows the last direction. The original prototype instead always played a selected pair A to B even when moving left.

The self-test exercises eight navigation cases (forward, backward, reverse mid-animation and folder boundaries), confirms the synthetic translation, tests exact Smooth Raw endpoints, and checks that 0% and 200% smoothing render different intermediate frames. M4 Max: 7068/7068 correct interior blocks; all checks passed. The two initial full-analysis timings varied from 1.35 to 8.85 ms under active desktop workloads, so repeat controlled timings before tuning production budgets.

## Three independently switchable improvements (Lab 4)

All three enhancements default off so the previous experiment is directly comparable. Checkboxes are enabled in Smooth Raw, Raw and Optical Flow. The smoothing slider now also works in ordinary Optical Flow, whose default is zero.

- Adaptive smoothing replaces the ordinary three-by-three weighted average with an image- and motion-guided filter. It attenuates mixing across local luma and vector discontinuities. Its effect is visible when Smoothing is above zero. The two passes still correspond to 100% and 200%.
- Subpixel refinement searches the 3 × 3 neighborhood around the final filtered integer match, then estimates fractional displacement from a quadratic fit to the neighboring SAD scores. Flat or non-local minima retain integer offsets. The refined motion field is kept separate from the original.
- Occlusion handling estimates visibility from forward/backward vector inconsistency and image boundaries, then softly changes the contribution of the two warped colors. Its maps remain fixed throughout the animation, and it never changes motion amplitude. This is a two-image visibility heuristic; it does not reconstruct actual depth or inpaint newly revealed content.

All motion variants, their standard/adaptive smoothing levels and two-direction visibility maps are prepared once on the worker queue in the same GPU command buffer. Changing checkboxes or smoothing at any progress selects textures/fragment parameters and requests a redraw. At 960 × 540, the retained 20 RGBA16Float fields plus four R16Float visibility fields contain about 1.3 MiB of texel data before allocation alignment. A 1920 × 1080 analysis roughly quadruples their size. No per-toggle image decoding or compute dispatch is introduced.

The final M4 Max GPU synthetic check passed all eight navigation cases, exact endpoints and 7068/7068 interior blocks for the integer translation. On a fractional translation with an independently moving foreground rectangle at 960 × 540, the midpoint changed independently in 252,387 pixels for adaptive smoothing, 334,921 for subpixel and 100,172 for occlusion (430,612 with all three). A separate pure fractional translation reduced mean endpoint error from 3.158 to 2.903 analysis pixels. Full pair preparation with all variants recorded GPU times of 0.90 and 5.27 ms for two fixtures on the active desktop. These checks validate the mechanism; visual quality and production performance still need evaluation on real photographs.

For natural interpolation of closely related photos, start with Raw, analysis 1440 or 1920, warp 100%, smoothing 70–100%, all improvements enabled, and 600–800 ms. Raw's iterative sampling is closer to physical motion; Smooth Raw is an alternative for difficult pairs that benefit from stable fixed trajectories. For dissimilar photographs, consider Smooth Raw with 100–150% smoothing and 800–1200 ms, then reduce warp for excessive stretching. The best duration depends on the actual scene change. The underlying 2D flow cannot infer semantically correct motion or newly revealed content from unrelated stills alone.
