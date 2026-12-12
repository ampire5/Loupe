import Foundation

enum PDFSearchReturn {
    static func record(_ term: String, recent: [String], limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        guard !term.isEmpty else { return recent }
        let older = recent.lazy.filter { term.caseInsensitiveCompare($0) != .orderedSame }
        return [term] + Array(older.prefix(limit - 1))
    }
}
