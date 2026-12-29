# Zoom Lab 7.2 native navigation

## Folder covers

Apple M4 Max, macOS 27.3, arm64 Release. Run the app with
`--native-folder-bench`, an isolated configuration directory,
`LOUPE_FOLDER_COVER_BENCH=1` and `LOUPE_COVER_TEXTURES=native`.
Repeat with `LOUPE_COVER_TEXTURES=legacy` to route the same cover rasters
through BrowserImageStore's JPEG encoder. Each run creates a new local
catalog and 96 directories with three 1600 × 1067 JPEGs in each. The
fixture asks once for each range, then waits for all 16 cards, including
the partially visible last row, without issuing any more requests.
The same Metal atlas is used throughout a run. The check ends at prepared
textures, before drawable presentation. It polls at 16 ms intervals,
so sub-interval differences should be interpreted cautiously.

Five runs per path, alternating order. Times in ms are medians from demand
to all 16 visible textures being ready. Compilation overlapped the last three
pairs. The two paths use different cover transport in this
probe. Both use the same new layout. The baseline also marks its margin
as visible to model the previous request priority.

| Position | JPEG bridge | Direct raster |
| --- | ---: | ---: |
| Initial | 113.24 | 101.91 |
| Middle | 57.81 | 53.28 |
| Bottom | 57.42 | 55.09 |
| Back toward start | 21.79 | 19.85 |
| Return to start | 21.46 | 1.57 |
| Cover JPEG encodes per run | 89–97 | 0 |

All 50 stops reached 16/16. The strongest improvement is on return to an
already visited range. A delayed row requiring another wheel event was
not reproduced in this local fixture. Remote listing, slow volumes and
the final onscreen presentation are separate questions. For the live
window check omit LOUPE_COVER_TEXTURES and use an unlocked display.
The window fixture seeks in both directions and waits at each destination
for presentation of every visible folder, including folder 95.

## Other checks

Use LOUPE_CHAPTER_BENCH=1 for the divider, scroll reversal, sibling
selection and entering the previous folder at its bottom. Use
LOUPE_COLD_OPENING_BENCH=1 to delay the full image reader by four seconds.
The latter checks that a card or the live cover survives beyond both
former deadlines, then verifies actual image presentation and cancellation
of a second pending open. Since 7.3 this probe uses presentation receipts without screen capture.
