import Foundation
import Vision
import CoreVideo

/// Top-left foreground occupancy. One bit per sample keeps even a complete
/// matte small enough for Metal's inline constants. No frame-time decoding.
package struct ForegroundMap: Sendable, Equatable {
    package static let side = 160
    static let plane = side*side/8
    package let bits: Data
    package var count:Int { bits.count/Self.plane }
    package init?(_ data:Data) {
        guard data.count > 0, data.count <= 4*Self.plane, data.count%Self.plane == 0 else { return nil }
        bits = data.startIndex == 0 ? data : Data(data)
    }

    package func instance(_ i:Int) -> Self? {
        guard (0..<count).contains(i) else { return nil }
        if count == 1 { return self }
        return Self(bits.subdata(in:i*Self.plane..<(i+1)*Self.plane))
    }

    package func contains(_ point:CGPoint,instance:Int = 0) -> Bool {
        guard (0..<count).contains(instance), point.x >= 0, point.y >= 0, point.x < 1, point.y < 1 else { return false }
        let i = Int(point.y*CGFloat(Self.side))*Self.side+Int(point.x*CGFloat(Self.side))
        return bits[bits.startIndex+instance*Self.plane+i/8] & (1 << (i%8)) != 0
    }

    // An instance number is local to this photograph. Never transfer it
    // across a cut, or infer a class from the silhouette.
    package func owner(of rect:CGRect) -> Int? {
        guard !rect.isEmpty else { return nil }
        var best = 0, next = 0, winner = 0
        for i in 0..<count {
            var votes = 0
            for y in 0..<5 {
                for x in 0..<5 {
                    let p = CGPoint(x:rect.minX+rect.width*(CGFloat(x)+0.5)/5,
                                    y:rect.minY+rect.height*(CGFloat(y)+0.5)/5)
                    if contains(p,instance:i) { votes += x == 2 && y == 2 ? 5 : 1 }
                }
            }
            if votes > best { next = best; best = votes; winner = i }
            else { next = max(next,votes) }
        }
        return best >= 17 && best-next >= 11 ? winner : nil
    }

    package func companions(of face:CGRect,among parts:[CGRect]) -> [CGRect] {
        guard let id = owner(of:face) else { return parts }
        let matched = parts.filter { owner(of:$0) == id }
        return matched.isEmpty ? parts.filter { owner(of:$0) == nil } : matched
    }

    /// Conservative outer envelope. Holes remain intact in the actual matte.
    package var bands:[CGRect] {
        let n = Self.side
        return bits.withUnsafeBytes { (p:UnsafeRawBufferPointer) in
            var rows = [CGRect]()
            for y in stride(from:0,to:n,by:5) {
                var lo = n, hi = 0
                for offset in y*n/8..<(y+5)*n/8 where p[offset] != 0 {
                    let x = offset%(n/8)*8
                    lo = min(lo,x+p[offset].trailingZeroBitCount)
                    hi = max(hi,x+8-p[offset].leadingZeroBitCount)
                }
                if lo < hi {
                    rows.append(CGRect(x:CGFloat(lo)/CGFloat(n),y:CGFloat(y)/CGFloat(n),
                                       width:CGFloat(hi-lo)/CGFloat(n),height:5/CGFloat(n)))
                }
            }
            return rows
        }
    }

    // A versioned empty result means Vision found no people. Legacy rows
    // can contain arbitrary foreground objects and must be remeasured.
    static func stored(_ data:Data) -> Data { Data([2])+data }

    var needsVerification:Bool {
        var count = 0, left = 0, right = 0
        bits.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in
          for i in bytes.indices where bytes[i] != 0 {
            let b = bytes[i]
            count += b.nonzeroBitCount
            switch i % (Self.side/8) {
            case 0: left += b.nonzeroBitCount
            case Self.side/8-1: right += b.nonzeroBitCount
            default: break
            }
          }
        }
        // A few stray pixels at the border can invalidate an entire seam.
        return count > Self.side*Self.side*4/5 || (1..<Self.side).contains(left)
            || (1..<Self.side).contains(right)
    }

    func verified(by support:Self) -> Data {
        var result = Data()
        for i in 0..<count {
            var plane = [UInt8](repeating:0,count:Self.plane)
            var original = 0, retained = 0
            for j in 0..<Self.plane {
                let b = bits[i*Self.plane+j]
                plane[j] = b & support.bits[j]
                original += b.nonzeroBitCount
                retained += plane[j].nonzeroBitCount
            }
            // A strong disagreement cannot safely authorize a tighter cut.
            guard retained > 0, retained*4 >= original else { return bits }
            result.append(contentsOf:plane)
        }
        return result
    }

    static func pack(_ mask:CVPixelBuffer, confidence:Bool = false) -> Data? {
        guard !Task.isCancelled,
              CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(mask,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(mask,.readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
        let w = CVPixelBufferGetWidth(mask), h = CVPixelBufferGetHeight(mask)
        let stride = CVPixelBufferGetBytesPerRow(mask), n = Self.side
        var labels = [UInt8](repeating:0,count:n*n)
        var counts = [Int](repeating:0,count:256)
        for y in 0..<n {
            let row = base.advanced(by:((2*y+1)*h/(2*n))*stride).assumingMemoryBound(to:UInt8.self)
            for x in 0..<n {
                let value = row[(2*x+1)*w/(2*n)]
                let label:UInt8 = confidence ? (value >= 96 ? 1 : 0) : value
                labels[y*n+x] = label
                counts[Int(label)] += 1
            }
        }
        let ids = (1...255).filter { counts[$0] > 0 }.sorted {
            counts[$0] == counts[$1] ? $0 < $1 : counts[$0] > counts[$1]
        }.prefix(4)
        var bytes = [UInt8](repeating:0,count:Self.plane*ids.count)
        for (i,label) in ids.enumerated() {
            for j in labels.indices where labels[j] == UInt8(label) {
                bytes[i*Self.plane+j/8] |= 1 << (j%8)
            }
        }
        return Data(bytes)
    }
}

// Reuse the Vision requests serially, outside the store actor. Each
// photograph gets an independent handler so there is no temporal carry.
package actor ForegroundAnalyzer {
    private lazy var people = VNGeneratePersonInstanceMaskRequest()

    package init() {}

    package func analyze(_ jpeg:Data) -> Data? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let handler = VNImageRequestHandler(data:jpeg,options:[:])
            var labels:ForegroundMap?
            if (try? handler.perform([people])) != nil, let found = people.results?.first,
               !found.allInstances.isEmpty, let packed = ForegroundMap.pack(found.instanceMask) {
                labels = ForegroundMap(packed)
                if labels?.needsVerification == false { return packed }
            }
            guard !Task.isCancelled else { return nil }
            // This request is stateful. Unrelated photos must not share it.
            let support = VNGeneratePersonSegmentationRequest()
            support.qualityLevel = .balanced
            support.outputPixelFormat = kCVPixelFormatType_OneComponent8
            guard (try? handler.perform([support])) != nil,
                  let buffer = support.results?.first?.pixelBuffer,
                  let packed = ForegroundMap.pack(buffer,confidence:true) else { return labels?.bits }
            guard let labels, let mask = ForegroundMap(packed) else { return labels?.bits ?? packed }
            return labels.verified(by:mask)
        }
    }
}

