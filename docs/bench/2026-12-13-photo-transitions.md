# Photo transitions

Loupe debug on an M4 Max Mac, arm64, macOS 27.2.1, with a 2× backing scale. The native transition bench used generated Display P3 and sRGB JPEG and JPEG XL files and a PNG with alpha. The timed pair used two Display P3 JPEGs. The bench recorded actual drawable presentations, main-thread action CPU, GPU time and allocated Metal memory.

| Drawable | Effect | First visible p50 / p90 | Main CPU p90 | GPU p90 | Allocation delta |
| --- | --- | ---: | ---: | ---: | ---: |
| 1880 × 1216 | Off | 57.25 / 66.57 ms | 1.55 ms | 1.29 ms | 0 MiB |
| 1880 × 1216 | Dissolve | 64.14 / 80.95 ms | 1.53 ms | 1.12 ms | 9 MiB |
| 1880 × 1216 | Short Slide | 57.70 / 80.84 ms | 1.60 ms | 1.09 ms | 9 MiB |
| 6016 × 3132 | Off | 107.25 / 115.79 ms | 2.73 ms | 10.63 ms | 0 MiB |
| 6016 × 3132 | Dissolve | 107.22 / 117.81 ms | 1.59 ms | 11.45 ms | 72 MiB |
| 6016 × 3132 | Short Slide | 65.69 / 117.77 ms | 1.62 ms | 10.80 ms | 72 MiB |

`Loupe --photo-transition-bench FILE FILE FILE [FILE …] [--six-k]` runs eight photo changes per style in both directions. It also checks direct navigation, profile mismatch, Reduce Motion, window resize, pressure, rapid reversal, and a quiet render loop after settling. The 50-event replay ended with a process footprint delta of 0 MiB in both runs. These are measurements from the X2 checkout before shared integration.

The integrated replay used one folder for all fixtures so folder settings and directory reads would not affect the timed steps. The first-visible p90 was 85.42 / 95.69 / 96.81 ms in the ordinary window and 119.67 / 119.84 / 116.38 ms at 6K, in Off, Dissolve and Short Slide order. The highest main-thread action p90 across both runs was 3.62 ms. Effects used about 9 MiB in the ordinary window and 72 MiB at 6K. The 50-event process footprint delta was 9 MiB in the ordinary window and 0 MiB at 6K. Use a disposable configuration and detector preference suite for test runs.

The integrated history bench also used an on-disk Dissolve setting, real keyboard input and matching timestamps for a visible intermediate frame and the stored visit.

Dissolve blends in linear light. Short Slide eases in and out at the ends. Compatible frames reuse one optional surface at the drawable size. When the effect is off or interrupted, the next usable frame takes the ordinary rendering path. The current photo can register as viewed when it contributes visible pixels on a positively presented drawable.
