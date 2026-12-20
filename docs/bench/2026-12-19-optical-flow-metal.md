# Optical Flow for photo transitions on Metal

Research for `zoom-navigation`, based on the existing Morph, Dreamy and CrossWarp integration (18300a6). The experiment below measures a standalone search kernel, not the complete transition.

## Algorithm and source

[FidelityFX Optical Flow 1.1.2](https://gpuopen.com/manuals/fidelityfx_sdk/techniques/optical-flow/) is a hierarchical block-matching motion estimator. The SDK 1.1.4 manual describes seven luminance levels, 8 × 8 blocks, an exhaustive search over 256 candidates, vector medoid filtering and propagation to the finer level. It reports a maximum tracking displacement of 512 input pixels. A regional luminance-histogram test suppresses motion on scene cuts. Its final field has one signed integer vector per block.

The [AMD search shader](https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/blob/main/Kits/FidelityFX/framegeneration/fsr3/include/gpu/opticalflow/ffx_opticalflow_compute_optical_flow_v5.h) packs the luminance tile and distributes candidate SADs among 64 lanes, using a packed minimum to select the winner. The [scale shader](https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/blob/main/Kits/FidelityFX/framegeneration/fsr3/include/gpu/opticalflow/ffx_opticalflow_scale_optical_flow_advanced_v5.h) compares four proposed vectors with small patches. These source links refer to current main; pin the SDK release before copying any implementation and retain its [license](https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/blob/main/Kits/FidelityFX/docs/license.md). The local experiment is an independent implementation of the block search.

The separate [FidelityFX Frame Interpolation](https://gpuopen.com/manuals/fidelityfx_sdk/techniques/frame-interpolation/) uses engine motion, depth, optical flow and occlusion handling. Loupe has only the two presented photos. It can derive flow in both directions and approximate visibility using image evidence. This produces motion-aware interpolation of similar photos and controlled dissolves of unrelated ones.

## Mapping to Metal

| Stage | Proposed Metal implementation |
| --- | --- |
| Luma and pyramid | Private R8Uint or R8Unorm textures; prepare matched aspect-ratio screen previews in a common color space; box downsample into distinct mip levels; explicitly order dependent passes. |
| Search | 64 threads per block; cooperatively stage the 8 × 8 reference and halo of the target in threadgroup memory; each thread evaluates several offsets. Start with portable integer absolute differences and packed SAD/index min reduction. Compare vectorized SAD, simd_min, and the shared-memory reduction under GPU capture. |
| Filter | Select a vector from its 3 × 3 neighborhood minimizing total distance to neighbors. Keep separate source and target. Preserve image edges and confidence for final interpolation. |
| Upscale | Double vectors, test four nearby parent candidates against 4 × 4 patches and choose the smallest residual. Use separate textures for each level. |
| Confidence | Retain best and second distinct match, residual, local contrast, validity and forward/backward error; use scene evidence to reduce the effect of ambiguous motion. |
| Composite | RG16Float vector fields (sampleable, in normalized screen units or explicitly scaled from preview pixels) and R8Unorm confidence, bilinear sampling, one full-screen render pass. |

AMD's `msad4` is hardware-specific. The Metal kernel should explicitly load and subtract packed luminance components. Reduce using actual `MTLComputePipelineState.threadExecutionWidth` and `threads_per_simdgroup`, with a shared-memory baseline across devices. [Apple: porting Metal to Apple silicon](https://developer.apple.com/documentation/apple-silicon/porting-your-metal-code-to-apple-silicon), [threadgroups](https://developer.apple.com/documentation/metal/creating-threads-and-threadgroups), [MSL specification](https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf).

Start at 960 pixels on the long side, with enough levels that the coarsest level has useful blocks. Evaluate 480, 960 and 1920 widths, keeping the actual photo aspect ratio. Compare exhaustive search at every level against exhaustive coarse search plus ±3-pixel refinement and subpixel refinement at the finest level. When using reduced refinement, test the loss of large local motion separately. Use preview-pixel units throughout estimation and divide by the preview dimensions when applying the field to the display. In a 960 × 540 preview, one 8 × 8 block corresponds to roughly 51 × 51 display pixels at 6K, so measure fine-detail distortion before deciding whether to raise resolution.

For a field F(A→B) and G(B→A), a correspondence is consistent when F(x) + G(x + F(x)) is small. For frame time t, an initial inverse warp samples A near uv − tF and B near uv − (1−t)G. Since the fields live on their respective source domains, use a small fixed-point inverse refinement or splatting into the intermediate frame for higher accuracy. Modulate warps locally by confidence; blend both samples in linear light, favor the valid sample where the other becomes occluded, and blend the original images where neither match is trustworthy. Handle out-of-bounds explicitly before sampling, and return original A/B at exact endpoints. Mask letterboxing and invalid photo areas so their edges do not seed spurious motion.

For alternative comparison, [Vision VNGenerateOpticalFlowRequest](https://developer.apple.com/documentation/vision/vngenerateopticalflowrequest) offers per-pixel motion for equally sized inputs and is resource-intensive according to Apple. Benchmark one request at a time; it is a useful independent quality reference. MPS Gaussian Pyramid can build a Gaussian pyramid, but a simple box pyramid is closer to the AMD preparation. MetalFX interpolation expects motion and depth from its caller, so it cannot directly infer transitions from two photos. [MPS Gaussian pyramid](https://developer.apple.com/documentation/metalperformanceshaders/mpsimagegaussianpyramid), [MetalFX WWDC 2025](https://developer.apple.com/videos/play/wwdc2025/211/).

## Measured search kernel

MacBook Pro Mac16,6, Apple M4 Max, 36 GB, SIMD width 32. Standalone Swift/Metal executable, compiled with `swiftc -O`; generated deterministic 8-bit textured image translated by (2, 1) pixels. Private pipeline compilation, texture preparation, CPU time and command submission are excluded from GPU time. One compute command buffer per sample, 3 warmups and 10 measured repetitions, no competing app workload controlled. The reduced window is [-3,+2] in each axis; the full window is [-8,+7].

| Preview | Search | GPU median | GPU p90 | Exact vectors in interior |
| --- | --- | ---: | ---: | ---: |
| 480 × 270 | 16 × 16 | 0.109 ms | 0.110 ms | 1856/1856 |
| 480 × 270 | 6 × 6 | 0.032 ms | 0.032 ms | 1856/1856 |
| 960 × 540 | 16 × 16 | 0.402 ms | 0.443 ms | 7788/7788 |
| 960 × 540 | 6 × 6 | 0.133 ms | 0.179 ms | 7788/7788 |
| 1920 × 1080 | 16 × 16 | 2.566 ms | 6.285 ms | 31654/31654 |
| 1920 × 1080 | 6 × 6 | 0.536 ms | 0.608 ms | 31654/31654 |

Reproduce with `swiftc -O scripts/optical-flow-search-probe.swift -o /tmp/loupe-flow-probe && /tmp/loupe-flow-probe` on a Mac with Metal access. The synthetic fixture, integer-only search, CPU readback after completion, and simple tie handling belong to the benchmark. Production would use a GPU-only chain and a deterministic center-biased tie rule. The probe validates one search pass in one direction. It does not measure pyramid generation, bidirectional consistency, filtering, warping, end-to-end delay or realistic quality. Repeat on Intel and under concurrent display rendering before setting production tuning constants.

Analytically a full 960 × 540 search examines about 133 million pixel comparisons at the finest level per direction, rather than ~531 million for 1920 × 1080. A complete pyramid adds approximately one third; two directions approximately double that. At 960 × 540 two R8 pyramids occupy about 1.32 MiB before alignment; two finest RG16Float fields total roughly 64 KiB (120 × 68 blocks per field). Allow extra scratch for intermediate levels, candidates, masks and alignment. Measure actual `allocatedSize` and current allocated memory. The existing 6K pair of BGRA8 surfaces can already use about 162 MiB, so reuse them and avoid a third full-size color texture.

## Loupe integration and validation

`PhotoTransitionRenderer` already retains one verified outgoing frame and allocates one incoming surface for two-image effects. `RenderLoop` renders incoming pages into that surface before the composite. `LoupeRender` should own optical-flow preparation/pipelines and fragment composition; generation and readiness belong to the existing transition renderer. Follow [architecture.md](../architecture.md#photo-transitions).

1. Compile compute and composite pipelines off the render thread as existing `PhotoPort` pipelines do. Build a bounded pair of previews from the first valid outgoing/incoming draw. Freeze the incoming geometry and colour state for analysis; if they change, retire the old result or use dissolve. Do not re-estimate for every display tick.
2. Submit at most one pair of analysis work, on a bounded command buffer or staged buffers; avoid waiting on the render/main thread. Render an initial outgoing frame while preparation is pending, then start transition time when a matching result is ready. If the preparation exceeds the available frame/interaction budget, choose dissolve without later switching to flow mid-animation. Keep the completed field immutable as long as its inputs remain compatible.
3. Reuse the existing generation checks, interruption, Reduce Motion, memory pressure, output geometry and presentation retry handling. Completion for a retired generation must release its resources but never publish a field to a different pair. Do not enqueue superseded analyses when navigation cadence suppresses animation.
4. Once active, each tick needs the existing two input surfaces, final vector/confidence textures and one composite pass. Finish with the ordinary new photo, including normal cache refinements and a positively presented receipt.
5. Validate exact integer shifts, fractional shifts, identity, odd dimensions, edge motion, rotation/scale, camera translation, occlusion, textureless areas, exposure differences and unrelated photos. Compare CPU reference SAD/medoid, vector error, endpoints and temporal stability. Visually compare normal dissolve, Morph and Optical Flow on a small neutral real-photo corpus.
6. Extend `--photo-transition-bench` for first-presentation latency, prepare p50/p90/p99, per-pass GPU time, dropped frames, allocation peak, interruption and quiet-at-rest at ordinary and 6K backing sizes. Measure manual navigation and slideshow on Apple silicon and Intel. Initial engineering target is under one display interval for analysis at ordinary resolution, with preparation excluded from recurring per-frame cost. Derive final limits from those measurements.

The evidence supports implementing the full Metal pipeline in a small experimental style, then tuning it using real photo pairs. For adjacent unrelated photos, confidence-controlled dissolve will often be the intended result; for related shots, optical flow can preserve object correspondence through the transition.
