# Automatic zoom on enlarged photos

On an Apple Silicon Mac (T6041, arm64, optimized Swift), compare 22 system
account pictures from Animals, Nature and Flowers with reduced copies
restored to the original width. Use square device RGB bitmap contexts,
Core Graphics high quality interpolation on both draws and integer division
for the smaller width. The control uses two draws at the original size.

Sample a 3 × 3 grid at 30%, 50% and 70% of each dimension. For each center,
read five 32 × 32 patches, one centered and four offset by 10% of the width
along either axis. Count regions with strength at least 0.70, where Normal
allows the clean zoom ceiling, out of 198. These counts describe the score
before projection onto the display. Actual framing also depends on cell
size, requested zoom and available margins.

| Reduction factor | Previous | With enlargement checks | Including weak transitions |
| --- | ---: | ---: | ---: |
| Original | 178 | 171 | 169 |
| 2× | 198 | 28 | 6 |
| 3× | 198 | 38 | 5 |
| 4× | 198 | 44 | 6 |

Requiring three informative patches instead of two retained five more
original regions at the clean ceiling (171 vs 166), at the cost of 16 more
2× regions passing (28 vs 12). Prefer preserving low-texture subjects when
the evidence is sparse. This small calibration set does not measure
performance on generative upscales or predict subjective crop preference.

## Large JPEG XL sources

Measured on T6041, arm64, debug build using 23 network-hosted 14,748 × 9,828
JPEG XL files in both orientations. The optional read-only catalog replay
used a 6144 × 3456 screen and Study detail. No sample media is required
by the automated tests.

Of 123 targets, the previous native probe marked 121 as sparse. No catalog
preview crossed the guard threshold. In a separate replay at the sequence
renderer’s 8192-pixel long edge (56% of original), the updated probe found
38 soft targets. For 84 candidate inspection cells projected using standard
slots, 14 crops widened relative to the thumbnail-only calculation. This
comparison assumes the texture is ready before entering the stop. It
does not count live presentations or measure subjective sharpness.

The probe accepts a reduced image only down to half size. It ignores periodic
grid defects at that scale as resampling can introduce them. When normal
edges are absent, a 32 × 32 patch has 1536 horizontal and vertical pairs at
each distance. Requiring a mean eight-pixel difference of at least 1.5 codes
and a four-pixel increase of at least 1.8× over adjacent pixels distinguished
weak transitions from flat fields and fine noise. See NativeDetailTests.

The one-file case in the debug photo transition bench with the decode-settle
option requests 1920 pixels. Sampling the previous path showed time in
CMPhoto and AppleJPEGXL. All 23 files had a DC preview with a long edge
of 1844 pixels. The navigation pass accepts a DC level between seven eighths
and the full requested edge, with ordinary refinement afterwards.

| First preview through texture creation | Three runs in ms | Median in ms |
| --- | --- | ---: |
| ImageIO | 800, 794, 794 | 794 |
| JPEG XL DC | 226, 239, 214 | 226 |

The numbers exclude indexing, presentation and final refinement. Larger
requests still use the existing decoder. The benchmark does not establish
a reduction in their latency.

## Two-axis guard

Replay fixed inspection geometry with Normal, a 150% ceiling, 6144 × 3456
backing pixels and 0.1134 mm per pixel. Count a quality restriction only
when the adjusted zoom falls below the manual-only result by more than
0.001 in scale. The preview column uses an 8192-pixel long edge when the
source is larger. These counts describe proposed cells with evidence
available before presentation. Replanning can change the proposals.

| Sample | Cells | Quality, original | Quality, preview | Manual only, original |
| --- | ---: | ---: | ---: | ---: |
| Six high-resolution sets, 172 sources | 970 | 141 | 103 | 10 |
| Large JPEG XL, 23 sources | 84 | 14 | 10 | 0 |

A separate 9 × 9 target grid measured supported edge widths on the first
sample. The sharp subset requires at least 15 measured tiles, 12 strong
edges at most 2.5 pixels wide and median width at most 2.4 pixels.
Of 171 such cells, quality restricted nine previously and zero now.
One reached the manual ceiling. Of 141 quality restrictions, 43 had
broad edges and 98 were inconclusive. These are calibration results,
without a held-out set or human labels. The JPEG XL replay lacks the
independent edge measurements.

A trial giving weak transitions 0.48 support and defects a 1.45 scale
penalty restricted 124 inconclusive cells. At 0.40 and 1.38 the count
fell to 98 while retaining 14 original JPEG XL restrictions. Reduced
samples project broad transitions back to source pixels and supply no
evidence about native noise.

On T6041, optimized Swift, three passes over 1,254 resident patch groups
took 283 µs median and 328 µs p95 per subject (thread CPU time, packed
rows, excluding decode and Metal transfer). The existing single probe
worker checks foreground activity between subjects.
