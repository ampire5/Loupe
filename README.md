<div align="center">

<img src="docs/images/icon.png" width="128" alt="Loupe icon">

# Loupe

**A Metal image viewer for macOS that shows a 300-megapixel photo, fully sharp, in under a second from launch.**

Built for looking at beautiful things up close: space telescope mosaics, scans of old masters, huge AI renders,<br>
whole folders of photos on a NAS — with the keyboard, the trackpad or an MX Master.

![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black?logo=apple)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-Metal%20%2B%20MetalFX-blue)
![Swift 6.2](https://img.shields.io/badge/Swift-6.2-orange?logo=swift)
![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-green)
![Stash](https://img.shields.io/badge/works%20with-Stash-8a2be2)

<img src="docs/images/viewer.webp" alt="Loupe showing the James Webb Cosmic Cliffs image, 14575 × 8441, decoded in 254 ms">

<sub>The Webb telescope's Cosmic Cliffs, 14 575 × 8 441 (123 MP), sharp on screen in under half a second from launch.</sub>

</div>

---

## Three ways to view a collection

- **Compare two shots.** Select two local photos in File View, then choose **Compare Selected Photos** from the context menu.
- **Read a document.** Open a PDF, press **D** for a spread and **⌘F** to search its text. [PDF controls](#reading-pdfs)
- **Build a sequence.** Enable **File → Plugins → Director**, restart Loupe and try Sequence or Story. Press **⌥G** to return to Classic. [Director controls](#director)

![Photo comparison, PDF spreads and a Director story layout](docs/images/guide.svg)

[Roadmap](ROADMAP.md)

## Why Loupe

- **Huge images are not a special case.** A tiled Metal pyramid keeps 100–300 MP photos as fluid as a phone snapshot: zoom, pan, flick through a folder — no spinner, no blurry wait.
- **Every format gets its fastest decoder.** libjpeg-turbo for JPEG, a patched libjxl for JPEG XL (with an instant 1:8 preview), ImageIO for HEIC, AVIF, WebP, PNG, TIFF, GIF and BMP — chosen by the file's magic bytes, not its extension.
- **It predicts where you're going.** Neighbouring photos are decoded and uploaded to the GPU before you ask, so the next photo is already there.
- **A real home for your photos.** A Photos-style Home with Recent, Sessions, a folder browser with live covers, a sidebar tree, two thumbnail modes — and a native window onto your [Stash](https://github.com/stashapp/stash) library.
- **Apple Photos.** Choose Photos in the Home sidebar and allow library access. Open Library for all photos, including images not assigned to any album, or browse your albums and their folders. Sort photos by their original filename or capture date, in either direction; the viewer follows the grid order and returns to the same Photos collection. The sort choice is remembered across launches. Photos supplies the current edited image; an iCloud-only photo downloads when opened. Loupe does not change library contents; videos, Live Photo animation and restoring Photos tabs after quitting are not supported yet.
- **Every pixel on a big screen.** 100 % means one image pixel per physical pixel, not per Retina point, so a 6K display shows a 300 MP photo at its true resolution; MetalFX and Lanczos keep it clean when it is scaled.
- **Made for hands, not menus.** mpv-style `input.conf` bindings, trackpad gestures, right-button drag zoom with inertia, and first-class Logitech MX Master 4 support, haptics included.

## Made for big collections

Loupe is built for libraries of tens of thousands of photos on a NAS, not for a dozen snapshots on the desktop.

- **It remembers where you were.** The last photo, zoom and spot in each folder, for up to 1 000 folders, across launches. Come back a month later and land on the same picture.
- **Folders stay live.** New, removed and renamed files show up within about 300 ms, on SMB shares too, so a folder that is still being filled (a download, a sync, a render queue) updates on its own.
- **Comic archives open like folders.** Browse ZIP, CBZ and CBR files directly, including in two-page mode.
- **Thumbnails are cached.** A SQLite catalog keeps thumbnails and folder covers, so a big folder opens with its grid already there the second time. The disk cache stays under 2 GB by default (`thumb-cache-size`), dropping the longest unseen first; **File → Clean Up Thumbnails** forgets files that are gone, **Clear Thumbnail Cache…** starts over.
- **Sessions.** **File → Save Session As…** keeps every window and tab under a name, to reopen from Home. *Last Session* is always there, and `session-restore=last` brings it back at launch.
- **Favorite folders.** Choose **Add to Favorites** from a folder’s menu to keep it in the sidebar and on the Favorites page, with a cover. Open a sidebar folder in a new tab to keep your current view.
- **Browse subfolders together.** Turn on **Include subfolders** in File View to browse photos from the current folder and its descendants in one grid.
- **Compare two photos.** Command-click two cards in File View and choose **Compare Selected Photos**. Across viewer tabs, use **File → Select for Comparison** on the first photo and **File → Compare with Selected Photo** on the second. Equal-proportion photos open at the same displayed size. Use **Link Pan & Zoom** to align differently cropped photos by hand and then move them together.
- **Search across sources.** A saved [Network Everything](https://github.com/ampire5/EverythingMac) connection adds **Everything** to Home. Configure a SearXNG server in Loupe settings to use **Web Images** and browse the results in the viewer.
- **Drop a folder on Home** to open it, or a single photo.
- **Tidy as you go.** Rename (`F2`) and move to the Trash right in the browser, sort by name, date or size per folder; Recent, Sessions and folder settings follow a rename.
- **Your Stash library** in a tab, with galleries opened straight from the share (see [Stash](#stash)).

## Optional video and animation playback

Loupe browses videos and animated GIF and WebP files alongside photos in filesystem folders. Select one to see its
poster. To play in Loupe, install [FrameScrub](https://github.com/ampire5/FrameScrub) with its playback extension
and enable it in **Loupe Settings › General › Playback extensions**.

Select **Play** or press **Space** to start. **Autoplay media** starts playback when you browse to a file.
Right-click the picture or poster to start or toggle playback. Double-click with the left button to return to the folder.
Hold the **right mouse button** and scroll vertically over the picture to step forward or backward.
The first step can open the player from its poster. Use the timeline to seek or **⌥⇧← / ⌥⇧→** to step with the keyboard.
Hold **Control** while scrolling over the picture to scrub horizontally or adjust volume vertically. Press and release **⇧⌃** together to toggle Scrub Lock
and use the configured FrameScrub controls without holding Control. **Esc** releases the lock.
Plain arrows and horizontal three-finger swipes move between files. Outside Scrub Lock, **C** toggles Auto Color
and **V** toggles vibrance. **Open in FrameScrub** opens a video paused at the last shown frame.
**Open With** is available from the poster when embedded playback is unavailable.

## Numbers

Measured on a MacBook Pro with M4 Max (36 GB), macOS 27, on the public images credited [below](#image-credits). Every figure can be reproduced with the scripts in this repo.

**From launch to a sharp picture** (`scripts/startup-bench.py`, median of 5 cold launches, ms from exec):

| File | Window up | First picture | Full resolution on screen |
|---|---:|---:|---:|
| Webb *Cosmic Cliffs*, JPEG, 14 575 × 8 441 (123 MP) | 117 | 375 | **462** |
| Same image as JPEG XL (lossless JPEG transcode) | 156 | 481 | **481** |
| Hubble *Orion Nebula*, JPEG, 18 000 × 18 000 (324 MP) | 149 | 694 | **994** |
| Bruegel *The Harvesters*, JPEG, 3 840 px | 168 | 285 | **285** |

**JPEG XL decoding of the 123 MP image** (`LoupeBench`, wall time):

| Method | Full decode | Preview |
|---|---:|---:|
| Apple ImageIO | 363 ms | 392 ms |
| **Loupe's libjxl** (multithreaded) | **114 ms** — 3.2× faster | **20 ms** (1:8 DC image) |

Lossy JPEG XL: 194 ms vs ImageIO's 580 ms. The 20 ms preview comes from `JxlDecoderGetDCImage`, a small addition to libjxl that Loupe ships with: you see the whole photo almost at once, and the full resolution replaces it a moment later.

While you look, the toolbar's centre shows the file, its place in the folder, size, format and zoom, and the stats bar (`i`) is a dark strip along the window's top edge, as wide as the window and square, in the style of a camera's information screen, in one row: the facts on the left (place, size, weight, format, zoom), the file's name and the folder's in the middle, the file's date and the decode time at the right end (`stats-bar-rows=2` puts the names in a second row under the facts). Nothing in it moves or flickers when you step to another photo or folder: the facts of the photo before stay, grey, until the new one is in, and the news about the folder (`Loading folder…`) stands where its name is. White is what the photo is, grey the quiet facts, yellow a zoom you set, and the decode time goes green, amber and red as it gets slower. When you change photos, a short progress bar appears above the photo counter for one second. Its filled portion shows how far you are through the folder. Its darkness (`stats-bar-opacity`), the progress (`stats-progress`, `stats-progress-opacity`), icons and monochrome look (`stats-icons`, `stats-monochrome`) and whether it shows beside the toolbar (`stats-bar-with-toolbar`) are settings. In full screen the toolbar is the system's (it slides in with the menu bar; `⌥⌘T` takes it away) and the stats bar floats over the picture; the key answers' place is `toast-position`. The info panel's Diagnostics (`⌘I`) adds the decoder, its timings, cache, memory and GPU frame times.

<p align="center"><img src="docs/images/stats-bar.webp" alt="The stats bar over a Hubble galaxy: file name, 1 / 9, 11477×7965, 39.7 MB, JPEG, Fit 24 %, decode 359 ms"></p>

## Features

<table>
<tr>
<td width="50%"><img src="docs/images/zoom100.webp" alt="100% zoom into the Cosmic Cliffs"></td>
<td width="50%"><img src="docs/images/strip.webp" alt="The thumbnail strip"></td>
</tr>
<tr>
<td><b>Every pixel, instantly.</b> <code>1</code> for 100 %, <code>2</code>/<code>4</code> for 200/400 %, pinch, double-tap for Fit / 100 %, or hold the right button and drag. Adaptive zoom stops let you feel common scales as you pass them.</td>
<td><b>The strip.</b> The current photo is in the middle in its own shape; the rest are narrow. Drag to scrub photos, swipe with two fingers to preview a selection and open it when the strip settles, or click to jump. Drag the top edge to resize it. <code>strip-cell-max</code> sets the widest thumbnail shape (9:16 … 3:2).</td>
</tr>
<tr>
<td><img src="docs/images/home-recent.webp" alt="Home: Recent"></td>
<td><img src="docs/images/folders.webp" alt="Folder browser with live covers"></td>
</tr>
<tr>
<td><b>Home.</b> Recent folders with their covers and progress, Sessions you can save and reopen, and browser-like tabs and windows (with <code>session-restore=last</code> they all come back at launch).</td>
<td><b>Folders.</b> A fast browser with live four-photo covers, built on a SQLite thumbnail catalog. It browses comic archives on a share without unpacking them.</td>
</tr>
<tr>
<td><img src="docs/images/thumbs-square.webp" alt="Square thumbnails"></td>
<td><img src="docs/images/thumbs-aspect.webp" alt="Thumbnails in their own aspect ratio"></td>
</tr>
<tr>
<td colspan="2"><b>Two thumbnail modes.</b> <i>Square</i> for a calm, even grid like Photos; <i>Aspect</i> to see every picture whole, in its own proportions. One choice in the toolbar's View menu, and Loupe remembers it.</td>
</tr>
<tr>
<td><img src="docs/images/autocolour.webp" alt="Auto colour and vibrance, before and after"></td>
<td><img src="docs/images/info.webp" alt="Info panel"></td>
</tr>
<tr>
<td><b>Auto colour and vibrance.</b> <code>c</code> and <code>v</code> for this folder (<code>⇧C</code> / <code>⇧V</code> make it the default) — left half original, right half corrected. Applied on the GPU as a colour cube, never written to your files.</td>
<td><b>Info panel.</b> In File View, <code>⌘I</code> opens a docked right inspector that follows the selected file, with a thumbnail, image facts and collapsible metadata sections. Resize its divider; its width and open sections are remembered. A closed inspector is created only when first opened, then reused. Choose a file by click or keyboard; hovering another card keeps the information on your selection. Information sections start expanded and remember manual collapse. In the photo viewer, <code>⌘I</code>: file, EXIF, colour profile, bit depth, the decoder and its timings, memory — and the A1111 generation parameters a PNG, JPEG or WebP carries (a ComfyUI workflow is noted with its size). Choose the viewer panel’s text size in <b>Settings → Interface → Information Panel</b>.</td>
</tr>
<tr>
<td><img src="docs/images/sidebar.webp" alt="Sidebar with the folder tree"></td>
<td><img src="docs/images/cheatsheet.webp" alt="Keys and gestures cheat sheet"></td>
</tr>
<tr>
<td><b>Sidebar.</b> Sources and places with a folder tree that follows you, for deep libraries.</td>
<td><b>Everything is a key.</b> <code>?</code> opens searchable keys and gestures for your current layout. Use Page Up / Page Down to scroll and Escape to close.</td>
</tr>
</table>

### Viewer toolbar and full screen

The native toolbar puts navigation, zoom and SmartZoom next to a compact summary of the current photo and framing profile.

<p align="center"><img src="docs/images/viewer-toolbar.webp" alt="Native photo viewer toolbar with navigation, zoom, SmartZoom and the camera and framing summary"></p>

In full screen, the tabs and toolbar hide together by default and return when you move the pointer to the screen edge. Choose **Settings → Interface → Full Screen → Tabs → Always visible** to keep the header expanded while tabs are shown. `b` switches between a pinned and auto-hiding toolbar; `⌥⌘T` hides or shows the toolbar explicitly.

In File View, `⌘I` docks the information inspector beside the grid. It updates as you select another photo, and Loupe remembers the panel width and which sections you collapsed.

<p align="center"><img src="docs/images/browser-inspector.webp" width="82%" alt="Loupe File View with sample images and a docked inspector showing EXIF, file details and Last Viewed"></p>

### SmartZoom

SmartZoom frames detected subjects using Vision or a compatible local Core ML model you supply. Use the toolbar panel to choose a model, create or edit composition profiles, and switch between Manual, Pan and Auto. Profile and model choices survive relaunch. Loupe includes no model weights; see [Custom detector](docs/detector.md) for controls and neutral configuration examples.

Adjustable circles around subjects determine the rectangular crop. Per-class cut limits protect important objects:
framing shifts first, then reduces zoom only when necessary. Faces are protected by default; profiles can override
radius, protection padding and cut allowance for each class.

In **Settings → Zoom & Pan**, choose how continuous zoom behaves at stops such as fit width, fit height and 100%. A slow gesture can settle at a stop, and continued movement carries the zoom past it.

### Director

Director is a built-in plugin for arranging photos into sequences and stories.
It is off by default. Choose **File → Plugins → Director**, then quit and reopen
Loupe to apply the change. The same command turns it off. Viewing profiles and
marked examples stay on your Mac and remain available when you turn it back on.

In **Single**, Play carries over to each photo as you browse. Pause keeps
the camera still across photos until you press Play again. You can also
right-click to pause or resume.

With Director enabled, press **⌥G**, hold the **middle mouse button**, or
click **Classic** in the toolbar to fit one photo. Repeat to return to the
last Single, Sequence or Story mode at the current photo. A short middle
click still toggles Fit / 100%. Rebind `toggle-director` in Key Bindings
or `input.conf`. On a trackball use the button mapped to Middle.

### Folder panels

While viewing a photo, bring the pointer to the right edge or press ⌃⌘→ for the neighbouring folders. The wheel, trackpad and visible scrollbar only browse folders; click or Return opens the selected folder. The open photo stays unchanged while browsing. Escape returns the selection to the open folder. The capsule pins the panel beside the photo or lets it float over it. Left and bottom slots use ⌃⌘← and ⌃⌘↓.

The folder filmstrip stays out of File View, Recent and Stash browsing; it accompanies the open photo. Entering File View cancels an unfinished folder choice.

### Formats

JPEG, HEIC/HEIF, AVIF, JPEG XL, WebP, PNG, GIF, TIFF and BMP, plus ZIP, CBZ (ZIP comic book) and CBR (RAR comic book) archives browsed as folders.
Videos and animated GIF and WebP files in filesystem folders use [optional playback](#optional-video-and-animation-playback).

Choose **Settings → File Associations** to make Loupe the default for individual formats or all listed formats. macOS may ask you to confirm the changes.

### Reading PDFs

Open a PDF in Finder, File View or with **⌘O**. Each document has its own tab identity. If the current tab holds a photo playlist, opening a PDF preserves it in its tab. Reopening a closed document tab restores its page.

Drag with the left button to pan. A flick coasts until a new press or a page edge. The mouse wheel turns pages or spreads, and a trackpad scrolls smoothly. Drag vertically with the right button to zoom. Double-click to return to the folder. For text selection, hold **⌥** while dragging or choose **… → Select Text**.

The viewer uses the same key bindings as photos, including overrides in `input.conf`. The defaults are shown below.

| Keys | PDF action |
| --- | --- |
| **D** / **⌥D** | Toggle two pages / shift the pairing by one page |
| **←** / **→**, **PgUp** / **PgDn** | Previous / next page or spread |
| **⇧** + arrows | Pan by a tenth of the view |
| **0** / **W** / **H** / **X** | Fit page / fit width / fit height / fill |
| **1** / **2** / **4** | 100% / 200% / 400% |
| **Z** or middle click | Toggle fit and 100% |
| **⌘L** | Select the page number |

Click an internal link to jump to its destination. Use the left and right chevrons to retrace your steps, and the up and down arrows to turn pages.

Choose one page or a spread on the toolbar. **Continuous** toggles scrolling in either layout. In narrow windows it shows two stacked pages. The zoom percentage resets the scale to 100% when clicked. **…** keeps the reading commands available when the window is too narrow for their buttons.

Pinch or use **+** and **−** to zoom. **⌘0**, **⌘1** and **⌘2** still fit the page, show actual size and fit the width.

Press **⌘F**, type a phrase and press Return. **⌘G** and **⇧⌘G** move between matches. Search uses the document’s text layer. Image-only scans need OCR before text search is available.

### Keys

The most useful defaults. `?` shows every binding, gestures included; a capital letter means Shift.

| Key | Action | Key | Action |
|---|---|---|---|
| `←` `→` `Space` `⌫` | Previous / next photo | `0` | Fit to window |
| `⌥←` `⌥→` `[` `]` | Previous / next folder | `1` `2` `4` | 100 / 200 / 400 % |
| `Home` `End` | First / last photo | `w` `h` `x` | Fit width / fit height / fill |
| `Return` | Folder browser on this photo | `z` | Fit ↔ 100 % at the pointer |
| `⇧⌘H` | Home | `=` `-` | Zoom in / out |
| `u` | Cycle Fixed / Adaptive / Off in this tab | `⇧U` | Save zoom stop mode as default |
| `⌘[` | Back to where it was opened from | `⇧` + arrows | Pan |
| `t` | Hide or show the strip (pin it in full screen) | `c` `v` | Auto colour / vibrance, this folder (`⇧C` `⇧V`: default) |
| `i` | Stats bar | `s` | Next scaling filter, this folder (`⇧S`: default) |
| `⌘I` | Info panel | `f` `Esc` | Full screen / leave it |
| `⌘T` `⌘N` `⌘W` | New tab / window, close tab | `⇧⌘T` | Reopen closed tab |
| `⌘1` … `⌘9` | Go to a tab | `⇧⌘L` | Stash library |
| `?` | Cheat sheet | `⌘,` | Settings |

Letters work by key, not by input language: with a Russian or Greek layout, the F key is still `f`. Digits and `=` `-` `[` `]` go by position, so AZERTY needs no Shift. Sessions are in the File menu. Every key and mouse binding can be changed in **Settings → Key Bindings** or in `input.conf` (see [Configure](#configure)).

### Image quality

Pick the resampling filter per folder (`s`, `⇧S` for the default): Lanczos-3 and Lanczos-2 with anti-ringing, Mitchell, Catmull-Rom, EWA Lanczos, bilinear, MetalFX spatial upscaling, and a crisp nearest-neighbour *pixel-art* mode for sprites and screenshots. Downscaling goes through a filtered pyramid, so a 300 MP photo at 20 % stays clean instead of shimmering. The render tests compare every filter pixel by pixel against Core Graphics and a CPU reference.

**Lanczos anti-ringing** is available under Settings → Quality → Scaling. `A` toggles it for the current folder; `Shift+A` saves its default. MetalFX uses the system spatial scaler directly, without an additional anti-ringing filter.

With a photo open, Quality filter controls edit the current folder and show its effective values, including inherited settings. Without a photo, they edit global defaults.

**Debanding** under Quality offers Four samples, Two passes, Adaptive, Reference (libplacebo logic) and Adaptive window. It runs before scaling and is off by default (`deband=off`). Strength, threshold, radius, reference iterations and texture protection are configurable. Radius is in the displayed input level's pixels. Strong settings can soften genuine detail. Cleanup uses a bounded cache of visible source tiles; MetalFX retains FP16 precision while enabled. `N` toggles debanding for the current folder, restoring its selected mode (Adaptive window on first use); `Shift+N` saves the current mode and parameters as defaults for folders without their own values. Grain remains independent. The filters affect display, not the original file.

**Grain** under Quality offers White, Fine, Soft, AV1 and Particles patterns, strength (0–3) and size (0.5–4 pixels). It is off by default (`grain=off`); for example, `grain=fine`, `grain-amount=0.65`, `grain-size=1`. `J` toggles grain for the current folder and restores its last chosen pattern (Fine on first use), preserving the application stage. `Shift+J` saves the current pattern, stage, strength and size as defaults for folders without their own values. Own or inherited folder values take precedence over defaults. `grain-stage=before` (default) creates a source field that moves/grows with the photo and is scaled independently of MetalFX; size is in original photo pixels. `grain-stage=after` creates fixed-size grain in physical screen pixels after upscaling. Both modes overlay grain after color correction in the existing final shader, with no animation, adaptive mask or extra full-screen pass. AV1 denotes a prepared synthesis pattern, not AV1 metadata reconstruction.

Around the picture: a checkerboard behind transparent pixels (or the background colour, black or white), any background colour you like, EXIF orientation on or off, and the strip either over the photo, as a fixed band under it, or not at all.

### Mouse, trackpad and MX Master

As far as we know, no other Mac app goes this deep into Logitech hardware, and it keeps growing.

- Swipe with three fingers left or right to browse photos, or up or down to show or hide the filmstrip. Hold a click and swipe with three fingers to show or hide the toolbar. A three-finger double tap switches between Fit Height and Fit Width; a force click opens photo information.
- Right-button drag to zoom with inertia and rubber banding.
- Adaptive zoom holds at a configured stop while you keep moving. Push a little farther in either direction to continue, or sweep quickly to pass through without holding. This works with pinch, right-button drag and the MX Master thumb wheel in Pause mode. In Fixed mode, start a new gesture to pass a stop in the same direction. Off gives continuous zoom. Press `U` to cycle modes for this tab or `Shift+U` to save the current mode as the default.
- **Logitech MX Master 4** over HID++ through the Bolt receiver, no Logi Options+: the haptic panel, gesture and shift buttons, button + wheel and button + move chords, and haptic feedback on zoom stops, limits, folder ends and more.
- Plays well with **Mac Mouse Fix**: Loupe still hears the MX Master's back and forward buttons while Mac Mouse Fix has them (`mx-side-buttons`).

<p align="center"><img src="docs/images/settings-mouse.webp" width="49%" alt="Settings: Mouse & Trackpad"> <img src="docs/images/settings-zoom.webp" width="49%" alt="Settings: Zoom & Pan"></p>

### Icons

<p align="center"><img src="docs/images/icons.webp" width="80%" alt="Loupe's icons: the glass owl, Aphrodite, the chrome profile and the hat"></p>

Liquid Glass icons made in Icon Composer. The glass owl follows macOS's light, dark, clear and tinted icon styles; the alternates swap in from **Settings → General → Dock icon**, with a picture of each in the menu. Or bring your own: drop loose pictures or folders of pictures into `~/.config/loupe/icons`. Folders are packs: choose a pack, then its icon. A whole Icon Composer `.icon` package works too; Loupe compiles it and puts it in the Dock — no rebuild.

<p align="center"><img src="docs/images/icon-modes.webp" width="70%" alt="The owl in light, dark, clear light and clear dark styles"></p>

## Stash

<img src="docs/images/stash.webp" alt="Stash library inside Loupe">

Loupe has a built-in window onto **[Stash](https://github.com/stashapp/stash)**, the self-hosted media organizer: your Stash library opens in a Loupe tab (`⇧⌘L`), and a click on a gallery opens it in Loupe's viewer — straight from your NAS, mounting the share if it isn't mounted yet, with Stash's own order and paging for previous/next.

- Path rules map Stash's paths (including Windows drive letters and `\\server\share`) to your Mac's mounts.
- Zip galleries open like folders, without unpacking.
- Works with or without an API key; **Settings → Stash → Check** verifies the connection.

Stash support is under active development in both Loupe and its sibling video player [FrameScrub](https://github.com/ampire5/FrameScrub).

<p align="center"><img src="docs/images/settings-stash.webp" width="60%" alt="Settings: Stash"></p>

## Under the hood

Developer guide: [architecture and code map](docs/architecture.md).

Native Swift and AppKit: no Electron and no web views, except the Stash tab, which is a WebKit view of your Stash server.

| | |
|---|---|
| **Rendering** | Metal: a tiled image pyramid with its own shaders (Lanczos, EWA, Mitchell, Catmull-Rom, pixel art) in linear light, MetalFX spatial upscaling, display colour management through Core Graphics. |
| **Decoding** | libjpeg-turbo for JPEG; [libjxl 0.13.0](https://github.com/libjxl/libjxl/releases/tag/v0.13.0) with two added functions (`JxlDecoderGetDCImage`, `JxlDecoderGetDCByteCount`) for the 1:8 preview; ImageIO for HEIC, AVIF, WebP, PNG, TIFF, GIF and BMP. The decoder is chosen by the file's magic bytes. |
| **Caching** | An actor-based cache that plans which levels of which photos to keep, decode slots reserved for the current photo, prefetch in the direction you're going, a budget of a fifth of the Mac's memory, 1–4 GB, by default (`cache-memory`) and memory-pressure handling. The keep sets for open windows share 50% of the cache budget by default (`keep-share`). |
| **Colour** | Auto colour and vibrance from Core Image's analysis, baked into a 33³ colour cube that is applied on the GPU, so every frame costs the same. |
| **Storage** | SQLite (the C API, no ORM) for the thumbnail catalog, sessions and per-folder settings. ZIP and CBZ use Compression and zlib. CBR uses libarchive and libunarr. Pages are read in place. |
| **Input** | `input.conf` bindings for keys, mouse buttons, trackpad gestures and chords; the MX Master 4 over IOKit HID with [LogiHIDPP](https://github.com/ampire5/LogiHIDPP), a HID++ 2.0 library written for this. |
| **Structure** | A SwiftPM package with no Xcode project: `LoupeCore` (files, decoding, cache, config, with no UI), `LoupeRender` (Metal), `LoupeSettings` and the app, on top of the shared packages HomeScreenKit, InfoPanelKit, SettingsKit and StashKit. About 38 000 lines of Swift; scripts build the decoders and assemble the `.app`. |
| **Tests** | 1 789 tests in Swift Testing, including pixel-exact render tests against Core Graphics and a CPU reference; `LoupeBench` for decoding, rendering and browsing numbers; CI on GitHub Actions. |

## Install

Loupe needs macOS 26 or later: on Apple Silicon, or on an Intel Mac with macOS 26 (every release has a `macOS-x86_64` zip, which the cask picks on Intel).

Finder uses the defaults you choose in **Settings → File Associations** when you double-click a supported file.

```sh
brew install --cask ampire5/tap/loupe
```

Or download the zip from [Releases](https://github.com/ampire5/Loupe/releases). Builds are not signed with an Apple Developer ID yet; the cask clears the quarantine flag for you.

**macOS won't open the downloaded app?** That is Gatekeeper refusing an unsigned build. Try to open Loupe once, then click **Open Anyway** in **System Settings → Privacy & Security**. Or clear the flag yourself:

```sh
xattr -dr com.apple.quarantine /Applications/Loupe.app
```

### Edge builds

The latest build that passed CI, not a release: unsigned, for testing. Both architectures are built from `main`. The `loupe@edge` cask replaces `loupe` and back; your settings and data stay.

```sh
brew uninstall --cask loupe                       # the release, if installed: the two casks conflict
brew install --cask ampire5/tap/loupe@edge
brew update && brew upgrade --cask loupe@edge     # every new build
brew list --cask --versions loupe@edge            # the build you have
```

The version says which commit it is: `0.1.0-22-g5e5cd47` is 22 commits after 0.1.0, at commit `5e5cd47`. Back to the
release: `brew uninstall --cask loupe@edge && brew install --cask ampire5/tap/loupe`.

**If something goes wrong:**

- **`brew upgrade` finds nothing new.** Homebrew updates the tap only now and then: `brew update` first.
- **`404 Not Found` while downloading.** Only the newest edge zip is kept, so your copy of the tap points at one that is
  gone (or a build is being published right now, which takes a minute): `brew update`, then install or upgrade again.
- **`SHA256 mismatch`.** The same build was published again with a new zip. `brew update`, delete the stale download,
  try again:

  ```sh
  rm -f "$(brew --cache --cask loupe@edge)"
  brew upgrade --cask loupe@edge
  ```

- **`Cask 'loupe' conflicts with 'loupe@edge'`.** Only one of the two can be installed: uninstall the other first.
- **A half-installed or broken app.** `brew reinstall --cask loupe@edge`. If Homebrew insists it is installed while the
  app is gone: `brew uninstall --force --cask loupe@edge`, then install again.
- **The build itself is broken** (crashes, something stopped working). Go back to the release and wait for the next
  build; older edge builds are not kept. Please [report it](https://github.com/ampire5/Loupe/issues/new?template=bug_report.yml)
  with the version from `brew list --cask --versions loupe@edge`.
- **It misbehaves even on the release.** Your settings may be the cause. Quit Loupe and move them aside, and it starts
  with the defaults: `mv ~/.config/loupe ~/.config/loupe.bak`. To remove all its data, see Uninstall below.

### Build from source

You need macOS 26 or later and the Command Line Tools (`xcode-select --install`); Xcode is optional (its `actool` builds the Liquid Glass app icon). The scripts build for the Mac's own architecture; `DEPS_ARCH=x86_64` before them builds for Intel Macs on Apple Silicon (with `nasm` too; the tests then run under Rosetta).

One branch, two toolchains: CI builds arm64 with the newest Xcode and x86_64 (Intel Macs, which stop at macOS 26) with Xcode 26. Code for a newer macOS goes under `if #available(macOS 27, *)`, and an API that only the newer SDK has also under a compiler check (`#if compiler(>=…)`), so the Xcode 26 build still compiles; Intel-only paths go under `#if arch(x86_64)` or a check of the GPU (`MetalContext.supportsSRGBWrites`).

```sh
brew install cmake ninja pkgconf
scripts/make-app.sh --install      # → ~/Applications/Loupe.app
```

Run `scripts/make-app.sh` for a local test build. Its `build/Loupe.app` omits the Playback extension point, so it
does not add an entry to System Settings → General → Login Items & Extensions. `--install` adds the declaration
to the installed copy. Use `--distribution` to package Playback in `build/Loupe.app` for distribution, as CI does
for release and Homebrew Edge builds.

Loupe links its archive and image decoders statically. `scripts/build-deps.sh` pins libarchive, unarr, libjpeg-turbo, brotli, highway and libjxl with [Loupe's DC preview patch](third_party/libjxl/dc-preview.patch). The same recipe provides libde265 and libheif for LoupeBench. `scripts/deps.sh` downloads the prebuilt libraries into `.deps/<arch>` or builds them from source when the recipe has no prebuilt archive yet. `make-app.sh` checks the resulting binary's library paths, so the app runs without Homebrew. Use the build scripts to give SwiftPM the pinned headers and libraries.

### Uninstall

```sh
brew uninstall --cask loupe          # the app
brew uninstall --zap --cask loupe    # the app and all its data
```

Loupe keeps its data in three places, which `--zap` removes:

- `~/.config/loupe` — your settings, bindings and Dock icons.
- `~/Library/Application Support/Loupe` — Recent, sessions and per-folder settings.
- `~/Library/Caches/Loupe` — the thumbnail cache.

### Advanced thumbnail encoding

Thumbnails use ImageIO JPEG at quality 80 by default. Choose format and quality in **Settings → Strip → Thumbnails**. These per-app preferences `thumbnail-format` (`jpeg`, `heic`, `avif`) and `thumbnail-quality` (10–100) apply on the next launch; an unavailable encoder falls back to JPEG. For example:

```sh
defaults write local.loupe thumbnail-format -string jpeg
defaults write local.loupe thumbnail-quality -int 80
```

Changing either preference rebuilds the disposable thumbnail payloads while keeping the file catalog and metadata. Last Viewed is recorded per file after an actual visible presentation and kept in the separate user-state database, including across cache cleanup. HEIC and AVIF can save space but cost more CPU; the shared codec benchmark kept JPEG as the default.

## Configure

Everything is in the Settings window (`⌘,`) — and in two plain-text files, so you can keep them in your dotfiles:

- `~/.config/loupe/loupe.conf` — about 130 `key=value` settings, mpv-style.
- `~/.config/loupe/input.conf` — key, mouse, trackpad and MX Master bindings: `<input> <action> [args]`. `Loupe --print-input-conf` prints the full template.

Set `zoom-stop-mode=off` to start with zoom stops off while keeping your `zoom-stops` list. Set `zoom-stop-breakaway` to adjust the travel needed to leave an Adaptive stop (default `0.04` scale doublings, range `0.005…0.5`). Both files reload when you switch back to Loupe; a mistake shows up in the window instead of being ignored. Your own Dock icons go in `~/.config/loupe/icons`.

The Settings window searches every setting, and its **Key Bindings** page is an editor for `input.conf`: press a key or choose a mouse button, pick the action, or go back to the built-in binding. It follows the system's light or dark look; Home and the folder browser stay dark, like a darkroom.

<p align="center"><img src="docs/images/settings-light.webp" width="49%" alt="Settings in light mode: Stash"> <img src="docs/images/settings-general.webp" width="49%" alt="Settings in dark mode: General, with the background colour and the Dock icon"></p>

## Privacy

No telemetry, no analytics, no update checks. Loupe reads your files and your shares, and talks to nothing else unless you give it a Stash address (`stash-url`); then it talks to that server only.

## Tests

```sh
scripts/test.sh           # core, ~5 s
scripts/test.sh render    # + pixel-exact render tests, ~80 s
scripts/test.sh full      # everything
```

`LoupeBench` measures decoding, thumbnails, rendering, pyramids, auto colour and the browser; `scripts/latency-matrix.sh` measures input-to-photon latency.

## Feedback, bugs and contributing

**I want to hear what you need.** If Loupe is close to what you want but not quite there, open a [feature request](https://github.com/ampire5/Loupe/issues/new?template=feature_request.yml): what you're trying to do, how you do it today, and what your collection looks like. That is what decides the [roadmap](ROADMAP.md). Questions, half-formed ideas and stories of how you use it are welcome in [Discussions](https://github.com/ampire5/Loupe/discussions).

Found a bug or a photo Loupe gets wrong? Open a [bug report](https://github.com/ampire5/Loupe/issues/new?template=bug_report.yml) with:

- your macOS version and Mac model;
- the stats bar line (`i`) or the info panel's Diagnostics (`⌘I`), which name the format, the decoder and its timings;
- a sample file, if you can share one.

Contributions are welcome. A full contributing guide is on the roadmap; until then, [Build from source](#build-from-source) and [Tests](#tests) cover the basics.

## Roadmap

See the [roadmap](ROADMAP.md) for current viewing tools, individual favorites, HDR and format support.

## Image credits

The screenshots show public-domain and openly licensed works: space images by NASA, ESA, CSA and STScI (Webb and Hubble, CC BY 4.0) and NASA (public domain); paintings and sculpture from The Metropolitan Museum of Art Open Access (CC0) and public-domain works on Wikimedia Commons (Van Gogh, Hokusai, Leonardo, Vermeer, Bruegel, Klimt, Munch, Kandinsky, Mondrian and others); historic photographs in the public domain (Library of Congress, NARA); birds and animals under CC0.

## License

[GPL-3.0](LICENSE). Loupe uses [libjxl](https://github.com/libjxl/libjxl) (BSD-3-Clause) and [libjpeg-turbo](https://libjpeg-turbo.org) (BSD-style), and the MIT-licensed packages [HomeScreenKit](https://github.com/ampire5/HomeScreenKit), [InfoPanelKit](https://github.com/ampire5/InfoPanelKit), [SettingsKit](https://github.com/ampire5/SettingsKit) and [StashKit](https://github.com/ampire5/StashKit), and [LogiHIDPP](https://github.com/ampire5/LogiHIDPP) (GPL-3.0).
