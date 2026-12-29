import AppKit
import HomeScreenModel
import Testing
@testable import Loupe

@MainActor struct FolderChromeTests {
    @Test func gridTypeMenuReflectsPreferenceWithoutChangingTileSize() throws {
        _ = NSApplication.shared
        let previous = GridTextSize.current
        let saved = UserDefaults.standard.object(forKey: "mission-grid-text-size")
        defer {
            GridTextSize.current = previous
            UserDefaults.standard.set(saved, forKey: "mission-grid-text-size")
        }
        let chrome = FolderChrome67()
        chrome.apply(snapshot: ["gen": 1, "total": 12, "title": "River", "sizes": ["photo": 180]])
        let slider = try #require(chrome.header.subviews.compactMap { $0 as? NSSlider }.first)
        let initialSize = slider.integerValue
        let counts = try #require(chrome.header.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "12 photos" })
        let menu = GridTextMenu.shared.make()
        #expect(menu.items.map(\.title) == ["Compact", "Standard", "Large"])
        #expect(menu.items.filter { $0.state == .on }.count == 1)
        #expect(menu.items.first { $0.state == .on }?.representedObject as? String == GridTextSize.current.rawValue)
        for (index, size) in GridTextSize.allCases.enumerated() {
            menu.performActionForItem(at: index)
            #expect(GridTextSize.current == size)
            #expect(counts.font?.pointSize == size.nameSize)
            #expect(slider.integerValue == initialSize)
            #expect(UserDefaults.standard.string(forKey: "mission-grid-text-size") == size.rawValue)
        }
        #expect(GridTextSize.standard.nameSize == 12)
        #expect(GridTextSize.standard.detailSize == 10)
        #expect(GridTextSize.large.nameSize > GridTextSize.standard.nameSize)
        #expect(GridTextSize.compact.nameSize < GridTextSize.standard.nameSize)
    }

    @Test func previewTitleReversesAndCannotOverwriteNewFolder() throws {
        _ = NSApplication.shared
        let chrome = FolderChrome67()
        chrome.apply(snapshot: ["gen": 1, "total": 10, "title": "Valley"])
        let labels = chrome.header.subviews.compactMap { $0 as? NSTextField }
        let title = try #require(labels.first { $0.stringValue == "Valley" })
        chrome.previewChapter("River", detail: "4 photos", reveal: 0.45, direction: 1)
        #expect(title.stringValue == "Valley")
        chrome.previewChapter("River", detail: "4 photos", reveal: 0.75, direction: 1)
        #expect(title.stringValue == "River")
        chrome.previewChapter(nil, detail: "", reveal: 0, direction: 0)
        #expect(title.stringValue == "Valley")
        #expect(title.alphaValue == 1)
        chrome.previewChapter("River", detail: "4 photos", reveal: 0.9, direction: -1)
        chrome.apply(snapshot: ["gen": 2, "total": 5, "title": "Lake"])
        chrome.previewChapter(nil, detail: "", reveal: 0, direction: 0)
        #expect(title.stringValue == "Lake")
    }

    @Test func artworkSharesTheCardRasterAndInvalidatesOnlyItsFolder() throws {
        let cache = FolderArtwork()
        let first = URL(fileURLWithPath: "/sample/one", isDirectory: true)
        let second = first.deletingLastPathComponent().appendingPathComponent("two", isDirectory: true)
        let bitmap = try #require(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(bitmap.makeImage())
        let frame = FolderArtwork.fitted(image, in: CGRect(x: 0, y: 0, width: 200, height: 90))
        #expect(frame == CGRect(x: 40, y: 0, width: 120, height: 90))
        let preview = CompactTabPreview()
        if FolderShell67.enabled {
            preview.show(image, id: first.path, symbol: "folder")
            #expect(preview.picture === image)
        }
        cache.publish(image, for: first)
        let key = try #require(cache.textureKey(image, for: first))
        cache.publish(image, for: first)
        #expect(cache.textureKey(image, for: first) == key)
        cache.publish(image, for: second)
        #expect(cache.image(first) === image)
        cache.publish(nil, for: first)
        #expect(cache.image(first) == nil)
        #expect(cache.image(second) === image)
    }

