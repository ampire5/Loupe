import AppKit
import LoupeCore
import LoupeSettings
import Synchronization
import Testing
@testable import Loupe

@MainActor @Suite struct SettingsWriteTests {
    @Test func rapidEditsKeepTheLatestValueAndTheManualFileEdit() async throws {
        _ = NSApplication.shared
        let file = try makeConfig("strip-height=120 # keep this note\n")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let gate = DelayedWrite()
        let settings = Settings(fileURL: file, writeConfig: gate.write)
        settings.reload(applyingIcon: false)

        settings.setStripHeight(160)
        #expect(settings.config.stripHeight == 160)
        var responses = gate.started.makeAsyncIterator()
        #expect(await responses.next() == false)
        try "strip-height=120 # keep this note\nshow-blurry=no # manual\n"
            .write(to: file, atomically: true, encoding: .utf8)

        settings.setStripHeight(180)
        settings.setStripHeight(200)
        settings.reloadInBackground()
        #expect(settings.config.stripHeight == 200)
        gate.resume.signal()
        await settings.waitForFileWork()

        #expect(gate.calls.withLock { $0 } == 2)
        #expect(settings.config.stripHeight == 200)
        #expect(settings.config.showBlurry == .no)
        #expect(try String(contentsOf: file, encoding: .utf8)
                == "strip-height=200 # keep this note\nshow-blurry=no # manual\n")
    }

    @Test func aFailedMenuWriteIsTemporaryAndAnExplicitSaveAcknowledgesFailure() async throws {
        _ = NSApplication.shared
        let text = "strip-height=120 # original\n"
        let file = try makeConfig(text)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        let settings = Settings(fileURL: file)
        settings.reload(applyingIcon: false)
        var failedKeys: [String]?
        var errorCode: CocoaError.Code?
        settings.configWriteFailed = { keys, error in
            failedKeys = keys
            errorCode = (error as? CocoaError)?.code
        }

        settings.setStripHeight(180)
        await settings.waitForFileWork()
        #expect(failedKeys == ["strip-height"])
        #expect(errorCode == .fileWriteNoPermission)
        #expect(settings.config.stripHeight == 180)
        #expect(try String(contentsOf: file, encoding: .utf8) == text)

        settings.reloadInBackground()
        await settings.waitForFileWork()
        #expect(settings.config.stripHeight == 120)
        var save: Settings.SaveResult?
        settings.saveAsDefault(["strip-height": "160"]) { save = $0 }
        await settings.waitForFileWork()
        #expect(save == .failed)
        #expect(settings.config.stripHeight == 120)
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
    }

    @Test func quitKeepsInFlightAndPendingWrites() async throws {
        _ = NSApplication.shared
        let file = try makeConfig("strip-height=120\n")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let gate = DelayedWrite()
        let settings = Settings(fileURL: file, writeConfig: gate.write)
        settings.reload(applyingIcon: false)
        settings.setStripHeight(160)
        var responses = gate.started.makeAsyncIterator()
        #expect(await responses.next() == false)

        let panel = ConfigSettingsStore(fileURL: file, current: { settings.config }, reload: {},
                                        editFile: settings.editConfigFile)
        try panel.setValue("180", forKey: "strip-height")
        try panel.removeValues(forKeys: ["strip-height"])
        try panel.setValue("200", forKey: "strip-height")
        let drain = try #require(settings.stopFileWorkForQuit())
        settings.setStripHeight(240)
        #expect(Config.load(from: file).0.stripHeight == 120)
        gate.resume.signal()
        await drain.value

        #expect(Config.load(from: file).0.stripHeight == 200)
    }

    @Test func panelStopCheckboxMergesWithHandWrittenStopsInTheLatestConfig() async throws {
        _ = NSApplication.shared
        let file = try makeConfig("zoom-stops=75%,fit-width\n")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let settings = Settings(fileURL: file)
        settings.reload(applyingIcon: false)
        let panel = ConfigSettingsStore(fileURL: file, current: { settings.config }, reload: {},
                                        editFile: settings.editConfigFile)
        try "zoom-stops=telephoto,75%,fit-width # custom\n".write(to: file, atomically: true, encoding: .utf8)

        #expect(panel.enqueueZoomStop(.fitWidth, enabled: false))
        #expect(panel.enqueueZoomStop(.percent(100), enabled: true))
        await settings.waitForFileWork()

        #expect(try String(contentsOf: file, encoding: .utf8) == "zoom-stops=telephoto,75%,100% # custom\n")
    }

    @Test func anUnwritableQuitCanRetryTheSamePendingEdit() async throws {
        _ = NSApplication.shared
        let file = try makeConfig("strip-height=120\n")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        let settings = Settings(fileURL: file)
        settings.reload(applyingIcon: false)
        settings.editConfigFile(.set(key: "strip-height", value: "180"))
        await settings.stopFileWorkForQuit()?.value

        let failure = try #require(settings.quitWriteFailure())
        #expect(failure.keys == ["strip-height"])
        #expect((failure.error as? CocoaError)?.code == .fileWriteNoPermission)
        #expect(Config.load(from: file).0.stripHeight == 120)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        await settings.stopFileWorkForQuit()?.value
        #expect(settings.quitWriteFailure() == nil)
        #expect(Config.load(from: file).0.stripHeight == 180)
    }

    @Test func aSaveReceiptPublishesWrittenValuesAndNewerDetectorStateBeforeClearingSessionOverride() async throws {
        _ = NSApplication.shared
        let file = try makeConfig("pan-indicators=no\n")
        let directory = file.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let detector = directory.appendingPathComponent("detector.conf")
        let gate = DelayedWrite()
        let settings = Settings(fileURL: file, writeConfig: gate.write)
        settings.reload(applyingIcon: false)
        settings.setPanIndicators(.always)
        var saved: Settings.SaveResult?
        var modeAtReceipt: PanIndicatorMode?
        var detectorScoreAtReceipt: Double?
        settings.savePanIndicators {
            saved = $0
            modeAtReceipt = settings.panIndicators
            detectorScoreAtReceipt = settings.config.detectorSetup.score
        }
        var responses = gate.started.makeAsyncIterator()
        #expect(await responses.next() == false)
        try "score=0.93\n".write(to: detector, atomically: true, encoding: .utf8)
        settings.adoptDetectorProfiles(DetectorSetup.load(from: detector).0)
        gate.resume.signal()
        await settings.waitForFileWork()

        #expect(saved == .saved)
        #expect(modeAtReceipt == .always)
        #expect(detectorScoreAtReceipt == 0.93)
        #expect(settings.panIndicatorsOverride == nil)
    }

    private func makeConfig(_ text: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let file = directory.appendingPathComponent("loupe.conf")
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private final class DelayedWrite: Sendable {
        let (started, report) = AsyncStream.makeStream(of: Bool.self)
        let resume = DispatchSemaphore(value: 0)
        let calls = Mutex(0)

        func write(_ edits: [String: SettingsConfigEdit], to url: URL, defaults: Config) throws -> SettingsConfigFile.Document {
            let first = calls.withLock { count in
                count += 1
                return count == 1
            }
            if first {
                report.yield(Thread.isMainThread)
                _ = resume.wait(timeout: .now() + 5)
            }
            return try SettingsConfigFile.write(edits, to: url, defaults: defaults)
        }
    }
}
