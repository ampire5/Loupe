import AppKit
import LoupeCore
import Synchronization
import Testing
@testable import Loupe

@MainActor @Suite struct SettingsReloadTests {
    @Test func foregroundReloadSupersedesAnOlderFileSnapshot() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = directory.appendingPathComponent("loupe.conf")
        let input = directory.appendingPathComponent(InputConf.fileName)
        try "show-blurry=fit\n".write(to: config, atomically: true, encoding: .utf8)

        let (reads, reportRead) = AsyncStream.makeStream(of: Bool.self)
        let resume = DispatchSemaphore(value: 0)
        let settings = Settings(fileURL: config, readSnapshot: { url, preferences in
            let snapshot = SettingsFileSnapshot.read(from: url, preferences: preferences)
            if snapshot.config.showBlurry == .fit {
                reportRead.yield(Thread.isMainThread)
                _ = resume.wait(timeout: .now() + 5)
            }
            return snapshot
        })
        settings.reloadInBackground()
        var responses = reads.makeAsyncIterator()
        #expect(await responses.next() == false)
        #expect(settings.config.showBlurry == .always)

        try "show-blurry=no\n".write(to: config, atomically: true, encoding: .utf8)
        let inputText = "f fit-height\n"
        try inputText.write(to: input, atomically: true, encoding: .utf8)
        settings.reload(applyingIcon: false)
        resume.signal()
        await settings.waitForFileWork()

        #expect(settings.config.showBlurry == .no)
        #expect(settings.inputText == inputText)
        #expect(settings.inputMap == InputMap(lines: InputConf.parse(inputText).lines))
    }

    @Test func repeatedActivationReadsOnlyTheNewestRequestAfterTheCurrentRead() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = directory.appendingPathComponent("loupe.conf")
        try "show-blurry=fit\n".write(to: config, atomically: true, encoding: .utf8)

        let (reads, reportRead) = AsyncStream.makeStream(of: Bool.self)
        let resume = DispatchSemaphore(value: 0)
        let readCount = Mutex(0)
        let settings = Settings(fileURL: config, readSnapshot: { url, preferences in
            let snapshot = SettingsFileSnapshot.read(from: url, preferences: preferences)
            let count = readCount.withLock { count in count += 1; return count }
            if count == 1 {
                reportRead.yield(Thread.isMainThread)
                _ = resume.wait(timeout: .now() + 5)
            }
            return snapshot
        })
        settings.reloadInBackground()
        var responses = reads.makeAsyncIterator()
        #expect(await responses.next() == false)
        for _ in 0..<4 { settings.reloadInBackground() }
        try "show-blurry=no\n".write(to: config, atomically: true, encoding: .utf8)
        resume.signal()
        await settings.waitForFileWork()

        #expect(readCount.withLock { $0 } == 2)
        #expect(settings.config.showBlurry == .no)
    }

    @Test func rememberingAProfileWhileActivationReadsInvalidatesTheOldPreference() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let names = "[first]\nchain=face\n[second]\nchain=face\n"
        try names.write(to: directory.appendingPathComponent("detector.conf"), atomically: true, encoding: .utf8)
        let suite = "local.loupe.settings-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(ZoomKeys.profileSelection("first"), forKey: ZoomKeys.lastProfileKey)

        let (reads, reportRead) = AsyncStream.makeStream(of: String.self)
        let resume = DispatchSemaphore(value: 0)
        let config = directory.appendingPathComponent("loupe.conf")
        let settings = Settings(fileURL: config, detectorDefaults: defaults, readSnapshot: { url, preferences in
            let snapshot = SettingsFileSnapshot.read(from: url, preferences: preferences)
            reportRead.yield(snapshot.config.detectorMode)
            if snapshot.config.detectorMode == "first" { _ = resume.wait(timeout: .now() + 5) }
            return snapshot
        })
        settings.reloadInBackground()
        var responses = reads.makeAsyncIterator()
        #expect(await responses.next() == "first")
        defaults.set(ZoomKeys.profileSelection("second"), forKey: ZoomKeys.lastProfileKey)
        resume.signal()
        await settings.waitForFileWork()

        #expect(settings.config.detectorMode == "second")
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }
}
