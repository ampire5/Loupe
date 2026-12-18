import CryptoKit
import Foundation

/// Distinct pages shown for one on-disk revision, independent of the current reading position.
package struct PDFPageCoverage: Equatable, Sendable {
    package struct Revision: Equatable, Sendable {
        private struct MoveIdentity: Sendable {
            let device: dev_t
            let inode: ino_t
            let size: off_t
            let modifiedSeconds: Int
            let modifiedNanoseconds: Int
        }

        let storageKey: String
        private let moveIdentity: MoveIdentity?

        init(storageKey: String) {
            self.storageKey = storageKey
            moveIdentity = nil
        }

        /// Read on a worker. The inode distinguishes replacements and ctime detects even in-place
        /// rewrites that preserve size and restore mtime.
        package init?(_ url: URL) {
            var info = stat()
            guard url.withUnsafeFileSystemRepresentation({ path in
                path.map { stat($0, &info) == 0 } ?? false
            }) else { return nil }
            // On SMB a read alone can advance ctime on every open, even between
            // the two metadata checks for the same PDFKit document.
            var fs = statfs()
            let smb = statfs(url.path, &fs) == 0 && ThumbnailLocation.string(from: &fs.f_fstypename) == "smbfs"
            self.init(info, smb: smb)
        }

        init(_ info: stat, smb: Bool = false) {
            let modified = info.st_mtimespec
            let changed = info.st_ctimespec
            moveIdentity = MoveIdentity(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                                        modifiedSeconds: modified.tv_sec, modifiedNanoseconds: modified.tv_nsec)
            let identity = "\(info.st_dev):\(info.st_ino):\(info.st_size):\(modified.tv_sec):\(modified.tv_nsec)"
            storageKey = smb ? identity + ":smb" : identity + ":\(changed.tv_sec):\(changed.tv_nsec)"
        }

        package static func == (lhs: Self, rhs: Self) -> Bool { lhs.storageKey == rhs.storageKey }

        /// The caller has witnessed a successful filesystem move after capturing this source identity.
        /// Only that path permits a new ctime or both a new device and a new inode.
        func matchesMoveDestination(_ destination: Self) -> Bool {
            guard let source = moveIdentity, let target = destination.moveIdentity,
                  source.size == target.size else { return false }
            if source.device == target.device {
                return source.inode == target.inode && source.modifiedSeconds == target.modifiedSeconds
                    && source.modifiedNanoseconds == target.modifiedNanoseconds
            }
            // A cross-volume copy may round mtime to the destination's precision. FAT stores it in
            // two-second increments. Allow one such interval in either direction for the witnessed move.
            let seconds = target.modifiedSeconds.subtractingReportingOverflow(source.modifiedSeconds)
            guard !seconds.overflow, (-2...2).contains(seconds.partialValue) else { return false }
            let difference = Duration.seconds(seconds.partialValue)
                + .nanoseconds(target.modifiedNanoseconds - source.modifiedNanoseconds)
            return (Duration.seconds(-2)...Duration.seconds(2)).contains(difference)
        }

        /// Read only on the move worker: all bytes up to 24 KiB. For larger PDFs, the witness
        /// covers only the first, middle and last 8 KiB windows.
        /// The identity check after these reads rules out changes while taking the sample.
        func moveContentSample(at url: URL) -> Data? {
            guard let size = moveIdentity?.size, size >= 0, let file = try? FileHandle(forReadingFrom: url) else {
                return nil
            }
            defer { try? file.close() }
            let window = 8 * 1024
            let entireFile = size <= 3 * window
            let length = entireFile ? Int(size) : window
            let offsets: [Int64] = entireFile ? [0] : [0, (size - Int64(window)) / 2, size - Int64(window)]
            var digest = SHA256()
            do {
                for offset in offsets {
                    try file.seek(toOffset: UInt64(offset))
                    let bytes = try file.read(upToCount: length) ?? Data()
                    guard bytes.count == length else { return nil }
                    digest.update(data: bytes)
                }
            } catch { return nil }
            guard Self(url) == self else { return nil }
            return Data(digest.finalize())
        }
    }

    /// Each open pane has its own authority to record coverage, even when it shares a revision with another pane.
    package struct Owner: Hashable, Sendable {
        private let id = UUID()
    }

    package let revision: Revision
    package let count: Int
    package let pages: IndexSet

    init(revision: Revision, count: Int, pages: IndexSet) {
        self.revision = revision
        self.count = count
        self.pages = pages
    }

    package static func merging(_ previous: IndexSet, visible: IndexSet, count: Int) -> IndexSet {
        previous.union(visible).intersection(IndexSet(integersIn: 0..<max(0, count)))
    }

    init?(revision: Revision, count: Int, encodedPages: Data) {
        guard count > 0, let ranges = try? JSONDecoder().decode([[Int]].self, from: encodedPages) else { return nil }
        var pages = IndexSet()
        for bounds in ranges {
            guard bounds.count == 2, 0 <= bounds[0], bounds[0] < bounds[1], bounds[1] <= count else { return nil }
            pages.insert(integersIn: bounds[0]..<bounds[1])
        }
        guard !pages.isEmpty else { return nil }
        self.init(revision: revision, count: count, pages: pages)
    }

    func encodePages() throws -> Data {
        try JSONEncoder().encode(pages.rangeView.map { [$0.lowerBound, $0.upperBound] })
    }
}