extension SubjectIndex {
    static let foregroundSchema = """
        CREATE TABLE IF NOT EXISTS foreground_maps(file_id INTEGER PRIMARY KEY, bits BLOB NOT NULL);
        CREATE TRIGGER IF NOT EXISTS foreground_forget AFTER DELETE ON files BEGIN
            DELETE FROM foreground_maps WHERE file_id=OLD.id;
        END;
        CREATE TRIGGER IF NOT EXISTS foreground_change AFTER UPDATE OF size,mtime ON files
        WHEN NEW.size != OLD.size OR NEW.mtime != OLD.mtime BEGIN
            DELETE FROM foreground_maps WHERE file_id=OLD.id;
        END;
        """

    func foregroundMaps(_ ids:[Int64]) throws -> [Int64:ForegroundMap] {
        let list = String(decoding:try JSONEncoder().encode(ids),as:UTF8.self)
        var result = [Int64:ForegroundMap]()
        try db.query("SELECT file_id,bits FROM foreground_maps WHERE file_id IN (SELECT value FROM json_each(?))",[.text(list)]) {
            let bytes = $0.blob(1)
            if bytes.first == 2 { result[$0.int(0)] = ForegroundMap(bytes.dropFirst()) }
        }
        return result
    }
}

extension ThumbnailStore {
    package static let personMasksReady = Notification.Name("Loupe.personMasksReady")

