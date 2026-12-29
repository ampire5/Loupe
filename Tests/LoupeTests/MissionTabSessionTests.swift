import Foundation
import HomeScreenKit
import LoupeCore
import Testing
@testable import Loupe

@MainActor struct MissionTabSessionTests {
    private let folder = URL(fileURLWithPath: "/Photos", isDirectory: true)

    @Test func folderAppearanceSurvivesSessionCoding() throws {
        let sessions = MissionTabSessions(folder: folder)
        let appearance = GridTabAppearance(size: 280, density: .compact, mode: .strips, order: .standard)
        sessions.current.grid = appearance
        sessions.pin(sessions.selected)
        _ = sessions.add(folder.appendingPathComponent("Second"))
        let data = try JSONEncoder().encode(sessions.snapshot())
        let snapshot = try JSONDecoder().decode(MissionTabSessions.Snapshot.self, from: data)
        let restored = MissionTabSessions(folder: folder)
        #expect(restored.restore(snapshot))
        #expect(restored.tabs.first?.grid == appearance)
        #expect(restored.current.grid == nil)
    }

    @Test func appendingSavedWindowsKeepsExistingTabsAndRemapsSelection() throws {
        let receiver = MissionTabSessions(folder: folder)
        let original = receiver.selected
        receiver.pin(original)
        let live = receiver.add(folder.appendingPathComponent("Live"))
        let source = MissionTabSessions(folder: folder.appendingPathComponent("Saved pin"))
        source.pin(source.selected)
        source.add(folder.appendingPathComponent("Saved selected"))
        source.current.view = "saved view"
        let second = MissionTabSessions(folder: folder.appendingPathComponent("Second window"))
        #expect(receiver.append([source.snapshot(), second.snapshot()]))
        #expect(receiver.tabs.map(\.pinned) == [true, true, false, false, false])
        #expect(receiver.tabs[0].id == original)
        #expect(receiver.tabs[2].id == live)
        #expect(receiver.current.folder.lastPathComponent == "Saved selected")
        #expect(receiver.current.view == "saved view")
        #expect(Set(receiver.tabs.map(\.id)).count == receiver.tabs.count)
        #expect(receiver.tabs.last?.folder.lastPathComponent == "Second window")
    }

    @Test func reopenRestoresStateWithoutReusingTheClosedIdentity() {
        let sessions = MissionTabSessions(folder: folder)
        let first = sessions.selected
        let other = folder.appendingPathComponent("Beach", isDirectory: true)
        let closed = sessions.add(other)
        sessions.current.viewer = other.appendingPathComponent("One.jpg")
        sessions.current.view = "saved"
        let last = sessions.add(folder)
        #expect(sessions.close(closed))
        #expect(sessions.selected == last)
        sessions.pin(first)
        #expect(!sessions.close(first))
        #expect(sessions.reopen())
        #expect(sessions.current.id != closed)
        #expect(sessions.tabs[1].id == sessions.selected)
        #expect(sessions.current.folder == other)
        #expect(sessions.current.viewer?.lastPathComponent == "One.jpg")
        #expect(sessions.current.view == "saved")
        #expect(!sessions.canReopen)
        #expect(!sessions.reopen())
    }

    @Test func reopenIsBoundedAndClearedBySessionRestore() {
        let sessions = MissionTabSessions(folder: folder)
        for n in 0...ClosedTabs.limit {
            let tab = sessions.add(folder.appendingPathComponent(String(n)))
            #expect(sessions.close(tab))
        }
        for n in (1...ClosedTabs.limit).reversed() {
            #expect(sessions.reopen())
            #expect(sessions.current.title == String(n))
        }
        #expect(!sessions.canReopen)
        #expect(sessions.close(sessions.selected))
        #expect(sessions.restore(sessions.snapshot()))
        #expect(!sessions.canReopen)
    }

    @Test func dropGapIsClampedToTheReceivingPinGroup() throws {
        let origin = MissionTabSessions(folder: folder)
        let receiver = MissionTabSessions(folder: folder)
        receiver.pin(receiver.selected)
        let formerLast = receiver.add(folder)
        let normal = origin.add(folder)
        let pinned = origin.add(folder)
        origin.pin(pinned)
        let moved = try #require(origin.transfer(normal, to: receiver, gap: 0))
        #expect(receiver.tabs[1].id == moved)
        #expect(receiver.tabs.last?.id == formerLast)
        let movedPin = try #require(origin.transfer(pinned, to: receiver, gap: receiver.tabs.count))
        #expect(receiver.tabs[1].id == movedPin)
        #expect(receiver.tabs.map(\.pinned) == [true, true, false, false])
        #expect(!origin.canReopen)
    }

    @Test func sameFolderTabsKeepSeparateBrowserAndViewerState() {
        let sessions = MissionTabSessions(folder: folder)
        let first = sessions.selected
        let lake = folder.appendingPathComponent("Lake", isDirectory: true)
        let file = lake.appendingPathComponent("1.jpg", isDirectory: false)
        let anchor = BrowserAnchor(id: file.path, offset: 14.5, index: 9)
        let saved = SessionSnapshot.Browser(selection: file.path, anchor: anchor, style: nil,
                                            filter: BrowserFilter(kind: .photos, text: "1"), recursive: true)
        sessions.current.folder = lake
        sessions.current.history.go(to: .folder(lake))
        sessions.current.history.remember(selection: file.path, scroll: 82, anchor: anchor)
        sessions.current.saved = saved
        sessions.current.viewer = file

        let second = sessions.add(lake)
        #expect(sessions.selected == second)
        #expect(sessions.current.title == "Lake")
        #expect(sessions.current.history.current == .folder(lake))
        #expect(!sessions.current.history.canGoBack)
        #expect(sessions.current.saved == nil)
        #expect(sessions.current.viewer == nil)

        #expect(sessions.select(first))
        #expect(sessions.current.title == "1.jpg")
        #expect(sessions.current.folder == lake)
        #expect(sessions.current.viewer == file)
        #expect(sessions.current.saved == saved)
        #expect(sessions.current.history.scroll(for: .folder(lake)) == 82)
        #expect(sessions.current.history.anchor(for: .folder(lake)) == anchor)
        #expect(sessions.current.history.canGoBack)
    }

