# Roadmap

Loupe is made by one person in their spare time, so there are no dates here — just the order things are likely to happen in. Bugs are always fixed first. **What would make Loupe work better for you?** Tell me in a [feature request](https://github.com/ampire5/Loupe/issues/new?template=feature_request.yml): what you want to do, how you do it today, and what your collection looks like. Requests and 👍 on existing issues decide what comes next; questions and ideas are welcome in [Discussions](https://github.com/ampire5/Loupe/discussions).

## Next

- **Light, dark or system theme everywhere.** Home, the folder browser and the keys cheat sheet follow the choice in Settings, as the Settings window already does.
- **Photo favorites and viewing status.** Mark individual photos and filter by *Unviewed*.
- **Stash: write back.** Rating, O count and Organized from the viewer; `F` for full screen on the Stash tab.

## Available in 0.8.0

- Compare two local photos side by side. Open CBZ and CBR archives as folders and upscale both pages of a spread.
- Search PDFs, follow links, switch between continuous and paged reading and return to the last page.
- Browse collections by date and use adaptive covers in the Metal grid.
- Turn on Director for sequences and stories. Classic stays available while Director is enabled.
- Navigate long images one screen at a time and use calibrated trackball input.

## Earlier milestones

- Favorite folders appear in the sidebar and as cover cards on a Favorites page.
- File View can include photos from subfolders, and sidebar folders can open in new tabs.
- Home includes Everything and Web Images search.
- The viewer has an updated toolbar and status bar, and continuous zoom can settle at configurable stops.

## Planned

- **Logitech, deeper.** More of the mouse's own features and more events worth feeling, mice connected over Bluetooth without a receiver, and more HID++ devices as people test them.
- **A contributing guide**: how to build, test and send a pull request, plus the code layout and conventions.
- **More animated image formats:** APNG, animated AVIF and JPEG XL.
- **HDR photos** shown the way macOS shows them: gain-map HEIC from the iPhone, Ultra HDR JPEG, HDR AVIF and JPEG XL on XDR and HDR displays.
- **Manual colour:** exposure, contrast, saturation and warmth per folder, built into the same colour cube as auto colour, so they cost nothing per frame.
- **Instant 100 % on 100–300 MP photos:** decode only the visible region, keep the full-resolution level sparse, and give memory back under pressure.

## Exploring

- **Media-server plugins.** A documented plugin architecture shared with [FrameScrub](https://github.com/ampire5/FrameScrub): a *source* (library, metadata, viewed marks and history) and a *transport* (local path, share, HTTP). The existing Stash integration becomes the first plugin; others — Immich, PhotoPrism, Synology Photos, Nextcloud, WebDAV, S3 — are open to the community.
- **Faster reading from network shares:** decoding while the file is still arriving, paged folder listings on slow SMB shares, a first picture from the stored thumbnail.

## Not planned

- **Developer ID signing and notarization** — not for now. Install with Homebrew (it clears the quarantine flag) or allow the app once in System Settings.
- **macOS before 26.** Loupe is built on Metal and the macOS 26 interface. Intel Macs are built for as long as they get macOS 26.
- **Editing.** Viewer colour adjustments leave the original file unchanged. Batch upscaling has a separate, explicit replacement command with backups.