    package func foregroundMaps(_ urls:[URL]) -> [URL:ForegroundMap] {
        let pairs = urls.compactMap { url in ids[url].map { ($0,url) } }
        guard !pairs.isEmpty, let maps = perform("foreground maps",{ try $0.subjectIndex.foregroundMaps(pairs.map { $0.0 }) }) else { return [:] }
        var result = [URL:ForegroundMap]()
        for (id,url) in pairs { result[url] = maps[id] }
        return result
    }

    // A one-byte row is a completed negative result. Do not retry it on
    // every visit or describe it as a pending request in Show Subjects.
    private func completedMasks(_ urls:[URL]) -> Set<Int64> {
        let keys = urls.compactMap { ids[$0] }
        guard !keys.isEmpty else { return [] }
        return perform("mask status") { db -> Set<Int64> in
            let list = String(decoding:try JSONEncoder().encode(keys),as:UTF8.self)
            var found = Set<Int64>()
            try db.subjectIndex.db.query("""
                SELECT file_id FROM foreground_maps WHERE file_id IN (SELECT value FROM json_each(?))
                AND length(bits)%\(ForegroundMap.plane)=1 AND substr(bits,1,1)=x'02'
                """,[.text(list)]) { found.insert($0.int(0)) }
            return found
        } ?? []
    }

    package enum MaskStatus:Sendable { case unregistered, waiting, empty, unavailable }
    package func missingMaskStatus(_ urls:[URL]) -> [URL:MaskStatus] {
        let done = completedMasks(urls)
        var result = [URL:MaskStatus]()
        for url in urls {
            guard let id = ids[url] else { result[url] = .unregistered; continue }
            if done.contains(id) { result[url] = .empty }
            else if passive.maskQueue.contains(url) || passive.pending.contains(where:{ $0.directory == url.deletingLastPathComponent() }) {
                result[url] = .waiting
            } else { result[url] = .unavailable }
        }
        return result
    }

    // Only visited sets. Reuse the passive worker, one cached thumbnail at
    // a time. User input takes precedence even between analysis and commit.
    func prioritizeMasks(_ urls:[URL]) {
        guard passive.enabled, passive.cropQuality, !Task.isCancelled else { return }
        if !urls.isEmpty {
            guard let owner = passive.last?.window, windows[owner]?.request.isHome == false else { return }
        }
        let candidates = Self.maskOrder(urls)
        let done = completedMasks(candidates)
        let order = candidates.filter { url in
            guard let id = ids[url] else { return false }
            return !done.contains(id) && !provisional.contains(url)
        }
        guard passive.maskQueue != order else { return }
        let changedHead = passive.maskQueue.first != order.first
        passive.maskQueue = order
        // A forecast often changes only the tail. Do not restart the same
        // Vision request or extend its deadline on every such change.
        if changedHead {
            passive.maskDue = .now + .milliseconds(200)
            if passive.running.isEmpty { passive.worker?.cancel() }
        }
        if changedHead && !order.isEmpty { pump() }
        schedulePassive()
    }

