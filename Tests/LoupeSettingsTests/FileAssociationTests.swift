import Foundation
import Testing
import LoupeCore
@testable import LoupeSettings

@MainActor
struct FileAssociationTests {
    @MainActor private final class Registry {
        let loupe = URL(fileURLWithPath: "/Applications/Loupe.app")
        let other = URL(fileURLWithPath: "/Applications/Preview.app")
        var handlers: [String: AssociationHandler] = [:]
        var requests: [String] = []

        func model(change: @escaping @MainActor (String) async throws -> Void) -> FileAssociations {
            FileAssociations(appURL: loupe, lookup: { id in await self.current(id) }, assign: { id in
                self.requests.append(id)
                try await change(id)
            })
        }

        @MainActor func current(_ id: String) -> AssociationHandler { handlers[id] ?? .application(other) }
    }

    @Test func catalogCoversSupportedExtensionsWithConcreteTypes() {
        let formats = AssociationFormat.all
        let extensions = formats.flatMap { $0.extensions.split(separator: ",").map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        } }
        #expect(Set(extensions) == Playlist.mediaExtensions.union(["cbz", "cbr", "pdf"]))
        #expect(Set(formats.map(\.id)).count == formats.count)
        #expect(Set(formats.map(\.id)).isDisjoint(with: ["public.movie", "public.image", "public.zip-archive"]))
    }

    @Test func bulkSkipsChecksAndStopsAtCancellation() async {
        let formats = Array(AssociationFormat.images.prefix(6))
        let registry = Registry()
        registry.handlers[formats[0].id] = .application(registry.loupe)
        registry.handlers[formats[1].id] = .unavailable
        let model = registry.model { id in
            if id == formats[2].id { registry.handlers[id] = .application(registry.loupe) }
            if id == formats[3].id {
                registry.handlers[id] = .application(URL(fileURLWithPath: "/Applications/Alternate Viewer.app"))
            }
            if id == formats[4].id { throw NSError(domain: NSOSStatusErrorDomain, code: -128) }
        }
        await model.refresh()
        #expect(!model.canSet(formats[0]) && !model.canSet(formats[1]))
        await model.set(formats)
        #expect(registry.requests == formats[2...4].map(\.id))
        #expect(model.status == "Cancelled at AVIF. 1 changed, 1 already set, 1 unavailable, 1 failed.")
        #expect(model.failures == ["HEIF — macOS still uses /Applications/Alternate Viewer.app."])
        #expect(!model.canSet(formats[2]) && model.canSet(formats[3]))
    }

    @Test func individualAndBulkCannotOverlapPrompts() async {
        let registry = Registry()
        let formats = AssociationFormat.comics
        var pending: CheckedContinuation<Void, Never>?
        let model = registry.model { id in
            await withCheckedContinuation { pending = $0 }
            registry.handlers[id] = .application(registry.loupe)
        }
        let first = Task { await model.set([formats[0]]) }
        while pending == nil { await Task.yield() }
        await model.set(formats)
        #expect(registry.requests == [formats[0].id])
        pending?.resume()
        await first.value
        #expect(model.status == "1 changed, 0 already set.")
        #expect(!model.busy)
    }

    @Test func failuresContinueAndSingleCancellationReportsNoChange() async {
        let registry = Registry()
        let formats = AssociationFormat.comics
        let model = registry.model { id in
            if id == formats[0].id { throw CocoaError(.fileWriteNoPermission) }
            registry.handlers[id] = .application(registry.loupe)
        }
        await model.set(formats)
        #expect(registry.requests == formats.map(\.id))
        #expect(model.status == "1 changed, 0 already set, 1 failed.")
        #expect(model.failures.first?.hasPrefix("CBZ — ") == true)
        let cancelled = registry.model { _ in throw CocoaError(.userCancelled) }
        await cancelled.set([formats[0]])
        #expect(cancelled.status == "Cancelled at CBZ. 0 changed, 0 already set.")
    }
}
