import CoreGraphics
import Foundation
import LoupeCore

enum PDFPaperColor: Int, CaseIterable {
    case original, dark, protected

    var title: String {
        switch self {
        case .original: "Original"
        case .dark: "Dark Paper"
        case .protected: "Dark Paper · Protect Photos"
        }
    }
}

enum PDFNightPageKind: Sendable, Equatable {
    case plain, photo, uncertain

    fileprivate var keepsOriginal: Bool {
        NightPagePolicy.keepOriginal(protected: true, containsPhoto: self == .photo, certain: self != .uncertain)
    }
}

/// Each reader keeps its own certified pages. Across readers, admit one task and retain one latest request.
@MainActor final class PDFNightProtection {
    @MainActor private struct Inspection {
        weak var owner: PDFNightProtection?
        let url: URL
        let revision: PDFSearchFileRevision
        let index: Int
        let eligible: @MainActor () -> Bool
        let updated: @MainActor () -> Void

        var isCurrent: Bool { owner?.revision == revision && eligible() }

        func matches(_ other: Self) -> Bool {
            owner === other.owner && revision == other.revision && index == other.index
        }
    }

    private static var inFlight: Inspection?
    private static var latest: Inspection?
    private static var work: Task<Void, Never>?

    private var revision: PDFSearchFileRevision?
    private var results: [Int: PDFNightPageKind] = [:]
    private var order: [Int] = []

    #if DEBUG
    func inspectedPageForBench(_ index: Int) -> PDFNightPageKind? { results[index] }
    var pendingForBench: Bool { Self.inFlight?.owner === self || Self.latest?.owner === self }
    static var runningForBench: Bool { work != nil }
    #endif

    func reset() {
        suspend()
        revision = nil
        results.removeAll()
        order.removeAll()
    }

    func suspend() {
        if Self.latest?.owner === self { Self.latest = nil }
        if Self.inFlight?.owner === self { Self.work?.cancel() }
    }

    static func suspendForPressure() {
        if latest == nil, work?.isCancelled == false, let inFlight, inFlight.isCurrent {
            latest = inFlight
        }
        work?.cancel()
    }

    static func resumeAfterPressure() { startNext() }

    func darkPaper(for pages: [Int], count: Int, url: URL, revision: PDFSearchFileRevision,
                   eligible: @escaping @MainActor () -> Bool, updated: @escaping @MainActor () -> Void) -> Bool {
        if self.revision != revision {
            reset()
            self.revision = revision
        }
        guard let first = pages.first, let last = pages.last else {
            suspend()
            return false
        }
        // Warm the next or previous visit without rasterizing images or walking the document.
        let candidates = pages + [last + 1, first - 1, last + 2, first - 2]
        if eligible(), let next = candidates.first(where: { (0..<count).contains($0) && results[$0] == nil }) {
            Self.request(Inspection(owner: self, url: url, revision: revision, index: next,
                                    eligible: eligible, updated: updated))
        } else {
            suspend()
        }

        return pages.allSatisfy { results[$0]?.keepsOriginal == false }
    }

    private static func request(_ next: Inspection) {
        if let inFlight, inFlight.matches(next), work?.isCancelled == false { return }
        latest = next
        if let inFlight, inFlight.owner === next.owner || !inFlight.isCurrent { work?.cancel() }
        startNext()
    }

    private static func startNext() {
        guard work == nil, PDFPreviews.canInspectNightPages, let next = latest else { return }
        latest = nil
        guard next.isCurrent else { return }
        inFlight = next
        work = Task(priority: .utility) {
            let kind = await PDFPreviews.nightPage(url: next.url, revision: next.revision, index: next.index)
            let publish = !Task.isCancelled && next.isCurrent
            inFlight = nil
            work = nil
            if publish, let kind { next.owner?.remember(kind, at: next.index) }
            // Give the waiting reader the slot before a page arrival can request another page.
            startNext()
            if publish { next.updated() }
        }
    }

    private func remember(_ kind: PDFNightPageKind, at index: Int) {
        results[index] = kind
        order.append(index)
        if order.count > 64 { results.removeValue(forKey: order.removeFirst()) }
    }
}

