# Object search

## Passive collection

With the disk cache enabled and a custom detector or local preview classifier configured,
a folder or archive visited through a normal grid or viewer
can appear in Collections as soon as the thumbnail store knows its files and revisions.
The count refers to known images. The set map can still be incomplete. Return to Collections
or use Refresh to pick up changes. A virtual playlist does not register a new folder.

After four quiet seconds and once cache work drains, the store reuses saved detection boxes
for object labels. With a separately configured local preview classifier, it also
completes unclassified images in a visited set. Even after leaving the folder, the worker
can read originals to fill missing previews, including on a mounted share or in an archive.
Without a preview classifier, the passive worker never reads originals.
It receives temporary cached previews, positions, detection data and revision identifiers.
It gets no source paths. Only install a trusted program of your choice. The manual analyzer
is never selected automatically. No remote service is required.

Input cancels classification. The store retries pending sets when idle, subject to a bounded
queue of 32 recent sets. Subsequent visits pick up missing results. A disconnected
volume, changed files, incomplete listings and quitting the app can leave gaps.
Pause Ahead suspends passive work. Cache eviction can remove previews while retaining labels.
The advanced preference DisablePassiveLibrary stops new passive work after relaunch.

## Maintenance

Choose File › Catalog Maintenance… to check the catalog against mounted volumes.
The first pass is read-only. An unchanged archive timestamp allows its records to
be kept without loading its contents. A disconnected volume, unreadable directory,
invalid archive or timed out probe leaves affected rows unverified and protected.

Choose Optimize Only to keep all records, or Remove Missing & Optimize to check
the candidates again and remove confirmed missing records, including their cached
previews and labels. Neither action modifies the originals. Stop interrupts the
operation and preserves any batches already committed. Run again after reconnecting
an offline resource. This command does not discover new images.

## Explicit indexing

File › Index Photo Folders… runs a single background worker on the selected folders. It uses Vision and your configured object detector. Each folder represents a set. Select subfolders separately. A file must be readable, and the thumbnail disk cache must be enabled. Stop Indexing cancels the current job. Selecting the folders again reuses completed work for unchanged files with the same analysis and an existing thumbnail.

File › Search Objects… also picks up detections from previously viewed photos. Choose categories or type names separated by commas. Each selected object must occur in a single scan of the same photo. The last twelve object queries are available in the text field. The confidence selector applies to object scores and the optional classifier label. Counts next to the choices indicate their own fixed thresholds.

- Photos opens the results as an ordered playlist.
- Sets groups matching photos by folder. The count is relative to the image files known to the catalog.
- Episodes splits the matching photos wherever a known image in natural filename order does not match. An unanalysed file breaks an episode. A single match counts. The order depends on the catalog listing, so index the full folder first.

The index is part of the cache. Clearing thumbnail bytes preserves annotations. Removing the entire cache deletes the catalog and derived results. Search uses mounted volume identities. Reachability is checked when a cover or photo is requested.

## Optional classifier results

An independent local tool may supply a UTF-8 JSON Lines file via File › Import Classifier Results…. No service is contacted by the application. A row might look like this.

```json
{"catalog":"example-catalog","file":42,"size":12345,"modified":700000000.125,"provider":"demo-1","scores":{"play":0.93,"rest":0.02}}
```

Use the catalog's meta.catalog_id value (the value of the row keyed by catalog_id), files.id, files.size and files.mtime in seconds since 2001, as captured at analysis time. Use a stable provider name with the model version. A valid row replaces the scores for that provider on one file. The same label is searchable across providers. Revisions are checked against the catalog, so refresh listings for externally changed files. Imported records cannot supply file paths. Invalid JSON stops the import and previously committed batches remain. Reimport is idempotent.

## Verification

