# Object search

## From a photo or folder

Press ⌘K in the viewer or File View, click the tag next to the photo name, or
choose Photo & Set Labels from a file’s context menu. Right-click a folder
and choose Set Labels to inspect it directly.

Drag the Collections heading to move the panel within the window. In the grid,
open Info with ⌘I to see the same controls below the summary when the selected
photo or folder has labels.

Photo shows labels for the current image. Set shows how many indexed images
carry each label. In the viewer, use the pin to keep labels visible while
stepping through photos. The panel follows the active image in a spread and
hides while File View covers the viewer. Unpin it with the pin or ⌘K.
Select a label to open its page in Collections. The
ellipsis offers matching photos in this set or across the catalog. These
lookups use saved scores of 0.5 or higher and leave your Collections filters intact.

Set Map opens Collections at the selected frame when it is indexed.
Moving the slider updates the labels below the filmstrip. Click a track’s
count to see matching photos in that set. Use ⌥⌘R from a result to locate
the photo in its folder. Use File › Indexing if the catalog has no labels yet.

## Cast, genres and objects

Open Cast or Genres & Objects from the Collections navigation bar. Search by name or
sort by name or photo count. Genres & Objects also offers Attention, which ranks
categories by their local priority and breaks ties by photo count. Select a card to see matching sets or switch to Photos.
Mix studios shows one result from each studio per round, starting with the most recent sets.
Choose a studio from the list or use the arrows beside it. The list counts all matching sets or
photos before pagination. Results can also be grouped by studio or sorted by set date, name or
number of matches. Enter a page number to jump directly to it. The size slider reaches 640 points.
Opening a photo lets you step through the matching images in that set. Back retains the studio,
sorting, search, mode and page. Multi-label Filters also offers studio selection and sorting.
Open grid uses the selected studio and order. The viewer filmstrip works across folders.

Collections keeps records and cached previews when a drive disconnects.
Offline counts include network shares mounted under a different server address.
Check the original connection and refresh the index after reconnecting.
Available only hides sets without a matching mount. Mount status cannot confirm
whether individual files still exist. A letter stands in for missing artwork.

## Passive collection

With the disk cache enabled and a custom detector or local preview classifier configured,
a folder or archive visited through a normal grid or viewer
can appear in Collections as soon as the thumbnail store knows its files and revisions.
The count refers to known images. The set map can still be incomplete. Return to Collections
or use Refresh to pick up changes. A virtual playlist does not register a new folder.

After four quiet seconds and once cache work drains, Loupe checks previously visited
or analyzed sets for missing results. This pass runs on launch, when background analysis
is enabled and when the detector configuration changes. It uses cached thumbnails only.
Recent visits take priority. A completed detector pass with no matches counts as complete.
Preview detections feed object search and leave full-resolution framing data intact.

The store reuses saved detection boxes
for object labels. With a separately configured local preview classifier, it also
completes unclassified images in a visited set. Even after leaving the folder, the worker
can read originals to fill missing previews, including on a mounted share or in an archive.
Without a preview classifier, the passive worker never reads originals.
The preview classifier receives temporary cached previews, positions, detection data and revision identifiers.
Each manifest row includes `missingProviders` and `existingScores` for configured providers.
An empty request list uses the default classifier set. Workers can reuse `primaryHits`
when `primaryComplete` is true and `primaryModel` matches their detector.
Older workers can return all providers. The importer preserves existing scores.
It gets no source paths. Only install a trusted program of your choice. The manual analyzer
is never selected automatically. No remote service is required.

Input cancels classification. The store retries pending sets when idle, subject to a bounded
queue of 32 recent sets. Subsequent visits pick up missing results. A disconnected
volume, changed files, incomplete listings and quitting the app can leave gaps.
Pause Ahead suspends passive work. Cache eviction can remove previews while retaining labels.
Switch off Background analysis in the Analysis menu to stop passive work.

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

To add detections from a second compiled model, set both keys before the first
section in `detector.conf`. Use the exact model labels mapped in `[classes]`.

    supplemental-model = models/extra.mlmodelc
    supplemental-labels = DOG, BALL

Both models use the same regions. The second pass keeps only the listed labels.
Overlapping boxes of the same kind keep the higher score. Selecting the same
model for both passes runs it once. Remove the two keys to disable the second
pass. Reindex the folders you want to update after a change.

File › Indexing › Index Folders or Archives… runs a single background worker on the selected folders. It uses Vision and your configured object detector. Each folder represents a set. Select subfolders separately. A file must be readable, and the thumbnail disk cache must be enabled. Stop Indexing cancels the current job. Selecting the folders again reuses completed work for unchanged files with the same analysis and an existing thumbnail.

File › Indexing › Search Objects… also picks up detections from previously viewed photos. Choose categories or type names separated by commas. Each selected object must occur in a single scan of the same photo. The last twelve object queries are available in the text field. The confidence selector applies to object scores and the optional classifier label. Counts next to the choices indicate their own fixed thresholds.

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

The catalog shows full previews by default. Toggle Crop beside the size slider to fill the tiles.
Genres & Objects has one search field and two sections. Genres includes an Events only switch.
Objects combines recognition results with imported object and count labels. A photo with several
detections of the same kind counts once. Open an object to browse all matching sets or photos.
When the catalog includes counts, choose a quantity in the object header or beside its filter chip.
A quantity uses explicit count labels, so a detection alone only qualifies for Any count.
For example, add a garden label, choose Objects, add a cat, then select two in the count menu.
Changing the quantity preserves the garden condition. The same photo must match both conditions.
Click a card to explore it. Use + or Shift-click to add a condition and open Filters.
Type part of a name or alias, or choose a category. Counts narrow as you add conditions.
A person may match anywhere within the same set. Other labels must match the same photo.
Picking a label from Current photo expands the search to its set. All collections removes the restriction.
Photos, Sets and Episodes immediately regroup the previews. A gap starts a new episode.
Click a preview to view its photos or choose Open grid for the full result.
Use File › Go to Set on Disk (⌥⌘R) on a result or while viewing a photo to browse the
full set with the source photo selected. The same command is in the result card menu.
Back from the set returns directly to the catalog with its filters intact.
Save keeps the labels, person matching rule and result mode locally. The Saved menu restores them
across the entire library. Choose Unsave to remove a combination.

Settings › General › Home › Category language selects English or Russian. Search always checks both.
A private UTF-8 dictionary at ~/.config/loupe/library-terms.json maps an imported label to a title pair,
a section and search synonyms. The optional numerical attention field defaults to zero.
Higher values appear first. Objects inherit the priority of the family or its first
quantity entry. For example

    {"walk":{"en":"Walk","ru":"Прогулка","group":"stories","attention":80,"aliases":["walking","прогулки"]}}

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
