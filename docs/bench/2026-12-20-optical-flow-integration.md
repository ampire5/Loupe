# Optical Flow photo transitions

M4 Max, Loupe debug, 1880 × 1216 drawable, 60 Hz. Three generated sRGB PNG files depicting a moving subject were opened through the real AppKit viewer with Cinematic Motion disabled. Both styles used the 1920-pixel longest-side setting (capped to the actual drawable), 100% warp, adaptive smoothing, subpixel refinement and occlusion handling. Smooth used 100% smoothing and Raw 80%; both used the 600 ms default.

| Style | Presented intermediate frames | Last fraction | Input to first visible intermediate | Initial draw and analysis GPU | GPU frame p50 / p90 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Smooth | 33 | 0.972 | 346 ms | 14.75 ms | 0.19 / 1.09 ms |
| Raw | 33 | 0.972 | 314 ms | 8.04 ms | 0.47 / 1.34 ms |

These are single cold-pair runs with active desktop workloads. Input-to-visible time includes the source handoff, image decode, residency and drawable scheduling. For Smooth, the replacement intent was renderable about 214 ms after the input; optical flow analysis occurred only on the first replacement draw. Initial GPU times include page drawing and the analysis/composite chain. Subsequent ticks reused the immutable incoming surface and flow maps. Both runs presented a sharp ordinary terminal frame, resolved the visit and passed the configured-step bench. These timings are initial M4 Max measurements and do not establish performance on Intel or at 6K.

Reproduce with `LOUPE_CONFIG_DIR` pointed at an isolated configuration containing `photo-transition=optical-flow-smooth` (or `optical-flow-raw`) and `cinematic-motion=no`, and run `Loupe --photo-transition-bench FILE FILE FILE --configured-step`. The test suite also renders both effects on odd-sized textures, validates the exact endpoints and compares a midpoint with dissolve.
