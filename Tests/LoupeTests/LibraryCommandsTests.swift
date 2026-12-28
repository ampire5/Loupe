import Foundation
import Testing
@testable import Loupe

struct LibraryCommandsTests {
    @Test func cancellationRetainsSlotUntilDelayedExit() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        // /bin/sh reads the manifest as its script. Ignore SIGTERM for
        // longer than the former timeout and touch the staged output last.
        let script = """
        trap '' TERM
        echo ready > "$1"
        sleep 1.4
        echo finished > "$1"
        """
        try Data(script.utf8).write(to: dir.appendingPathComponent("input.jsonl"))
        let output = dir.appendingPathComponent("result.jsonl")
        let task = Task {
            try await LibraryCommands.analyze(URL(fileURLWithPath: "/bin/sh"), work: dir, priority: true)
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: output.path), .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: output.path))
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Cancelled analyzer returned a result")
        } catch is CancellationError {}
        #expect(try String(contentsOf: output, encoding: .utf8) == "finished\n")
    }
}