    @Test func tabArtworkIsASeparateCachedCompositionFromResidentSamples() async throws {
        let cache = FolderArtwork()
        let folder = URL(fileURLWithPath: "/sample/tab-artwork", isDirectory: true)
        func sample(_ width: Int, _ height: Int) throws -> CGImage {
            let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            return try #require(bitmap.makeImage())
        }
        let card = try sample(150, 100)
        let portrait = try sample(60, 100)
        let landscape = try sample(150, 100)
        cache.publish(card, for: folder, components: [portrait, landscape])
        #expect(cache.tabImage(folder) == nil)
        let tab = try #require(await cache.composeCachedTab(folder))
        #expect(tab.width == 484 && tab.height == Int(FolderArtwork.tabSize.height))
        #expect(cache.image(folder) === card)
        #expect(cache.tabImage(folder) === tab)
        #expect(await cache.composeCachedTab(folder) === tab)
        let size = CGSize(width: 484, height: tab.height == 144 ? 336 : 144)
        #expect(cache.needsTabLayout(folder, size: size))
        let resized = try #require(await cache.composeCachedTab(folder, size: size))
        #expect(resized.height == Int(size.height))
        #expect(!cache.needsTabLayout(folder, size: size))
        #expect(cache.image(folder) === card)
        cache.publish(landscape, for: folder, components: [portrait])
        #expect(await cache.composeCachedTab(folder) === portrait)
        cache.publish(nil, for: folder)
        #expect(cache.tabImage(folder) == nil)
    }

    @Test func releaseBadgesUseSourceDimensionsOnlyOnce() {
        let photo = FileFacts(width: 6000, height: 4000)
        let mp = "24\u{a0}MP"
        #expect(NativeFolderPresentation.photoBadges(photo, format: "jpg", inline: true) == [mp, "6000 × 4000"])
        #expect(NativeFolderPresentation.photoBadges(photo, format: "jpg", inline: false) == [mp])
        #expect(NativeFolderPresentation.photoBadges(nil, format: "jpg", inline: true).isEmpty)
        let video = FileFacts(width: 3840, height: 2160, fps: 30)
        #expect(NativeFolderPresentation.photoBadges(video, format: "mov", inline: true) == ["UHD", "30p", "3840 × 2160"])
    }

