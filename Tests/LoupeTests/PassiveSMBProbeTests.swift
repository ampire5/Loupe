import AppKit
import Foundation
import LoupeCore
import Testing
@testable import Loupe

struct PassiveSMBProbeTests {
    @Test(.timeLimit(.minutes(3)), .enabled(if: ProcessInfo.processInfo.environment["LOUPE_THUMB_PROBE_FOLDER"] != nil
        && ProcessInfo.processInfo.environment["LOUPE_THUMB_PROBE_EXECUTABLE"] != nil))
    func compareThumbnailGeneration() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LOUPE_THUMB_PROBE_FOLDER"])
        let executable = try #require(ProcessInfo.processInfo.environment["LOUPE_THUMB_PROBE_EXECUTABLE"])
        let previousArguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = previousArguments
        arguments["LibraryPreviewExecutable"] = executable
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(previousArguments, forName: UserDefaults.argumentDomain) }
        let classifier = try #require(LibraryCommands.passiveClassifier)
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let files = Array(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { Playlist.imageExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }.prefix(48))
        try #require(files.count == 48)
        let reader = FileReader(threads: 4, chunkReader: { fd, buffer, count, offset in
            if offset == 0 { _ = fcntl(fd, F_NOCACHE, 1) }
            return FileReader.pread(fd, buffer, count, offset)
        })
        var stamps: [URL: FileStamp] = [:]
        for file in files { stamps[file] = try await reader.stamp(file, priority: 0) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for (round, mode) in ["full-off", "full-on", "viewport-off", "viewport-on", "viewport-idle"].enumerated() {
            let store = ThumbnailStore(directory: root.appendingPathComponent(String(round)), reader: reader,
                thumbSize: 512, limitBytes: 200 << 20, idleDelay: .zero)
            let started = ContinuousClock.now
            let enabled = mode == "full-on" || mode == "viewport-on" || mode == "viewport-idle"
            if enabled {
                await store.enablePassiveLibrary { rows in
                    let begin = ContinuousClock.now
                    print("PROBE", mode, "classify start", rows.count, started.duration(to: begin))
                    defer { print("PROBE", mode, "classify end", begin.duration(to: .now), "cancelled", Task.isCancelled) }
                    return try await classifier(rows)
                }
            }
            let visibleOnly = mode.hasPrefix("viewport")
            func request(_ first: Int) async {
                await store.setRequest(window: 1, ThumbnailRequest(files: files, current: first,
                    visible: Array(first..<(first + 12)), inViewCount: 12, isKey: true, isHome: true,
                    visibleOnly: visibleOnly), stamps: stamps)
            }
            func ready(_ indices: Range<Int>) async -> Int {
                var result = 0
                for i in indices where await store.status(files[i]) == .ready { result += 1 }
                return result
            }
            func wait(_ indices: Range<Int>, until deadline: ContinuousClock.Instant) async -> Int {
                while .now < deadline {
                    let count = await ready(indices)
                    if count == indices.count { return count }
                    try? await Task.sleep(for: .milliseconds(30))
                }
                return await ready(indices)
            }
            await request(0)
            let first = await wait(0..<12, until: started + .seconds(20))
            print("PROBE", mode, "visible", first, started.duration(to: .now))
            #expect(first == 12)
            if !visibleOnly || mode == "viewport-idle" {
                let count = await wait(0..<48, until: started + .seconds(45))
                print("PROBE", mode, "all", count, started.duration(to: .now))
                #expect(count == 48)
            } else {
                try await Task.sleep(until: started + .seconds(12), clock: .continuous)
                print("PROBE", mode, "ready before jump", await ready(0..<48))
                let jump = ContinuousClock.now
                await request(36)
                let count = await wait(36..<48, until: jump + .seconds(20))
                print("PROBE", mode, "jump", count, jump.duration(to: .now))
                #expect(count == 12)
            }
            await store.pausePassiveLibrary(true)
            await store.setRequest(window: 1, nil, stamps: [:])
            try await Task.sleep(for: .milliseconds(500))
        }
    }
}
