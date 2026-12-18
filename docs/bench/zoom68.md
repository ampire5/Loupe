# Zoom Lab 6.8 window checks

Release on Apple M4 Max with an active 60 Hz display. The lab uses the matching
HomeScreenKit branch at fb38ec8. Launch the lab with --native-folder-bench,
LOUPE_TRACE59=1 and an isolated configuration. The fixture creates 260 local
JPEGs, with an in-memory thumbnail store. It checks window focus, sidebar
search, collapse, resize, scrolling, selection, three open/return cycles and a
Start round trip. Local folders must issue zero web range requests.

## Presentation experiments

Three launches per row, 18 flights each. Sort positive presented timestamps
within each trace and count adjacent gaps above 20 ms. First frame is the
median opening value reported by the fixture in milliseconds. The override
is LOUPE_FRAME_LATENCY. Changes in compositor scheduling can dominate a short run.

| Build | Latency | Long gaps / intervals | Worst ms | First frame ms |
| --- | --- | ---: | ---: | ---: |
| 6.7 | default | 9 / 287 | 66.7 | 79 |
| 6.7 | 1 | 11 / 283 | 50.0 | 78 |
| 6.7 | 2 | 2 / 295 | 50.0 | 72 |
| 6.8 pilot | default | 2 / 294 | 50.0 | 77 |
| 6.8 pilot | 2 | 2 / 290 | 50.0 | 78 |
| 6.8 final | default | 2 / 294 | 33.3 | 76 |

Keep the system latency. The improvement with 2 on the earlier build did
not repeat on the pilot. An explicit presentAtTime experiment raised
CAMetalDrawableInvalidOperation with CAMetalDisplayLink and was removed.
The pilot includes several changes, so the table cannot isolate the effect
of retaining a drawable. It does not measure optical flicker.

## Switching folders

Alternate between two tabs with 260 and 16 photos, measuring synchronous
main-thread CPU through layout with CLOCK_THREAD_CPUTIME_ID. Wait for a new
frame and thumbnail demand between switches. The same panel and controls
must remain mounted, visible and backed by a confirmed frame.

| Final launch | First switch ms | Subsequent switches ms |
| --- | ---: | --- |
| 1 | 18.23 | 26.34, 22.34, 31.88, 27.69, 29.68 |
| 2 | 18.30 | 28.20, 30.79, 25.86, 28.14, 31.17 |
| 3 | 14.46 | 17.20, 22.87, 23.64, 22.70, 23.24 |

The CPU measurement excludes asynchronous listing and display wait.
The test reuses the existing 180 ms hold limit. The limit prevents a
disconnected share from leaving old content interactive or indefinitely
visible. Network shares, variable refresh displays and very large photos
require separate checks.

## Documents

The window fixture creates a three-page PDF in a separate directory,
opens it directly, moves to page two, visits Start, restores the document,
browses its parent and reopens its grid card. The reader must be mounted
without the browser cover and with the expected page and document URL.
Finally alternate directly between the photo and document viewers. The
browser must remain hidden and the photo surface must be visible again
when returning from PDFKit. All three launches passed.