Run the debug executable with `--library-bench` for an isolated folder, two passes, three label imports, three sheet presentations, each result mode and opening a playlist from the grid. The bench uses synthetic JPEGs, a temporary catalog and main-thread CPU time from ThreadCPU. On M4 Max the first debug run measured 135, 41 and 53 ms to present the sheet and 65, 49 and 48 ms to initiate the grids, excluding asynchronous loading. Intel timings are pending.

## People & Categories

Open Start › Collections or press Option-Command-K (File › People & Categories).
Pick a studio in the filmstrip to change the featured set. Open full set uses the usual folder
or archive grid. Open the set map to preview matching frames by moving along a track. Clicking
the track opens that frame in the ordinary viewer with the full set as its playlist. The
count button on the right shows only matching frames from the set. The labels above the tracks start a
library-wide search. Hearts save sets by volume and relative path. The home shelf uses their
studios to suggest other sets.

Years opens a month-by-month feed. Sets are grouped by the parent directory (the directory above
a four-digit year when present), then ordered by descending date within each studio. A leading
YYYY-MM-DD in the folder or archive name supplies the date. A year directory alone gives a year
with unknown month. Other sets are undated. Modified uses the latest catalogued file timestamp,
which can be the archive modification time for every member. Switching date source leaves the
original metadata untouched.

The catalog fills the current tab. The renderer menu next to the size slider switches between
Svelte and SwiftUI. Back from results returns to the same browser. Move horizontally
over a tile with a segmented strip to preview up to seven cached examples. Each segment corresponds
to a thumbnail. The main cover can also come from a mounted volume. Type part of a
name, category or alias. Click a tile to open its results. Use + or Shift-click to toggle a
condition without submitting. Filters are intersected. An actor may be matched on the same
photo or anywhere within the same folder. Other labels must still match the same photo. Selecting a tag
on the current photo expands the search to its folder. Select Library to remove the folder restriction.
The grid offers photos, sets and episodes using the same ordering rules as object search.
Use File › Go to Set on Disk (⌥⌘R) on a result or while viewing a photo to browse the
full set with the source photo selected. The same command is in the result card menu.
Back from the set returns directly to the catalog with its filters intact.
Bookmark a combination to save its labels, person matching rule and result mode locally. The book menu
restores it across the entire library. Click the filled bookmark to remove it.

Settings › General › Home › Category language selects English or Russian. Search always checks both.
A private UTF-8 dictionary at ~/.config/loupe/library-terms.json maps an imported label to a title pair,
a section and search synonyms. For example

    {"walk":{"en":"Walk","ru":"Прогулка","group":"stories","aliases":["walking","прогулки"]}}

Supported sections are people, stories, episodes, poses, counts, cast, camera, events, objects, themes,
other and lab. A person label starts with the exact prefix `person:` followed by a stable unique name.
Only this prefix permits folder-wide matching. Give count labels distinct keys for observed figures on a
photo and participants associated with a folder. Names and inferred labels are suggestions. The visual
browser includes scores of 0.5 and above. The original Search Objects command retains the adjustable threshold.

The optional Analyze People & Categories command is available when the user has registered a trusted
local program in the LibraryAnalyzerExecutable preference. It runs only after an explicit folder selection.
The program receives input and output JSON Lines paths as two arguments, one call per folder. Input records
include catalog, file, size, modified, path, counts of people and faces, and detector records containing
kind, score and rect (normalized center x, center y, width, height). Output uses the classifier format above.
An analyzer has access to the selected files. Only use trusted programs. Closing the application or cancelling
can leave already indexed photos or previously committed batches in the cache.

The debug library bench on M4 Max measured 105 ms of main-thread CPU on first presentation and 63
and 64 ms on return, including layout. The first visit slightly exceeded the 100 ms target.
A second run measured 98, 65 and 64 ms respectively.
Grid times were 53, 53 and 55 ms. The bench verifies full content size, page identity, absence of a
sheet, navigation back from the playlist to results and back to the catalog. Background fetching
is excluded. Intel measurements are pending.
