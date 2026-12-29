import Foundation
import Testing
@testable import Loupe
@testable import LoupeCore

struct LibraryResultOrderTests {
    @Test func studioAndOrderApplyBeforePaging() async throws {
        let folder = URL(fileURLWithPath: "/Example")
        let rows = (1...60).map { i in
            LibraryGroup(files: [folder.appendingPathComponent("\(i).jpg")],
                         title: "Image \(i)", total: 60, studio: i < 59 ? "A" : "B")
        }
        let mixed = try await CollectionWeb.Order.mix.arrange(rows, studio: nil)
        #expect(mixed.studios.map { $0.1 } == [58,2])
        #expect(mixed.rows.prefix(4).map(\.title) == ["Image 1","Image 59","Image 2","Image 60"])
        #expect(Set(mixed.rows.map(\.title)).count == rows.count)
        let only = try await CollectionWeb.Order.studio.arrange(rows, studio: "B")
        #expect(only.rows.map(\.title) == ["Image 59","Image 60"])
        let sorted = try await CollectionWeb.Order.title.arrange(Array(rows.reversed()), studio: nil)
        #expect(sorted.rows.map(\.title) == rows.map(\.title))
    }
}
