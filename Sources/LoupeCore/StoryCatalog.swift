import Foundation
import os

// The Story editor makes synchronous passes over a completed event map.
// Give its background worker an independent read-only connection so random
// access never blocks the store actor or requires a playlist of mask bytes.
package final class StoryCatalog: Sendable {
    private let reader: OSAllocatedUnfairLock<SubjectIndex>
    private let ids: [URL:Int64]

    fileprivate init(path:String,ids:[URL:Int64]) throws {
        let db = try SQLiteConnection(path:path,pragmas:[],readOnly:true)
        reader = OSAllocatedUnfairLock(uncheckedState:SubjectIndex(db))
        self.ids = ids
    }

    deinit {
        // The last copy of a Story can disappear during UI teardown.
        DispatchQueue.global(qos:.utility).async { [reader] in
            reader.withLockUnchecked { $0.db.close() }
        }
    }

    package func read(_ url:URL) -> (ForegroundMap?,CropQuality?) {
        precondition(!Thread.isMainThread)
        guard let id = ids[url] else { return (nil,nil) }
        return reader.withLockUnchecked { index in
            (try? index.foregroundMaps([id])[id],try? index.qualityMaps([id])[id])
        }
    }
}

extension ThumbnailStore {
    package func storyCatalog() -> StoryCatalog? {
        guard wantsDisk, let directory else { return nil }
        return try? StoryCatalog(path:directory.appendingPathComponent("Catalog.db").path,ids:ids)
    }
}

extension CropQuality {
    package var fingerprint:Int { bytes.hashValue }
}

extension ForegroundMap {
    // Hash all planes, including changes far beyond Data's sampled prefix.
    package var fingerprint:Int {
        var hash = Hasher()
        bits.withUnsafeBytes { hash.combine(bytes:$0) }
        return hash.finalize()
    }
}