/// Recognize image-bearing PDF operators without rendering, decoding images, or reading text.
enum PDFNightPageScan {
    static func classify(url: URL, revision: PDFSearchFileRevision, index: Int) -> PDFNightPageKind {
        guard !Task.isCancelled,
              let info = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .isRegularFileKey, .fileSizeKey]),
              info.volumeIsLocal == true, info.isRegularFile == true, let size = info.fileSize,
              (1...16 * 1024 * 1024).contains(size) else { return .uncertain }
        let read = try? PDFSearchFileRevision.readStable(url, matching: revision) {
            guard let document = CGPDFDocument(url as CFURL), !document.isEncrypted,
                  let page = document.page(at: index + 1) else { return PDFNightPageKind.uncertain }
            return scan(page)
        }
        return read?.value ?? .uncertain
    }

    private struct Scan {
        var result: PDFNightPageKind = .plain
        var operators = 0

        mutating func stop(_ scanner: CGPDFScannerRef, result: PDFNightPageKind = .uncertain) {
            self.result = result
            CGPDFScannerStop(scanner)
        }

        mutating func visit(_ scanner: CGPDFScannerRef) -> Bool {
            operators += 1
            guard operators <= 2_048, !Task.isCancelled else {
                stop(scanner)
                return false
            }
            return true
        }
    }

    private static func scan(_ page: CGPDFPage) -> PDFNightPageKind {
        guard !Task.isCancelled, let dictionary = page.dictionary,
              // Annotation appearance streams and page groups can draw content outside Contents.
              !CGPDFDictionaryGetObject(dictionary, "Annots", nil),
              !CGPDFDictionaryGetObject(dictionary, "Group", nil),
              boundedContents(dictionary), let table = CGPDFOperatorTableCreate() else { return .uncertain }
        defer { CGPDFOperatorTableRelease(table) }

        CGPDFOperatorTableSetCallback(table, "BI") { scanner, info in
            info!.assumingMemoryBound(to: Scan.self).pointee.stop(scanner, result: .photo)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            let scan = info!.assumingMemoryBound(to: Scan.self)
            var stream: CGPDFStreamRef?
            var subtype: UnsafePointer<CChar>?
            guard let object = PDFNightPageScan.resource(scanner, category: "XObject"),
                  CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream),
                  CGPDFDictionaryGetName(dictionary, "Subtype", &subtype),
                  let subtype, String(cString: subtype) == "Image" else {
                // A form can contain arbitrary drawing, including nested images.
                scan.pointee.stop(scanner)
                return
            }
            scan.pointee.stop(scanner, result: .photo)
        }
        CGPDFOperatorTableSetCallback(table, "Tf") { scanner, info in
            let scan = info!.assumingMemoryBound(to: Scan.self)
            guard scan.pointee.visit(scanner) else { return }
            var size: CGFloat = 0
            var subtype: UnsafePointer<CChar>?
            guard CGPDFScannerPopNumber(scanner, &size), let font = PDFNightPageScan.resourceDictionary(scanner, category: "Font"),
                  CGPDFDictionaryGetName(font, "Subtype", &subtype), let subtype,
                  ["Type0", "Type1", "MMType1", "TrueType"].contains(String(cString: subtype)) else {
                scan.pointee.stop(scanner)
                return
            }
        }
        CGPDFOperatorTableSetCallback(table, "gs") { scanner, info in
            let scan = info!.assumingMemoryBound(to: Scan.self)
            guard scan.pointee.visit(scanner) else { return }
            if let dictionary = PDFNightPageScan.resourceDictionary(scanner, category: "ExtGState"),
               !CGPDFDictionaryGetObject(dictionary, "SMask", nil),
               !CGPDFDictionaryGetObject(dictionary, "Font", nil) { return }
            scan.pointee.stop(scanner)
        }
        for name in ["scn", "SCN"] {
            CGPDFOperatorTableSetCallback(table, name) { scanner, info in
                let scan = info!.assumingMemoryBound(to: Scan.self)
                guard scan.pointee.visit(scanner) else { return }
                var pattern: UnsafePointer<CChar>?
                if CGPDFScannerPopName(scanner, &pattern) { scan.pointee.stop(scanner) }
            }
        }
        CGPDFOperatorTableSetCallback(table, "BX") { scanner, info in
            info!.assumingMemoryBound(to: Scan.self).pointee.stop(scanner)
        }
        for name in ["q", "Q", "cm", "w", "J", "j", "M", "d", "ri", "i", "m", "l", "c", "v", "y", "h", "re", "n",
                     "W", "W*", "S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "sh",
                     "BT", "ET", "Tc", "Tw", "Tz", "TL", "Tr", "Ts", "Td", "TD", "Tm", "T*", "Tj", "TJ", "'", #"""#,
                     "CS", "cs", "SC", "sc", "G", "g", "RG", "rg", "K", "k", "MP", "DP", "BMC", "BDC", "EMC"] {
            CGPDFOperatorTableSetCallback(table, name) { scanner, info in
                _ = info!.assumingMemoryBound(to: Scan.self).pointee.visit(scanner)
            }
        }
        let content = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(content) }
        var scan = Scan()
        return withUnsafeMutablePointer(to: &scan) { state in
            let scanner = CGPDFScannerCreate(content, table, state)
            defer { CGPDFScannerRelease(scanner) }
            let complete = CGPDFScannerScan(scanner)
            if state.pointee.result != .plain { return state.pointee.result }
            return complete && !Task.isCancelled ? .plain : .uncertain
        }
    }

    private static func resource(_ scanner: CGPDFScannerRef, category: String) -> CGPDFObjectRef? {
        var name: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &name), let name else { return nil }
        return CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), category, name)
    }

    private static func resourceDictionary(_ scanner: CGPDFScannerRef, category: String) -> CGPDFDictionaryRef? {
        var dictionary: CGPDFDictionaryRef?
        guard let object = resource(scanner, category: category),
              CGPDFObjectGetValue(object, .dictionary, &dictionary) else { return nil }
        return dictionary
    }

    /// Check encoded stream lengths before letting Core Graphics decode the page's operator list.
    /// The supported filters keep expansion bounded. ASCII85 can expand each 'z' to four bytes.
    private static func boundedContents(_ page: CGPDFDictionaryRef) -> Bool {
        var budget = 8 * 1024
        func accept(_ stream: CGPDFStreamRef?) -> Bool {
            guard let stream, let dictionary = CGPDFStreamGetDictionary(stream),
                  !CGPDFDictionaryGetObject(dictionary, "F", nil),
                  !CGPDFDictionaryGetObject(dictionary, "DecodeParms", nil) else { return false }
            var length: CGPDFInteger = 0
            guard CGPDFDictionaryGetInteger(dictionary, "Length", &length), (0...budget).contains(length) else { return false }
            if CGPDFDictionaryGetObject(dictionary, "Filter", nil) {
                var filter: UnsafePointer<CChar>?
                if CGPDFDictionaryGetName(dictionary, "Filter", &filter), let filter {
                    guard String(cString: filter) == "FlateDecode" else { return false }
                } else {
                    var filters: CGPDFArrayRef?
                    guard CGPDFDictionaryGetArray(dictionary, "Filter", &filters), let filters,
                          CGPDFArrayGetCount(filters) == 2,
                          CGPDFArrayGetName(filters, 0, &filter), let first = filter, String(cString: first) == "ASCII85Decode",
                          CGPDFArrayGetName(filters, 1, &filter), let second = filter, String(cString: second) == "FlateDecode",
                          length <= budget / 4 else { return false }
                    length *= 4
                }
            }
            budget -= length
            return true
        }

        var stream: CGPDFStreamRef?
        if CGPDFDictionaryGetStream(page, "Contents", &stream) { return accept(stream) }
        var streams: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(page, "Contents", &streams), let streams else {
            return !CGPDFDictionaryGetObject(page, "Contents", nil)
        }
        let count = CGPDFArrayGetCount(streams)
        guard count <= 4 else { return false }
        return (0..<count).allSatisfy { CGPDFArrayGetStream(streams, $0, &stream) && accept(stream) }
    }
}
