# Recent and scan fit

Loupe debug on an M4 Max Mac, arm64, macOS 27.2.1. The display reported 3072 × 1728 points with a 2× backing scale. The PDF reader reported a 940 × 658 point content layout. The native benches dispatch synthetic input through the AppKit window. Main-thread figures use `CLOCK_THREAD_CPUTIME_ID`. Raster availability and presentation times use elapsed time.

## PDF scan fit

`Loupe --pdf-bench FILE --scan-margin-fit` reads ten synthetic raster pages with light and dark paper, thin marginal notes, an edge page number, a cover, a sparse page and a rotated diagram.

| Check | Integrated result |
| --- | ---: |
| Three cold page samples available | 150 ms elapsed |
| Explicit Fit Width after samples arrived | 1.411 ms main CPU |
| Slowest of 36 warm Previous and Next actions | 2.870 ms main CPU |

Warm navigation traversed the document in both directions before and after preview eviction. Similar text pages stayed within 4% scale. Late sample delivery preserved the current fit, a manual 300% view and the reading anchor. The native bookmark bench also ran against the raster fixture.

The focused PDF tests exercise a thin line that disappears at 2048 pixels and reappears when the source raster is read at its native resolution. The fit includes that line. Oversized and uncertain scans use the full crop box. A bounded Core Graphics operator scan checks placement before source verification. Verification reuses a tile buffer of at most 512 × 512 pixels. Ordinary vector pages retain their own fit.

## Photo transition input

`LOUPE_PHOTO_TRANSITION_TRACE=1 LOUPE_DEBUG=1 Loupe --long-image-bench SCAN NORMAL PANORAMA` traces the replacement of an eligible image. The trace confirmed eligible keyboard handoff and instant cuts for held input. The history bench separately confirmed only two presentations after a jump from photo 001 to 100. Actual transition effects are exercised by the renderer bench when enabled.

## Recent

`Loupe --recent-resume-bench FIRST LAST PDF` opens two independent AppKit windows. Opening Recent used 35.337208 ms main CPU in the first window and 19.243875 ms main CPU in the second. Continue from First Unseen used 0.071875 ms main CPU before the asynchronous listing and history lookup.

The windows show the same recent photo and PDF cards. Photos 001 and 100 count as two confirmed views, and ordinary activation opens 100. One photo added through the watched directory increases the coverage total and arrival count despite its older modification date. A deletion keeps the remaining count accurate. The explicit unseen action opens 002. Once its full list arrives, the saved position is 2/100 and stays visible with Stale when the folder becomes unavailable. Removing the card keeps it out of the listing.