    @Test func nativeControlsKeepSelectionAndRejectStaleStatus() throws {
        _ = NSApplication.shared
        let chrome = FolderChrome67()
        let snapshot: [String: Any] = [
            "gen": 6, "place": 12, "total": 320, "folders": 87, "title": "Photos",
            "selectedCount": 3, "options": ["metadata": true, "names": "auto", "style": "square"] as [String: Any],
            "sizes": ["linked": false, "folder": 220, "photo": 150] as [String: Any]
        ]
        chrome.apply(snapshot: snapshot)
        chrome.status(["gen": 5, "selectedCount": 123])
        let labels = chrome.footer.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains("3 of 320 selected"))
        var command: [String: Any] = [:]
        chrome.send = { command = $0 }
        let favorite = try #require(chrome.header.subviews.compactMap { $0 as? NSButton }.first { $0.title == "☆" })
        favorite.performClick(nil)
        #expect(command["gen"] as? Int == 6)
        #expect(command["place"] as? Int == 12)
        #expect(command["op"] as? String == "favorite")
    }

    @Test func folderControlsExposeCurrentSortAndOneSiblingMenu() throws {
        _ = NSApplication.shared
        let chrome = FolderChrome67()
        chrome.apply(snapshot: ["gen": 1, "total": 12, "title": "Mountains", "sort": "date", "ascending": false])
        let controls = chrome.header.subviews
        let sort = try #require(controls.compactMap { $0 as? NSSegmentedControl }.first { $0.segmentCount == 3 })
        #expect(sort.selectedSegment == 1)
        #expect(sort.label(forSegment: 1) == "Date ↓")
        #expect(sort.segmentStyle == .capsule)
        let buttons = controls.compactMap { $0 as? NSButton }
        #expect(!buttons.contains { $0.title == "‹" || $0.title == "›" })
        let menu = try #require(buttons.first { $0.toolTip == "Sibling folders" })
        var hits = 0
        chrome.showSiblings = { _ in hits += 1 }
        menu.performClick(nil)
        #expect(hits == 1)
    }

    @Test func controlsWrapInsideTheHeader() {
        _ = NSApplication.shared
        let chrome = FolderChrome67()
        chrome.apply(snapshot: ["total": 200, "folders": 17, "title": String(repeating: "A", count: 120),
                                "sizes": ["linked": false]])
        for width: CGFloat in [390, 670, 1040, 1680] {
            chrome.header.frame = CGRect(x: 0, y: 0, width: width, height: 400)
            chrome.header.layoutSubtreeIfNeeded()
            for view in chrome.header.subviews where !view.isHidden {
                #expect(view.frame.minX >= 0 && view.frame.maxX <= width)
                #expect(view.frame.minY >= 0 && view.frame.maxY <= chrome.headerHeight)
            }
        }
    }
    @Test func headerKeepsPhotoCountAndSingleSizeControl() throws {
        _ = NSApplication.shared
        let chrome = FolderChrome67()
        chrome.apply(snapshot: ["gen": 6, "total": 700, "folders": 0,
                                "title": String(repeating: "Long folder name ", count: 10)])
        let counts = try #require(chrome.header.subviews.compactMap { $0 as? NSTextField }
            .first { $0.stringValue == "700 photos" })
        let sliders = chrome.header.subviews.compactMap { $0 as? NSSlider }
        #expect(sliders.count == 1)

        for width: CGFloat in [390, 580, 1040] {
            chrome.header.frame = CGRect(x: 0, y: 0, width: width, height: 400)
            chrome.header.layoutSubtreeIfNeeded()
            #expect(counts.frame.width >= ceil(counts.intrinsicContentSize.width) + 8)
            #expect(counts.frame.maxX <= width)
        }
        let slider = try #require(sliders.first)
        var command: [String: Any] = [:]
        chrome.send = { command = $0 }
        _ = slider.sendAction(slider.action, to: slider.target)
        #expect(command["linked"] as? Bool == true)
        #expect(command["folder"] as? Int == 195)
    }

    @Test func folderIdentityAndViewControlsShareWideRowAndReflow() throws {
        _ = NSApplication.shared
        let chrome = FolderChrome67()
        chrome.apply(snapshot: ["gen": 6, "total": 700, "folders": 0, "title": "Archive"])
        let title = try #require(chrome.header.subviews.compactMap { $0 as? NSTextField }
            .first { $0.stringValue == "Archive" })
        let counts = try #require(chrome.header.subviews.compactMap { $0 as? NSTextField }
            .first { $0.stringValue == "700 photos" })
        let slider = try #require(chrome.header.subviews.compactMap { $0 as? NSSlider }.first)
        let sort = try #require(chrome.header.subviews.compactMap { $0 as? NSSegmentedControl }
            .first { $0.segmentCount == 3 })
        let icon = try #require(chrome.header.subviews.compactMap { $0 as? NSImageView }.first)

        chrome.header.frame = CGRect(x: 0, y: 0, width: 1140, height: 200)
        chrome.header.layoutSubtreeIfNeeded()
        let wideHeight = chrome.headerHeight
        #expect(title.font?.pointSize == 28)
        #expect(!icon.isHidden && icon.frame.maxX < title.frame.minX)
        #expect(counts.frame.minX == title.frame.minX)
        #expect(counts.frame.minY > title.frame.minY)
        #expect(sort.frame.minX > title.frame.maxX)
        #expect(sort.frame.midY == slider.frame.midY)
        #expect(sort.frame.midY < counts.frame.maxY)

        chrome.header.frame = CGRect(x: 0, y: 0, width: 640, height: 200)
        chrome.header.layoutSubtreeIfNeeded()
        #expect(chrome.headerHeight > wideHeight)
        #expect(sort.frame.minY >= counts.frame.maxY)
        #expect(slider.frame.minY >= counts.frame.maxY)

        chrome.header.frame = CGRect(x: 0, y: 0, width: 1140, height: 200)
        chrome.header.layoutSubtreeIfNeeded()
        #expect(chrome.headerHeight == wideHeight)
        #expect(sort.frame.minX > title.frame.maxX)
    }

    @Test func footerReservesRoomForSelectionAndFreeSpace() throws {
        _ = NSApplication.shared
        let chrome = FolderChrome67()
        chrome.apply(snapshot: ["gen": 6, "total": 38, "selectedCount": 1,
                                "volume": "≈ 240 GB free of 1 TB"])
        chrome.status(["gen": 6, "cached": 990, "jpegKB": 12345])
        let labels = chrome.footer.subviews.compactMap { $0 as? NSTextField }
        let selection = try #require(labels.first { $0.stringValue == "1 of 38 selected" })
        let volume = try #require(labels.first { $0.stringValue.contains("free") })
        let cache = try #require(chrome.footer.subviews.compactMap { $0 as? NSButton }.first)

        for width: CGFloat in [310, 390, 670, 1040] {
            chrome.footer.frame = CGRect(x: 0, y: 0, width: width, height: chrome.footerHeight)
            chrome.footer.layoutSubtreeIfNeeded()
            #expect(selection.frame.width >= ceil(selection.intrinsicContentSize.width) + 8)
            #expect(volume.frame.width >= ceil(volume.intrinsicContentSize.width) + 8)
            #expect(selection.frame.maxX <= volume.frame.minX)
            if !cache.isHidden {
                #expect(selection.frame.maxX <= cache.frame.minX)
                #expect(cache.frame.maxX <= volume.frame.minX)
            }
            for view in chrome.footer.subviews where !view.isHidden {
                #expect(view.frame.minX >= 0 && view.frame.maxX <= width)
            }
            if width == 310 { #expect(cache.isHidden) }
            if width == 1040 { #expect(!cache.isHidden) }
        }
    }
}
