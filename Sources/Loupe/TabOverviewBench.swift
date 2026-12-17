#if DEBUG
import AppKit
import LoupeCore
import LoupeRender
import PDFKit

/// Measures the production overview in real AppKit windows, with fixture setup outside every timed interval.
@MainActor enum TabOverviewBench {
    static func run(first: URL, second: URL, pdf: URL, video: URL,
                    sources: ((ViewerWindowController, Int) -> TabOverviewSources)? = nil,
                    visibility: ((ViewerWindowController, Bool) -> Void)? = nil,
                    thumbnailInvalidations: ((ThumbnailStore, TabOverviewThumbnailEpoch) async -> AsyncStream<Void>)? = nil,
                    useWindowInput: Bool = false, closeFromMenu: ((NSWindow) async -> Bool)? = nil) async -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(closeFromMenu == nil ? .accessory : .regular)
        app.finishLaunching()
        if useWindowInput, !AppDelegate.checkTabOverviewMenuRoute() { fail("Window menu action route") }
        let photos = [first, second]
        let urls = photos + [pdf, video]
        verifyWideLayout()
        print("tabs\tround\taction\tmain-thread-ms")
        let fullscreenOnly = ProcessInfo.processInfo.environment["LOUPE_TAB_OVERVIEW_BENCH_FULLSCREEN"] == "only"
        for count in fullscreenOnly ? [1] : [1, 15, 30] {
            let reader = FileReader(threads: 1)
            let cache = ImageCache(loader: MetalPyramidLoader(), reader: reader)
            let thumbs = ThumbnailStore(directory: nil, reader: reader, thumbSize: 320, limitBytes: 0)
            let positions = FolderPositions(database: nil)
            let settings = FolderSettings(database: nil)
            let history = positions.fileViews
            let registry = WindowRegistry()
            registry.tabOverviewSources = sources
            registry.onTabOverviewVisibilityChange = visibility
            registry.tabOverviewThumbnailInvalidations = thumbnailInvalidations
            await thumbs.setOnThumbnail { url in
                Task { @MainActor in NotificationCenter.default.post(name: .thumbnailChanged, object: url) }
            }
            registry.makeController = { [unowned registry] in
                let controller = ViewerWindowController(cache: cache, thumbnails: thumbs, thumbnailsReady: nil,
                    positions: positions, folderSettings: settings, recent: nil)
                registry.add(controller)
                return controller
            }
            let anchor = registry.makeController!()
            guard let window = anchor.window else { fail("missing anchor window") }
            window.tabbingMode = .disallowed
            window.setContentSize(NSSize(width: 1050, height: 720))
            window.center()
            anchor.showWindow(nil)
            window.tabbingMode = .preferred
            anchor.bringToFront()
            anchor.open(first)
            await wait("photo tab") { anchor.session.image != nil }
            var deferred: [ViewerWindowController] = []
            var deferredPDF: (first: ViewerWindowController, later: ViewerWindowController)?
            if count > 1 {
                let other = addTab(to: window, registry: registry)
                other.bringToFront()
                other.open(second)
                await wait("second photo tab") { other.session.image != nil }
                let document = addTab(to: window, registry: registry)
                document.bringToFront()
                document.open(pdf)
                await wait("PDF tab") { document.pdfReader?.canvas.document != nil }
                if useWindowInput, let pdfReader = document.pdfReader, let pdfWindow = document.window {
                    pdfReader.focus()
                    pdfReader.showNavigation(.pages, pinned: false)
                    await wait("floating PDF navigation") {
                        !pdfReader.navigation.isHidden && pdfReader.navigation.frame.minX > 0
                    }
                    show(registry, window: pdfWindow)
                    guard registry.tabOverview(in: pdfWindow) != nil else { fail("overview over PDF") }
                    pdfWindow.sendEvent(keyEvent(53, characters: "\u{1b}", in: pdfWindow))
                    let repeated = keyEvent(53, characters: "\u{1b}", isRepeat: true, in: pdfWindow)
                    pdfWindow.sendEvent(repeated)
                    guard registry.tabOverview(in: pdfWindow) == nil,
                          !pdfReader.navigation.isHidden,
                          pdfReader.navigation.layer?.animation(forKey: "hiding") == nil else {
                        fail("Escape repeat reached PDF navigation")
                    }
                    pdfWindow.sendEvent(keyEvent(53, characters: "\u{1b}", type: .keyUp, in: pdfWindow))
                    pdfWindow.sendEvent(keyEvent(53, characters: "\u{1b}", in: pdfWindow))
                    guard pdfReader.navigation.isHidden ||
                          pdfReader.navigation.layer?.animation(forKey: "hiding") != nil else {
                        fail("fresh Escape did not reach PDF navigation")
                    }
                }
                let browser = addTab(to: window, registry: registry)
                browser.bringToFront()
                browser.startBrowsing(first.deletingLastPathComponent())
                let home = addTab(to: window, registry: registry)
                home.bringToFront()
                home.showHome(tab: .recent)
                registry.openComparison(photos, from: anchor)
                guard registry.controllers.last?.isShowingComparison == true else { fail("comparison tab") }
                let firstPDF = addTab(to: window, registry: registry)
                let laterPDF = addTab(to: window, registry: registry)
                firstPDF.restore(.lazy(.file(path: pdf.path, view: "pdf:0")))
                laterPDF.restore(.lazy(.file(path: pdf.path, view: "pdf:1")))
                deferredPDF = (firstPDF, laterPDF)
                deferred += [firstPDF, laterPDF]
                let movie = addTab(to: window, registry: registry)
                movie.restore(.lazy(.file(path: video.path, view: nil)))
                deferred.append(movie)
                while registry.controllers.count < count {
                    let tab = addTab(to: window, registry: registry)
                    tab.restore(.lazy(.file(path: photos[deferred.count % photos.count].path, view: nil)))
                    deferred.append(tab)
                }
                anchor.bringToFront()
                guard let stamp = try? await reader.stamp(pdf, priority: ReadPriority.background) else { fail("PDF fixture stamp") }
                let request = ThumbnailRequest(files: [pdf], current: 0, visible: [0], isKey: false, visibleOnly: true)
                await thumbs.setRequest(window: -1, request, stamps: [pdf: stamp])
                await waitAsync("ready PDF cover") { await thumbs.status(pdf) == .ready }
            }
            await wait("native group of \(count)") {
                (window.tabGroup?.windows.count ?? 1) == count && (window.tabGroup?.selectedWindow ?? window) === window
            }
            if closeFromMenu != nil {
                app.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                await wait("native fixture becomes key") { NSApp.keyWindow === window }
            }
            // Let the already-visible source settle before taking the history and activity baseline.
            _ = await history.lastViewed(urls)
            var peakPreviewBytes = 0
            for round in 1...5 {
                let before = await history.lastViewed(urls)
                let ranks = registry.controllers.map(registry.activityRank)
                let firstResponder = window.firstResponder
                time(count, round, round == 1 ? "show-first" : "show-return") {
                    show(registry, window: window)
                    window.contentView?.layoutSubtreeIfNeeded()
                }
                guard let overview = registry.tabOverview(in: window) else { fail("overview did not open") }
                let nativeIDs = (window.tabGroup?.windows ?? [window]).compactMap {
                    ($0.windowController as? ViewerWindowController)?.session.cacheID.raw
                }
                guard overview.filteredIDs == nativeIDs, nativeIDs.count == count,
                      overview.focusedID == anchor.session.cacheID.raw else { fail("native tab order or initial focus") }
                if count > 1 {
                    let kinds = Set(overview.filteredKinds)
                    guard Set([TabOverviewCard.Kind.pdf, .comparison, .home, .fileView, .video]).isSubset(of: kinds) else {
                        fail("missing media types in overview")
                    }
                }
                await wait("overview previews settled") { !overview.isPreviewWorkPending }
                peakPreviewBytes = max(peakPreviewBytes, overview.loadedPreviewBytes)
                time(count, round, "filter-empty") { overview.updateSearchForBench("no-such-overview-fixture-307b") }
                guard overview.filteredIDs.isEmpty, overview.focusedID == nil else { fail("no-match search") }
                time(count, round, "filter-reset") { overview.updateSearchForBench("") }
                guard overview.filteredIDs == nativeIDs else { fail("search changed native order") }
                time(count, round, "arrow-right") {
                    key(124, characters: "\u{f703}", window: window, overview: overview, useWindowInput: useWindowInput)
                }
                if count > 1, overview.focusedID == anchor.session.cacheID.raw, nativeIDs.last != anchor.session.cacheID.raw {
                    fail("arrow did not move focus")
                }
                if round == 1 {
                    TabOverviewController.applyMemoryPressure(.warning)
                    guard overview.loadedPreviewCount == 0 else { fail("memory pressure retained previews") }
                    TabOverviewController.applyMemoryPressure(.normal)
                }
                time(count, round, "cancel") {
                    key(53, characters: "\u{1b}", window: window, overview: overview, useWindowInput: useWindowInput)
                }
                guard registry.tabOverview(in: window) == nil else { fail("Escape did not dismiss overview") }
                guard window.firstResponder === firstResponder else { fail("cancelling changed first responder") }
                guard registry.controllers.map(registry.activityRank) == ranks else { fail("cancelling changed activity") }
                guard deferred.allSatisfy({ $0.pending != nil }) else { fail("cancelling opened a deferred tab") }
                guard await history.lastViewed(urls) == before else { fail("overview changed Last Viewed") }
            }
            print("\(count) tabs, peak retained preview bytes at rest \(peakPreviewBytes)")
            if count == 1 {
                verifyHeaderWithToolbar(registry, window: window)
                await verifyFocus(registry, window: window, viewer: anchor.viewerView, useWindowInput: useWindowInput)
                await verifyPreviewReplacement(in: window, id: anchor.session.cacheID.raw, url: first)
                await verifyRejectedPreviews(in: window, id: anchor.session.cacheID.raw, url: first, store: thumbs)
                await verifyManagement(registry, anchor: anchor, photos: photos, pdf: pdf,
                                       useWindowInput: useWindowInput, closeFromMenu: closeFromMenu)
            }
            if count > 1 { verifyNativeMoveScale(registry, window: window, count: count, useWindowInput: useWindowInput) }
            if let deferredPDF {
                show(registry, window: window)
                guard let overview = registry.tabOverview(in: window) else { fail("open for deferred PDF") }
                overview.updateSearchForBench(pdf.lastPathComponent)
                let firstID = deferredPDF.first.session.cacheID.raw, laterID = deferredPDF.later.session.cacheID.raw
                await wait("deferred first-page cover") { overview.previewForBench(firstID) != nil && !overview.isPreviewWorkPending }
                if thumbnailInvalidations != nil {
                    await thumbs.setViewerActivity(.current)
                    await thumbs.clear()
                    await wait("catalog invalidation replaced the displayed cover") { overview.previewForBench(firstID) == nil }
                    await thumbs.setViewerActivity(.idle)
                    await wait("ready announcement refreshed the deferred cover") { overview.previewForBench(firstID) != nil }
                }
                guard overview.previewForBench(laterID) == nil,
                      deferredPDF.first.pending != nil, deferredPDF.later.pending != nil else { fail("deferred PDF page or activation") }
                key(53, characters: "\u{1b}", window: window, overview: overview, useWindowInput: useWindowInput)
            }
            if let closing = deferred.last {
                show(registry, window: window)
                guard let overview = registry.tabOverview(in: window) else { fail("open before external close") }
                let id = closing.session.cacheID.raw
                closing.window?.close()
                await wait("closed tab removed from live overview") { !overview.filteredIDs.contains(id) }
                guard overview.filteredIDs.count == count - 1 else { fail("external close changed unrelated cards") }
                key(36, characters: "\r", window: window, overview: overview, useWindowInput: useWindowInput)
                guard registry.tabOverview(in: window) == nil, (window.tabGroup?.selectedWindow ?? window) === window else {
                    fail("Return on current tab")
                }
                show(registry, window: window)
                guard let reopened = registry.tabOverview(in: window) else { fail("reopen after external close") }
                let code: UInt16 = reopened.filteredIDs.last == reopened.focusedID ? 123 : 124
                key(code, characters: code == 123 ? "\u{f702}" : "\u{f703}", window: window, overview: reopened,
                    useWindowInput: useWindowInput)
                guard let target = reopened.focusedID, target != anchor.session.cacheID.raw else { fail("focus another tab") }
                key(36, characters: "\r", window: window, overview: reopened, useWindowInput: useWindowInput)
                await wait("Return selected another native tab") {
                    let selected = window.tabGroup?.selectedWindow?.windowController as? ViewerWindowController
                    return registry.tabOverview(in: window) == nil && selected?.session.cacheID.raw == target
                }
                await wait("preview work released") { !reopened.isPreviewWorkPending }
            }
            for tab in registry.controllers.reversed() { tab.window?.close() }
            await wait("close fixture window") { registry.controllers.isEmpty }
        }
        print("tab overview bench passed")
        exit(0)
    }

    private static func verifyManagement(_ registry: WindowRegistry, anchor: ViewerWindowController,
                                         photos: [URL], pdf: URL, useWindowInput: Bool,
                                         closeFromMenu: ((NSWindow) async -> Bool)?) async {
        guard let window = anchor.window else { fail("missing management window") }
        let owner = anchor.session.cacheID.raw
        show(registry, window: window)
        guard let single = registry.tabOverview(in: window), registry.canCloseFocusedTabInOverview(in: window) == false,
              registry.closeFocusedTabInOverview(in: window), nativeIDs(in: window) == [owner] else {
            fail("last-tab guard")
        }
        key(53, characters: "\u{1b}", window: window, overview: single, useWindowInput: useWindowInput)
        guard registry.canCloseFocusedTabInOverview(in: window) == nil else { fail("close outside overview") }

        let ordinary = addTab(to: window, registry: registry)
        ordinary.restore(.lazy(.file(path: pdf.path, view: "pdf:1")))
        let ordinaryID = ordinary.session.cacheID.raw
        let mover = addTab(to: window, registry: registry)
        mover.restore(.lazy(.file(path: photos[1].path, view: nil)))
        let moverID = mover.session.cacheID.raw
        registry.openComparison(photos, from: anchor)
        guard let comparison = registry.controllers.last, comparison.isShowingComparison,
              let other = registry.makeController?(), let otherWindow = other.window else { fail("management fixtures") }
        let comparisonID = comparison.session.cacheID.raw
        otherWindow.tabbingMode = .disallowed
        otherWindow.orderFront(nil)
        otherWindow.tabbingMode = .preferred
        _ = addTab(to: otherWindow, registry: registry)
        guard let group = window.tabGroup, let otherGroup = otherWindow.tabGroup, group !== otherGroup else {
            fail("independent native groups")
        }
        let unrelated = nativeIDs(in: otherWindow)
        func changeNativeOrder(_ change: () -> Void) {
            let wasKey = window.isKeyWindow
            change()
            group.selectedWindow = window
            if wasKey, !window.isKeyWindow { window.makeKey() }
        }
        anchor.bringToFront()
        await wait("management anchor selected") { group.selectedWindow === window }
        let ranks = registry.controllers.map(registry.activityRank)
        show(registry, window: window)
        guard let overview = registry.tabOverview(in: window), overview.filteredIDs == nativeIDs(in: window),
              overview.filteredIDs.count == 4 else { fail("management group membership") }
        for round in 1...3 {
            for id in [moverID, ordinaryID] {
                time(4, round, "pin-inactive") {
                    guard overview.clickPinForBench(id) else { fail("pin control") }
                }
            }
            guard nativeIDs(in: window).prefix(2) == [moverID, ordinaryID], overview.filteredIDs == nativeIDs(in: window),
                  group.selectedWindow === window, ordinary.pending != nil, mover.pending != nil else {
                fail("pins were not reflected in the native group")
            }
            for id in [moverID, ordinaryID] {
                time(4, round, "unpin-inactive") {
                    guard overview.clickPinForBench(id) else { fail("unpin control") }
                }
            }
            guard nativeIDs(in: window).prefix(2) == [ordinaryID, moverID] else { fail("unpin kept the old partition") }
        }
        verifySpaceInSearch(overview, window: window, useWindowInput: useWindowInput)
        key(48, characters: "\t", window: window, overview: overview, useWindowInput: useWindowInput)
        focusCard(moverID, in: overview, window: window, useWindowInput: useWindowInput)
        key(49, characters: " ", window: window, overview: overview, useWindowInput: useWindowInput)
        let pinnedOrder = nativeIDs(in: window)
        guard overview.isPinnedForBench(moverID), pinnedOrder.first == moverID, let moverWindow = mover.window else {
            fail("Space did not pin the grid's focused tab")
        }
        let gridFocus = window.firstResponder
        changeNativeOrder { group.insertWindow(moverWindow, at: group.windows.count - 1) }
        guard nativeIDs(in: window).last == moverID else { fail("AppKit did not move the pinned tab externally") }
        await wait("external order normalized in AppKit and on the cards") {
            nativeIDs(in: window) == pinnedOrder && cardsMatchNativeOrder(overview, in: window)
        }
        guard overview.focusedID == moverID, window.firstResponder === gridFocus, group.selectedWindow === window,
              ordinary.pending != nil, mover.pending != nil else { fail("normalization changed focus or opened a deferred tab") }
        key(49, characters: " ", window: window, overview: overview, useWindowInput: useWindowInput)
        guard !overview.isPinnedForBench(moverID), overview.focusedID == moverID else { fail("Space did not unpin the same tab") }
        guard registry.controllers.map(registry.activityRank) == ranks, let last = group.windows.last else {
            fail("pinning activated another tab")
        }
        changeNativeOrder { group.insertWindow(last, at: 0) }
        await wait("native order changed outside the overview") { overview.filteredIDs == nativeIDs(in: window) }
        let beforeDrop = overview.filteredIDs
        let beforeDropRanks = registry.controllers.map(registry.activityRank)
        let dragged = beforeDrop[1]
        var afterDrop = beforeDrop
        afterDrop.swapAt(1, 2)
        time(4, 1, "drop-inactive") {
            guard overview.attemptDropForBench(dragged, toGap: 3, from: beforeDrop) else { fail("valid drop refused") }
        }
        guard nativeIDs(in: window) == afterDrop, overview.filteredIDs == afterDrop else { fail("drop did not reorder native tabs") }
        key(53, characters: "\u{1b}", window: window, overview: overview, useWindowInput: useWindowInput)
        show(registry, window: window)
        guard registry.tabOverview(in: window) === overview else { fail("reopen after model drop") }
        let beforeMove = overview.filteredIDs
        let ownerIndex = beforeMove.firstIndex(of: owner)!
        let moveLeft = ownerIndex > 0
        var expected = beforeMove
        expected.swapAt(ownerIndex, ownerIndex + (moveLeft ? -1 : 1))
        key(48, characters: "\t", window: window, overview: overview, useWindowInput: useWindowInput)
        time(4, 1, "keyboard-move-current") {
            key(moveLeft ? 123 : 124, characters: moveLeft ? "\u{f702}" : "\u{f703}", modifiers: [.option, .shift],
                window: window, overview: overview, useWindowInput: useWindowInput)
        }
        guard nativeIDs(in: window) == expected, overview.filteredIDs == expected, group.selectedWindow === window else {
            fail("keyboard reorder did not keep the selected tab")
        }
        overview.updateSearchForBench(pdf.lastPathComponent)
        guard overview.filteredIDs == [ordinaryID], overview.explainsDisabledReorderForBench,
              !overview.attemptDropForBench(ordinaryID, toGap: 0, from: expected), nativeIDs(in: window) == expected else {
            fail("filtered overview allowed a drop or omitted the explanation")
        }
        overview.updateSearchForBench("")
        guard !overview.explainsDisabledReorderForBench, registry.controllers.map(registry.activityRank) == beforeDropRanks,
              ordinary.pending != nil, mover.pending != nil, nativeIDs(in: otherWindow) == unrelated else {
            fail("reorder activated another tab or affected another group")
        }

        guard overview.clickPinForBench(moverID) else { fail("moving pinned window") }
        let beforeDeparture = overview.filteredIDs
        changeNativeOrder {
            otherGroup.insertWindow(moverWindow, at: otherGroup.windows.count)
            otherGroup.selectedWindow = otherWindow
        }
        await wait("departure removed the tab from the current group") { !overview.filteredIDs.contains(moverID) }
        guard !overview.attemptDropForBench(moverID, toGap: 2, from: beforeDeparture),
              nativeIDs(in: otherWindow) == unrelated + [moverID] else { fail("stale drop affected a moved tab") }
        key(53, characters: "\u{1b}", window: window, overview: overview, useWindowInput: useWindowInput)
        guard registry.tabOverview(in: window) == nil,
              !overview.attemptDropForBench(ordinaryID, toGap: 0, from: expected) else { fail("cancel accepted a late drop") }
        registry.showTabOverview(in: otherWindow)
        let destinationOrder = [moverID] + unrelated
        guard let destination = registry.tabOverview(in: otherWindow), nativeIDs(in: otherWindow) == destinationOrder,
              cardsMatchNativeOrder(destination, in: otherWindow), destination.isPinnedForBench(moverID),
              otherGroup.selectedWindow === otherWindow, mover.pending != nil else { fail("native group lost the moved tab's pin") }
        registry.dismissTabOverview(in: otherWindow, restoreFocus: true)
        if let fullscreen = ProcessInfo.processInfo.environment["LOUPE_TAB_OVERVIEW_BENCH_FULLSCREEN"],
           fullscreen == "1" || fullscreen == "only" {
            await verifyFullscreenManagement(registry, window: window, useWindowInput: useWindowInput)
        }

        ordinary.bringToFront()
        ordinary.openPending()
        await wait("management PDF opened on page 2") { ordinary.pdfReader?.canvas.document != nil && ordinary.pdfReader?.pageIndex == 1 }
        guard let reader = ordinary.pdfReader else { fail("management PDF") }
        _ = reader.perform(.first)
        await wait("manual PDF page turn") { reader.pageIndex == 0 }
        reader.setScale(2.5)
        guard let beforePan = pdfCenter(reader) else { fail("reading point before pan") }
        let beforePanView = reader.savedView
        reader.pointer.pan(x: -80, y: 120)
        await wait("manual PDF pan changed and saved the reading point") {
            reader.savedView != beforePanView && pdfCenter(reader).map { hypot($0.x - beforePan.x, $0.y - beforePan.y) > 5 } == true
        }
        guard let readingPoint = pdfCenter(reader) else { fail("saved reading point before close") }
        anchor.bringToFront()
        await wait("management anchor selected after PDF zoom and pan") { group.selectedWindow === window }
        show(registry, window: window)
        guard let reopened = registry.tabOverview(in: window) else { fail("reopen management overview") }
        focusCard(comparisonID, in: reopened, window: window, useWindowInput: useWindowInput)
        guard reopened.focusedID == comparisonID, registry.closeFocusedTabInOverview(in: window) else {
            fail("close focused comparison")
        }
        await wait("comparison closed from overview") { !registry.hasViewer(comparison) }
        guard !registry.canReopenTab, group.selectedWindow === window else { fail("comparison entered Reopen Closed Tab") }

        reopened.updateSearchForBench(pdf.lastPathComponent)
        guard reopened.focusedID == ordinaryID, registry.canCloseFocusedTabInOverview(in: window) == true,
              let ordinaryWindow = ordinary.window else { fail("ordinary close target") }
        let veto = RefuseClose()
        let delegate = ordinaryWindow.delegate
        ordinaryWindow.delegate = veto
        _ = registry.closeFocusedTabInOverview(in: window)
        ordinaryWindow.delegate = delegate
        guard veto.attempts == 1, registry.hasViewer(ordinary), !registry.canReopenTab else { fail("AppKit close veto") }
        if let closeFromMenu {
            guard await closeFromMenu(window) else { fail("File menu close command") }
        } else {
            time(2, 1, "close-inactive") { _ = registry.closeFocusedTabInOverview(in: window) }
        }
        await wait("ordinary tab closed from overview") { !registry.hasViewer(ordinary) }
        guard registry.canReopenTab, group.selectedWindow === window, nativeIDs(in: window) == [owner] else {
            fail("ordinary tab did not enter the reopen stack")
        }
        registry.reopenClosedTab()
        await wait("reopened PDF with its saved page and zoom") {
            registry.controllers.contains { controller in
                guard controller !== ordinary, let restored = controller.pdfReader, restored.url == pdf else { return false }
                return restored.pageIndex == 0 && abs(restored.canvas.scaleFactor - 2.5) < 0.01 && pdfCenter(restored) != nil
            }
        }
        guard let restored = registry.controllers.compactMap(\.pdfReader).first(where: { $0.url == pdf }),
              let center = pdfCenter(restored) else { fail("reopened reading point") }
        let readingPointDelta = hypot(center.x - readingPoint.x, center.y - readingPoint.y)
        print("tab management reopened PDF reading point delta \(readingPointDelta) pt")
        guard readingPointDelta < 2 else { fail("reopened PDF did not reach its saved reading point") }
        anchor.bringToFront()
        await wait("management window selected after reopen") {
            group.selectedWindow === window && nativeIDs(in: window).count == 2
        }
        registry.dismissTabOverview(in: window, restoreFocus: true)
        show(registry, window: window)
        guard let current = registry.tabOverview(in: window), current.focusedID == owner else { fail("close current card") }
        key(48, characters: "\t", window: window, overview: current, useWindowInput: useWindowInput)
        time(2, 1, "close-current-keyboard") {
            key(51, characters: "\u{7f}", window: window, overview: current, useWindowInput: useWindowInput)
        }
        await wait("current tab closed from the grid") { !registry.hasViewer(anchor) }
        guard registry.tabOverview(in: window) == nil, nativeIDs(in: otherWindow) == destinationOrder else {
            fail("closing current tab affected the second group")
        }
        print("tab management verified native order, filtering, group ownership, close veto and reopen")
    }

    private static func verifyFullscreenManagement(_ registry: WindowRegistry, window: NSWindow,
                                                   useWindowInput: Bool) async {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        await wait("management window is key before entering fullscreen") { NSApp.keyWindow === window }
        if let viewer = window.windowController as? ViewerWindowController {
            window.makeFirstResponder(viewer.viewerView)
        }
        let center = NotificationCenter.default
        var entered = false, exited = false
        let enter = center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { entered = true }
        }
        let exit = center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { exited = true }
        }
        defer {
            center.removeObserver(enter)
            center.removeObserver(exit)
        }
        FileHandle.standardError.write(Data("tab management entering native fullscreen\n".utf8))
        DispatchQueue.main.async { window.toggleFullScreen(nil) }
        await wait("management window entered native fullscreen") { entered }
        FileHandle.standardError.write(Data("tab management entered native fullscreen\n".utf8))
        await withCheckedContinuation { (complete: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                show(registry, window: window)
                complete.resume()
            }
        }
        try? await Task.sleep(for: .milliseconds(150))
        guard let overview = registry.tabOverview(in: window) else { fail("missing fullscreen overview") }
        let order = nativeIDs(in: window)
        let tab = order[1]
        guard overview.clickPinForBench(tab), nativeIDs(in: window).first == tab,
              cardsMatchNativeOrder(overview, in: window), window.tabGroup?.selectedWindow === window else {
            fail("pin changed the selected fullscreen tab")
        }
        try? await Task.sleep(for: .milliseconds(150))
        let pinned = nativeIDs(in: window)
        guard overview.clickPinForBench(tab), overview.attemptDropForBench(tab, toGap: 2, from: pinned),
              nativeIDs(in: window) == order else { fail("restore fullscreen native order") }
        key(53, characters: "\u{1b}", window: window, overview: overview, useWindowInput: useWindowInput)
        guard registry.tabOverview(in: window) == nil else { fail("fullscreen overview did not close") }
        DispatchQueue.main.async { window.toggleFullScreen(nil) }
        await wait("management window exited native fullscreen") { exited }
        print("tab management verified in native fullscreen")
    }

    private static func verifyNativeMoveScale(_ registry: WindowRegistry, window: NSWindow, count: Int, useWindowInput: Bool) {
        for round in 1...3 {
            show(registry, window: window)
            guard let overview = registry.tabOverview(in: window) else { fail("large group overview") }
            let original = nativeIDs(in: window)
            let first = original[0]
            let last = original[count - 1]
            time(count, round, "drop-first-to-last") {
                guard overview.attemptDropForBench(first, toGap: count, from: original) else { fail("large native drop") }
            }
            let moved = nativeIDs(in: window)
            guard moved.first != first, moved.last == first, moved[count - 2] == last,
                  window.tabGroup?.selectedWindow === window else { fail("large native group selection or drop") }
            time(count, round, "drop-last-to-first") {
                guard overview.attemptDropForBench(first, toGap: 0, from: moved) else { fail("large native reverse drop") }
            }
            guard nativeIDs(in: window) == original, let group = window.tabGroup else { fail("large native order was not restored") }
            let pinned = original[1]
            let pinnedWindow = group.windows[1]
            guard overview.clickPinForBench(pinned) else { fail("pin for large group normalization") }
            let pinnedOrder = [pinned, first] + original.dropFirst(2)
            key(53, characters: "\u{1b}", window: window, overview: overview, useWindowInput: useWindowInput)
            group.insertWindow(pinnedWindow, at: count - 1)
            group.selectedWindow = window
            guard nativeIDs(in: window).last == pinned else { fail("large group external move") }
            time(count, round, "show-normalizing-pin-order") { show(registry, window: window) }
            guard registry.tabOverview(in: window) === overview, nativeIDs(in: window) == pinnedOrder,
                  cardsMatchNativeOrder(overview, in: window), group.selectedWindow === window else {
                fail("large native group wasn't normalized before publishing cards")
            }
            guard overview.clickPinForBench(pinned), overview.attemptDropForBench(pinned, toGap: 2, from: pinnedOrder),
                  nativeIDs(in: window) == original else { fail("large native normalization fixture reset") }
            key(53, characters: "\u{1b}", window: window, overview: overview, useWindowInput: useWindowInput)
        }
    }

    private static func verifySpaceInSearch(_ overview: TabOverviewController, window: NSWindow, useWindowInput: Bool) {
        for _ in 0..<3 where !overview.focusedSearchControl {
            key(48, characters: "\t", window: window, overview: overview, useWindowInput: useWindowInput)
        }
        guard overview.focusedSearchControl, let focused = overview.focusedID else { fail("search focus for Space") }
        let space = keyEvent(49, characters: " ", in: window)
        let pinned = overview.isPinnedForBench(focused)
        guard !overview.handle(space) else { fail("overview intercepted Space from search") }
        if useWindowInput { window.sendEvent(space) }
        else { window.firstResponder?.keyDown(with: space) }
        guard overview.isPinnedForBench(focused) == pinned, overview.focusedSearchControl else { fail("search Space changed the grid") }
        if let editor = overview.searchEditorForBench {
            let range = NSRange(location: 0, length: editor.string.utf16.count)
            editor.insertText("sample", replacementRange: range)
            guard !overview.handle(space) else { fail("overview intercepted Space from the field editor") }
            editor.setMarkedText("入力", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            guard editor.hasMarkedText(), !overview.handle(space) else { fail("overview intercepted composing Space") }
            editor.unmarkText()
            editor.selectAll(nil)
            editor.deleteBackward(nil)
        }
        overview.updateSearchForBench("")
    }

    private static func pdfCenter(_ reader: PDFReaderView) -> CGPoint? {
        let canvas = reader.canvas
        guard let page = canvas.currentPage, canvas.bounds.width > 0, canvas.bounds.height > 0 else { return nil }
        return canvas.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: page)
    }

    private static func cardsMatchNativeOrder(_ overview: TabOverviewController, in window: NSWindow) -> Bool {
        let ids = nativeIDs(in: window)
        return overview.filteredIDs == ids && overview.filteredNumbersForBench == ids.indices.map { $0 + 1 }
    }

    private static func focusCard(_ id: Int, in overview: TabOverviewController, window: NSWindow, useWindowInput: Bool) {
        guard let focused = overview.focusedID, let start = overview.filteredIDs.firstIndex(of: focused),
              let destination = overview.filteredIDs.firstIndex(of: id) else { fail("tab card focus target") }
        let earlier = destination < start
        for _ in 0..<abs(destination - start) {
            key(earlier ? 123 : 124, characters: earlier ? "\u{f702}" : "\u{f703}", window: window, overview: overview,
                useWindowInput: useWindowInput)
        }
        guard overview.focusedID == id else { fail("arrow keys did not focus the intended card") }
    }

    private static func nativeIDs(in window: NSWindow) -> [Int] {
        (window.tabGroup?.windows ?? [window]).compactMap {
            ($0.windowController as? ViewerWindowController)?.session.cacheID.raw
        }
    }

    private final class RefuseClose: NSObject, NSWindowDelegate {
        var attempts = 0
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            attempts += 1
            return false
        }
    }

    private static func addTab(to window: NSWindow, registry: WindowRegistry) -> ViewerWindowController {
        let controller = registry.makeController!()
        guard let tab = controller.window else { fail("missing native tab window") }
        window.addTabbedWindow(tab, ordered: .above)
        return controller
    }

    private static func show(_ registry: WindowRegistry, window: NSWindow) {
        if NSApp.keyWindow === window { registry.showTabOverview() }
        else { registry.showTabOverview(in: window) }
    }

    static func verifyWideLayout() {
        let suite = "org.loupe.tab-overview-bench.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { fail("isolated tab overview defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 3_000, height: 700),
                              styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        let card = TabOverviewCard(id: 1, number: 1, name: "Folder", folder: "/Folder", kind: .fileView,
                                   rank: 0, preview: .none)

        func showOverview() -> TabOverviewController {
            let overview = TabOverviewController(defaults: defaults)
            overview.present(in: window, cards: [card], current: card.id, requestPreview: { _, _ in .init() },
                             onChoose: { _ in }, onCancel: {})
            return overview
        }

        let overview = showOverview()
        window.setContentSize(NSSize(width: 3_000, height: 700))
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        let frames = overview.layoutFramesForBench
        guard frames.bounds.width >= 2_900, let cardFrame = frames.firstCard,
              abs(frames.search.midX - frames.bounds.midX) < 1, (380...500).contains(frames.search.width),
              abs(cardFrame.midX - frames.bounds.midX) < 12, (250...300).contains(cardFrame.width) else {
            fail("ultrawide overview search and single-card layout")
        }

        overview.resizeThumbnailsForBench(to: 190)
        guard let small = overview.layoutFramesForBench.firstCard,
              small.width < cardFrame.width, small.height < cardFrame.height else {
            fail("overview slider did not shrink the card and preview")
        }
        overview.resizeThumbnailsForBench(to: 400)
        guard let large = overview.layoutFramesForBench.firstCard,
              large.width > cardFrame.width, large.height > cardFrame.height else {
            fail("overview slider did not enlarge the card and preview")
        }
        overview.dismiss(restoreFocus: false)
        let recreated = showOverview()
        defer { recreated.dismiss(restoreFocus: false) }
        guard recreated.layoutFramesForBench.firstCard?.size == large.size else {
            fail("overview slider setting did not survive controller recreation")
        }

        let another = TabOverviewCard(id: 2, number: 2, name: "Other", folder: "/Other", kind: .fileView,
                                      rank: 0, preview: .none)
        recreated.update(cards: [card, another], current: card.id)
        let wide = recreated.layoutFramesForBench
        guard let wideCard = wide.firstCard, recreated.cardFrameForBench(at: 1)?.midY == wideCard.midY else {
            fail("wide overview did not place two large thumbnails on the same row")
        }

        window.setContentSize(NSSize(width: 500, height: 700))
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        let narrow = recreated.layoutFramesForBench
        guard narrow.bounds.width < 550, let narrowCard = narrow.firstCard,
              let nextRow = recreated.cardFrameForBench(at: 1), nextRow.midY < narrowCard.midY,
              abs(nextRow.midX - narrowCard.midX) < 1, abs(narrowCard.midX - narrow.bounds.midX) < 12,
              narrowCard.width <= large.width + 1, narrowCard.minX >= narrow.bounds.minX,
              narrowCard.maxX <= narrow.bounds.maxX else {
            fail("large overview thumbnails did not reflow to one column in a narrow window")
        }
    }

    private static func verifyHeaderWithToolbar(_ registry: WindowRegistry, window: NSWindow) {
        guard let toolbar = window.toolbar, let content = window.contentView,
              window.styleMask.contains(.fullSizeContentView) else { fail("full-size content window with a toolbar") }
        let savedToolbarVisibility = toolbar.isVisible, savedTransparency = window.titlebarAppearsTransparent
        toolbar.isVisible = true
        window.titlebarAppearsTransparent = false
        defer {
            toolbar.isVisible = savedToolbarVisibility
            window.titlebarAppearsTransparent = savedTransparency
        }
        let savedFocus = window.firstResponder
        show(registry, window: window)
        content.layoutSubtreeIfNeeded()
        guard toolbar.isVisible, window.contentLayoutRect.maxY < content.convert(content.bounds, to: nil).maxY,
              let overview = registry.tabOverview(in: window), overview.headerIsHittable else {
            fail("the opaque toolbar covered the overview's search or Close control")
        }
        let unrelated = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        registry.dismissTabOverview(in: unrelated, restoreFocus: true)
        guard registry.tabOverview(in: window) === overview else { fail("another window dismissed the overview") }
        registry.dismissTabOverview(in: window, restoreFocus: true)
        guard registry.tabOverview(in: window) == nil, window.firstResponder === savedFocus else {
            fail("owner dismissal did not restore focus")
        }
    }

    private static func verifyFocus(_ registry: WindowRegistry, window: NSWindow, viewer: NSView, useWindowInput: Bool) async {
        let saved = window.firstResponder
        for (code, characters) in [(UInt16(49), " "), (36, "\r")] {
            show(registry, window: window)
            guard let overview = registry.tabOverview(in: window), overview.focusedSearchControl,
                  overview.allowsFirstResponder(window.firstResponder), !overview.allowsFirstResponder(viewer),
                  !overview.allowsFirstResponder(nil) else { fail("initial overview focus ownership") }
            if useWindowInput {
                // A delayed reader or browser completion tries to focus a covered view from a later main-actor turn.
                let keptFocus = await withCheckedContinuation { result in
                    DispatchQueue.main.async {
                        let focused = window.firstResponder
                        result.resume(returning: !window.makeFirstResponder(viewer) && window.firstResponder === focused)
                    }
                }
                guard keptFocus else { fail("a delayed viewer focus request displaced overview search") }
            }
            key(48, characters: "\t", modifiers: .shift, window: window, overview: overview, useWindowInput: useWindowInput)
            guard overview.focusedCloseControl else { fail("Shift-Tab did not focus the Close button") }
            let event = keyEvent(code, characters: characters, in: window)
            guard !overview.handle(event) else { fail("overview intercepted the Close button's activation key") }
            if useWindowInput { window.sendEvent(event) }
            else { window.firstResponder?.keyDown(with: event) }
            guard registry.tabOverview(in: window) == nil, window.firstResponder === saved else {
                fail("Close button activation did not dismiss and restore focus")
            }
        }
    }

    private static func verifyPreviewReplacement(in window: NSWindow, id: Int, url: URL) async {
        let overview = TabOverviewController()
        let oldPicture = picture(red: 1, blue: 0), newPicture = picture(red: 0, blue: 1)
        let oldStamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 1), size: 2)
        let newStamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 2), size: 2)
        func card(_ stamp: FileStamp) -> TabOverviewCard {
            TabOverviewCard(id: id, number: 1, name: url.lastPathComponent, folder: "", kind: .photo, rank: 1,
                            preview: .files([url], applyingOrientation: true, revisions: [stamp]))
        }
        var oldRequest: CheckedContinuation<TabOverviewPreviewResult, Never>?
        var newRequest: CheckedContinuation<TabOverviewPreviewResult, Never>?
        let original = card(oldStamp)
        overview.present(in: window, cards: [original], current: id, requestPreview: { card, _ in
            await withCheckedContinuation { continuation in
                if card == original { oldRequest = continuation }
                else { newRequest = continuation }
            }
        }, onChoose: { _ in fail("unexpected tab choice") }, onCancel: {})
        await wait("old preview request") { oldRequest != nil }
        overview.update(cards: [card(newStamp)], current: id)
        oldRequest?.resume(returning: TabOverviewPreviewResult(images: [oldPicture]))
        await wait("replacement preview request") { newRequest != nil }
        guard overview.previewForBench(id) == nil else { fail("late preview was published for a replaced source") }
        newRequest?.resume(returning: TabOverviewPreviewResult(images: [newPicture]))
        await wait("replacement preview publication") { !overview.isPreviewWorkPending }
        guard overview.previewForBench(id) === newPicture else { fail("replacement preview was dropped") }
        overview.dismiss(restoreFocus: true)
    }

    private static func verifyRejectedPreviews(in window: NSWindow, id: Int, url: URL, store: ThumbnailStore) async {
        let overview = TabOverviewController()
        let card = TabOverviewCard(id: id, number: 1, name: url.lastPathComponent, folder: "", kind: .photo, rank: 1,
                                   preview: .files([url], applyingOrientation: true, revisions: [nil]))
        let image = picture(red: 1, blue: 0)
        let epoch = TabOverviewThumbnailEpoch()
        let revoked = await store.currentTabOverviewThumbnails([:], epoch: epoch).publication
        epoch.invalidate()
        var requests = 0
        var attempt = 1
        overview.present(in: window, cards: [card], current: id, requestPreview: { _, _ in
            requests += 1
            guard requests == attempt else { fail("retried a rejected preview without invalidation") }
            return TabOverviewPreviewResult(images: [image], publication: attempt == 2 ? revoked : nil)
        }, isPreviewSourceCurrent: { _ in attempt != 1 }, onChoose: { _ in fail("unexpected tab choice") }, onCancel: {})
        for expected in 1...3 {
            attempt = expected
            if expected > 1 { overview.thumbnailChanged(url) }
            await wait("preview attempt \(expected) settled") { requests == expected && !overview.isPreviewWorkPending }
            if expected < 3 {
                guard overview.previewForBench(id) == nil, overview.loadedPreviewBytes == 0 else { fail("published rejected preview") }
            } else if overview.previewForBench(id) !== image { fail("invalidation did not restore preview") }
        }
        overview.dismiss(restoreFocus: true)
    }

    private static func picture(red: CGFloat, blue: CGFloat) -> CGImage {
        guard let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { fail("fixture bitmap context") }
        context.setFillColor(red: red, green: 0, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        guard let image = context.makeImage() else { fail("fixture bitmap image") }
        return image
    }

    private static func key(_ code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = [], window: NSWindow,
                            overview: TabOverviewController, useWindowInput: Bool) {
        let event = keyEvent(code, characters: characters, modifiers: modifiers, in: window)
        if useWindowInput { window.sendEvent(event) }
        else if !overview.handle(event) { fail("overview did not handle key \(code)") }
    }

    private static func keyEvent(_ code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = [],
                                 isRepeat: Bool = false, type: NSEvent.EventType = .keyDown, in window: NSWindow) -> NSEvent {
        guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, characters: characters,
                                          charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code)
        else { fail("could not create key \(code)") }
        return event
    }

    private static func time(_ count: Int, _ round: Int, _ action: String, _ block: () -> Void) {
        let start = cpuTime()
        block()
        let milliseconds = (cpuTime() - start) * 1_000
        print("\(count)\t\(round)\t\(action)\t\(String(format: "%.3f", milliseconds))")
    }

    private static func cpuTime() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }

    private static func waitAsync(_ reason: String, ready: () async -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(12)
        while !(await ready()) {
            guard ContinuousClock.now < deadline else { fail("timed out: \(reason)") }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func wait(_ reason: String, ready: () -> Bool) async {
        await waitAsync(reason) { ready() }
    }

    private static func fail(_ message: String) -> Never {
        print("tab overview bench failed: \(message)")
        exit(1)
    }
}
#endif