    @Test func closingPrefersRightNeighborAndKeepsLiveIDsStable() {
        let sessions = MissionTabSessions(folder: folder)
        let first = sessions.selected
        let middle = sessions.add(folder)
        let right = sessions.add(folder)
        sessions.select(middle)
        #expect(sessions.close(middle))
        #expect(sessions.selected == right)
        #expect(!sessions.select(middle))
        #expect(!sessions.select(right))
        #expect(sessions.close(right))
        #expect(sessions.selected == first)
        #expect(!sessions.close(first))
        let fresh = sessions.add(folder)
        #expect(fresh != middle && fresh != right)
        #expect(sessions.close(first))
        #expect(sessions.selected == fresh)
        #expect(!sessions.close(middle))
    }

    @Test func pinsProtectTabsAndConstrainMovesToTheirOwnGroup() {
        let sessions = MissionTabSessions(folder: folder)
        let a = sessions.selected
        let b = sessions.add(folder)
        let c = sessions.add(folder)
        let d = sessions.add(folder)
        sessions.pin(c)
        sessions.pin(b)
        #expect(sessions.tabs.map(\.id) == [c, b, a, d])
        #expect(!sessions.close(c))
        #expect(!sessions.move(c, to: 4))
        #expect(!sessions.move(d, to: 0))
        #expect(!sessions.move(a, to: 3))
        #expect(!sessions.move(a, to: -1))
        #expect(sessions.move(a, to: 4))
        #expect(sessions.move(b, to: 0))
        #expect(sessions.tabs.map(\.id) == [b, c, d, a])
        sessions.pin(b)
        #expect(sessions.tabs.map(\.id) == [c, b, d, a])
        #expect(sessions.close(b))
        #expect(sessions.selected == d)
    }

    @Test func delayedWriteCannotReplaceAnotherSessionOrChangePinOrder() {
        let sessions = MissionTabSessions(folder: folder)
        let original = sessions.current
        let second = sessions.add(folder)
        sessions.current = original
        #expect(sessions.current.id == second)
        sessions.pin(original.id)
        sessions.select(original.id)
        sessions.current = original
        #expect(sessions.current.pinned)
        #expect(!sessions.close(original.id))
    }

    @Test func persistenceKeepsOrderedPinsAndLatestWindowState() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "logical-tabs.json")
        let store = MissionTabSessionStore(url: url)
        #expect(await store.loadWindows().isEmpty)

        let sessions = MissionTabSessions(folder: folder)
        let first = sessions.selected
        let second = sessions.add(folder)
        sessions.pin(second)
        store.save(sessions.snapshot())

        let file = folder.appending(path: "photo.jpg")
        let anchor = BrowserAnchor(id: file.path, offset: 22, index: 5)
        sessions.current.viewer = file
        sessions.current.view = "view"
        sessions.current.saved = SessionSnapshot.Browser(selection: file.path, anchor: anchor, style: nil,
            filter: BrowserFilter(kind: .photos, text: "photo"), recursive: true)
        sessions.current.history.remember(selection: file.path, scroll: 67, anchor: anchor)
        let expected = sessions.snapshot()
        let other = MissionTabSessions(folder: folder.appending(path: "Other"))
        store.saveWindows([expected, other.snapshot()])
        await store.flush()

        let loaded = await MissionTabSessionStore(url: url).loadWindows()
        #expect(loaded == [expected, other.snapshot()])
        let saved = try #require(loaded.first)
        let restored = MissionTabSessions(folder: folder)
        #expect(restored.restore(saved))
        #expect(restored.selected == second)
        #expect(restored.tabs.map(\.id) == [second, first])
        #expect(restored.current.pinned)
        #expect(restored.current.viewer == file)
        #expect(restored.current.view == "view")
        #expect(restored.current.saved == sessions.current.saved)
        #expect(restored.current.history.scroll(for: .folder(folder)) == 67)
        #expect(restored.add(folder) > second)

        var invalid = saved
        invalid.selected = -1
        let before = restored.snapshot()
        #expect(!restored.restore(invalid))
        #expect(restored.snapshot() == before)
    }

    @Test func movingPinnedSoleTabPreservesStateAndReplacesSource() throws {
        let source = MissionTabSessions(folder: folder)
        let destination = MissionTabSessions(folder: folder)
        let original = source.selected
        let placeholder = destination.selected
        let child = folder.appending(path: "Child")
        source.current.history.go(to: .folder(child))
        source.current.folder = child
        source.pin(original)
        #expect(source.transfer(original, to: destination) == nil)
        let id = try #require(source.transfer(original, to: destination, replacingDestination: true,
                                              replacingSoleSource: true))
        #expect(source.selected != original)
        #expect(source.current.start)
        #expect(!source.current.pinned)
        #expect(id != placeholder)
        #expect(destination.tabs.map(\.id) == [id])
        #expect(destination.selected == id)
        #expect(destination.current.pinned)
        #expect(destination.current.folder == child)
        #expect(destination.current.history.canGoBack)
    }
}
