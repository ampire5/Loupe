# Redundant filesystem probes

Apple M4 Max, macOS 27.3. Three existing SMB folders containing 101, 97 and
89 images were read with a standalone optimized Swift executable. A local C
interposer counted calls to `stat`, `lstat`, `fstatat`, `getattrlist`, `readlink`,
`statfs` and `getattrlistbulk` during the timed section. The counts are process
system calls; the SMB client may satisfy some from its own caches. The probe
did not write to the share or read image contents.

## URL construction

Enumerate the names once, then construct their URLs with
`folder.appendingPathComponent(name)` or
`folder.appendingPathComponent(name, isDirectory: false)`. The names are known
from the listing to represent files. Repeat in reverse order to include a
warm pass. Also compare `URL(fileURLWithPath: path)` against the same initializer
with `isDirectory: false`.

| Files | Inferred append lstat | Explicit append lstat | First inferred/explicit ms | Repeat inferred/explicit ms |
| ---: | ---: | ---: | ---: | ---: |
| 101 | 101 | 0 | 26.06 / 0.20 | 0.47 / 0.20 |
| 97 | 97 | 0 | 22.51 / 0.19 | 0.38 / 0.18 |
| 89 | 89 | 0 | 22.02 / 0.15 | 0.36 / 0.15 |

The inferred path initializer likewise made 101, 97 and 89 `lstat` calls;
the explicit initializer made none. Constructing the same nonexistent dummy
child 20 times triggered 20 `lstat` calls with inference and zero with the hint.
Two `standardizedFileURL` operations per canonical absolute URL did not trigger
any of the counted calls in this fixture, so the audit did not change those
operations on the basis of network traffic.

The known-type URL construction now covers the persisted Recent kind and cover
file, saved session file titles and covers, the subtree walk's listed files,
catalog folder-location dummy children, collection scope and fallback cover,
and saved upscale filenames. This avoids doing filesystem work merely to
identify paths already described by the listing or catalog. An unavailable
Recent folder retains its directory hint without probing it.

## Inspector metadata

For each fresh file URL, read the creation date, modification date and size
with `resourceValues(forKeys:)`, then optionally call `fileExists(atPath:)`.
Every file existed. The second pass has warmer metadata caches, so counts are
more informative than the elapsed-time difference.

| Files | Attribute + existence stat/getattrlist | Attributes only stat/getattrlist | Elapsed ms |
| ---: | ---: | ---: | ---: |
| 101 | 101 / 101 | 0 / 101 | 32.24 / 1.60 |
| 97 | 97 / 97 | 0 / 97 | 26.96 / 0.95 |
| 89 | 89 / 89 | 0 / 89 | 23.30 / 0.62 |

`PhotoMetadata.read` asks ImageIO to open the image directly. It now checks
existence only when image opening or property extraction fails, preserving
the distinction between a missing file and an unreadable image.

## Other observed reads

`FileReader` obtains volume identity in `IOPool` and volume locality on the
read path. Asking these two resource values separately on the same fresh URL
produced one `getattrlist` per file in all three sets, just as requesting both
keys together did. Caching a volume identity across jobs needs to account for
symlinks, nested mount points and remounts; the identity also protects the I/O
watchdog's refusal policy for stalled volumes. The measured results do not
justify changing that correctness boundary here.

File View's names-first SMB listing intentionally gets metadata in a second
pass, so names can reach the screen early. Using the full listing's actual
prefetched keys (`isDirectory`, `isPackage`, `isSymbolicLink`, file size and
modification date) produced three `getattrlistbulk` and three `getattrlist`
calls in each of the three folders. Retrieving the prefetched values from all
returned URLs added no counted system calls. Likewise, getting size and
modification date and then getting those keys plus creation date on the same
URL produced one `getattrlist` per file, rather than two. The watched-folder safety-net poll
detects changes to file contents that directory events can miss. For a photo
that may have changed, comparing the catalog stamp and the stamp at actual
read time protects revision-specific thumbnail and metadata caches.

## Hidden viewer watcher

An ordinary viewer session retained its directory watcher while File View
covered it. Its visibility policy used the window's visibility even though
the browser owned a separate listing and watcher. In that state both could
relist the same directory following a file change or poll.

`ViewerFolderWatchVisibilityTests` opens a real disposable local directory,
confirms the live kqueue watcher by adding a second image, covers the viewer
and adds a third. With `LOUPE_DEBUG=1`, the original code logged another
complete relist 305 ms after the hidden change and advanced the playlist from
two images to three. After the fix it stayed at two for the full one-second
hidden interval, including a window visibility toggle, and logged the new
three-image listing immediately when uncovered. A pending debounce is recorded
as a missed event when paused, so it also triggers refresh on return. This
test counts actual directory listings, independently of the network's latency.

Run `swift test --filter ViewerFolderWatchVisibilityTests` with the standard
decoder environment to repeat the check. The focused path and catalog suites
reported 243 tests with two opt-in benchmarks skipped; the watcher and related
navigation and scheduling suites reported 17 tests passing. An additional 39
app tests for viewer navigation, File View and tab routing passed.