    static func maskOrder(_ urls:[URL]) -> [URL] {
        var seen = Set<URL>()
        var order = [URL]()
        for url in urls where seen.insert(url).inserted {
            order.append(url)
            if order.count == PassiveLibrary.batch { break }
        }
        return order
    }

    func measureForeground(seed:Int64,db:ThumbnailDatabase,priority:URL? = nil,preview:(File,Data)? = nil) async throws -> PassiveMeasurement {
        var result = PassiveMeasurement.complete
        let analyze = passive.analyzeMask
        // A tab switch can replace the seed while Vision is suspended.
        let folder = priority?.deletingLastPathComponent() ?? passive.pending.last(where:{ $0.seed == seed })?.directory
        var updated = false
        defer {
            if updated, preview == nil, let folder {
                NotificationCenter.default.post(name:Self.personMasksReady,object:folder)
            }
        }
        let sql = db.subjectIndex.db
        let scope = priority == nil && preview == nil ? "folder=(SELECT folder FROM files WHERE id=?)" : "id=?"
        // A fresh thumbnail can be ready a second before the batched
        // width and height update. The catalog stamp must still match.
        let fresh = priority.flatMap { url in made[url].flatMap { $0.stamp == listed[url] ? $0 : nil } }
        let dimensions = fresh == nil ? "AND width>0" : ""
        var cursor:Int64 = 0
        while true {
            var batch = [(Int64,Int64,Double)]()
            try sql.query("""
                SELECT id,size,mtime FROM files f
                WHERE \(scope) AND id>? \(dimensions)
                AND NOT EXISTS(SELECT 1 FROM foreground_maps WHERE file_id=f.id
                    AND length(bits)%\(ForegroundMap.plane)=1 AND substr(bits,1,1)=x'02')
                ORDER BY id LIMIT 32
                """,[.int(preview?.0.id ?? seed),.int(cursor)]) { batch.append(($0.int(0),$0.int(1),$0.double(2))) }
            guard let last = batch.last else { return result }
            cursor = last.0
            for (id,size,mtime) in batch {
                await Task.yield()
                try Task.checkCancellation()
                guard activity == .idle, (priority == passive.maskQueue.first && maskReady) || (jobs.isEmpty && uncommitted.isEmpty), database() === db else { return .interrupted }
                if let priority {
                    guard passive.maskQueue.first == priority, ids[priority] == seed else { return result }
                } else if passive.deadline > .now || passive.pending.last?.seed != seed { return .interrupted }
                if let file = preview?.0, file.size != size || file.modified != mtime { continue }
                if let fresh, fresh.stamp.size != Int(size) || fresh.stamp.modified.timeIntervalSinceReferenceDate != mtime { continue }
                guard let jpeg = try fresh?.jpeg ?? preview?.1 ?? db.thumbnail(id)?.jpeg,
                      let data = await analyze(jpeg) else { result = .incomplete; continue }
                try Task.checkCancellation()
                guard activity == .idle, (priority == passive.maskQueue.first && maskReady) || (jobs.isEmpty && uncommitted.isEmpty), database() === db else { return .interrupted }
                if let priority {
                    guard passive.maskQueue.first == priority, ids[priority] == id,
                          let stamp = listed[priority], stamp.size == size,
                          stamp.modified.timeIntervalSinceReferenceDate == mtime else { return .interrupted }
                }
                try sql.run("""
                    INSERT OR REPLACE INTO foreground_maps(file_id,bits)
                    SELECT id,? FROM files WHERE id=? AND size=? AND mtime=?
                    """,[.blob(ForegroundMap.stored(data)),.int(id),.int(size),.double(mtime)])
                updated = true
            }
            if priority != nil || preview != nil { return result }
            if updated, let folder {
                NotificationCenter.default.post(name:Self.personMasksReady,object:folder)
                updated = false
            }
        }
    }
}
