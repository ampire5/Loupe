import Foundation
import ImageIO

/// A small, oriented preview descriptor. It estimates relative legibility,
/// not optical focus at native resolution. Each cell stores luma, contrast
/// and high frequency response normalized by the first derivative.
package struct CropQuality: Sendable {
    static let side = 12
    let bytes: [UInt8]
    package struct Sample: Sendable {
        package let light, contrast, edge: Double

        package func penalty(relativeTo reference: Self) -> Double {
            func deficit(_ value: Double, _ normal: Double) -> Double {
                max(0, 1 - value/max(1,normal))
            }
            let dark = deficit(light, max(35,reference.light*0.72))
            let flat = deficit(contrast, max(8,reference.contrast*0.70))
            let soft = deficit(edge, max(38,reference.edge*0.84))
            // Well-defined edges in low-key light are still readable.
            return min(1, dark*(0.24+0.36*flat) + flat*0.40 + soft*0.65)
        }

        // Compare against attainable detail, not just background. Use
        // the upper quartile so one specular highlight cannot set exposure.
        package func including(_ regions:[Self]) -> Self {
            guard regions.count >= 2 else { return self }
            func upper(_ values:[Double]) -> Double {
                let sorted = values.sorted()
                let index = Double(values.count-1)*0.75
                let lo = Int(index), hi = Int(ceil(index))
                return sorted[lo]+(sorted[hi]-sorted[lo])*(index-Double(lo))
            }
            let local = Self(light:max(light,upper(regions.map(\.light))),
                             contrast:max(contrast,upper(regions.map(\.contrast))),
                             edge:max(edge,upper(regions.map(\.edge))))
            return blended(with:local,weight:0.75)
        }

        package func blended(with other: Self, weight: Double) -> Self {
            func mix(_ a:Double,_ b:Double) -> Double { a+(b-a)*weight }
            return Self(light:mix(light,other.light),contrast:mix(contrast,other.contrast),edge:mix(edge,other.edge))
        }
    }

    init?(data:Data) {
        guard data.count == Self.side*Self.side*3 else { return nil }
        bytes = Array(data)
    }

    static func measure(_ jpeg:Data) -> Self? {
        let n = side*12
        guard let src = CGImageSourceCreateWithData(jpeg as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:n*2
              ] as CFDictionary), min(image.width,image.height) >= side*4,
              let ctx = CGContext(data:nil,width:n,height:n,bitsPerComponent:8,bytesPerRow:n,
                                  space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue),
              let buffer = ctx.data else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image,in:CGRect(x:0,y:0,width:n,height:n))
        defer { withExtendedLifetime(ctx) {} }
        let p = buffer.assumingMemoryBound(to:UInt8.self)
        var data = Data()
        for row in 0..<side {
            for col in 0..<side {
                var sum = 0, squares = 0, grad = 0, high = 0
                for y in 1...10 {
                    let base = (row*12+y)*n + col*12
                    for x in 1...10 {
                        let i = base+x, v = Int(p[i])
                        let l = Int(p[i-1]), r = Int(p[i+1]), t = Int(p[i-n]), b = Int(p[i+n])
                        sum += v
                        squares += v*v
                        grad += abs(l-r)+abs(t-b)
                        high += abs(l+r-2*v)+abs(t+b-2*v)
                    }
                }
                let variance = max(0,Double(squares)/100-pow(Double(sum)/100,2))
                data.append(UInt8(sum/100))
                data.append(UInt8(clamping:Int(variance.squareRoot())))
                data.append(UInt8(clamping:128*high/(grad+400)))
            }
        }
        return Self(data:data)
    }

    /// Compare the spatial pattern of two projected views using the catalog
    /// descriptor. Flat fields alone are insufficient evidence of a match.
    package func resembles(_ rect:CGRect, other:Self, in peer:CGRect) -> Bool {
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let a = rect.intersection(unit), b = peer.intersection(unit)
        guard min(a.width,a.height,b.width,b.height) >= 0.22 else { return false }
        func offset(_ r:CGRect, _ x:Int, _ y:Int) -> Int {
            let col = min(Self.side-1,Int((r.minX+r.width*(CGFloat(x)+0.5)/4)*CGFloat(Self.side)))
            let row = min(Self.side-1,Int((r.minY+r.height*(CGFloat(y)+0.5)/4)*CGFloat(Self.side)))
            return 3*(row*Self.side+col)
        }
        var difference = 0, low = 255, high = 0
        for y in 0..<4 {
            for x in 0..<4 {
                let i = offset(a,x,y), j = offset(b,x,y)
                let luma = Int(bytes[i])
                low = min(low,luma)
                high = max(high,luma)
                difference += abs(luma-Int(other.bytes[j])) + abs(Int(bytes[i+1])-Int(other.bytes[j+1]))
                if difference > 16*21 { return false }
            }
        }
        return high-low >= 32
    }

    package func sample(_ rect:CGRect) -> Sample {
        let n = Self.side
        func cell(_ v:CGFloat) -> Int { min(n-1,Int(min(1,max(0,v))*CGFloat(n))) }
        let x0 = min(n-1,cell(rect.minX)), y0 = min(n-1,cell(rect.minY))
        let x1 = max(x0,cell(rect.maxX.nextDown)), y1 = max(y0,cell(rect.maxY.nextDown))
        var sum = 0, contrast = 0, edge = 0
        for y in y0...y1 {
            for x in x0...x1 {
                let i = (y*n+x)*3
                sum += Int(bytes[i])
                contrast += Int(bytes[i+1])
                edge += Int(bytes[i+2])
            }
        }
        let count = Double((x1-x0+1)*(y1-y0+1))
        return Sample(light:Double(sum)/count,contrast:Double(contrast)/count,edge:Double(edge)/count)
    }

    @concurrent static func analyze(_ jpeg:Data) async -> Data? {
        guard !Task.isCancelled, let map = measure(jpeg) else { return nil }
        return Data(map.bytes)
    }
}

extension SubjectIndex {
    static let qualitySchema = """
        CREATE TABLE IF NOT EXISTS crop_quality(file_id INTEGER PRIMARY KEY, map BLOB NOT NULL);
        CREATE TRIGGER IF NOT EXISTS crop_quality_forget AFTER DELETE ON files BEGIN
            DELETE FROM crop_quality WHERE file_id=OLD.id;
        END;
        CREATE TRIGGER IF NOT EXISTS crop_quality_change AFTER UPDATE OF size,mtime ON files
        WHEN NEW.size != OLD.size OR NEW.mtime != OLD.mtime BEGIN
            DELETE FROM crop_quality WHERE file_id=OLD.id;
        END;
        """

    func qualityMaps(_ ids:[Int64]) throws -> [Int64:CropQuality] {
        var result = [Int64:CropQuality]()
        let list = String(decoding:try JSONEncoder().encode(ids),as:UTF8.self)
        try db.query("SELECT file_id,map FROM crop_quality WHERE file_id IN (SELECT value FROM json_each(?))",[.text(list)]) {
            result[$0.int(0)] = CropQuality(data:$0.blob(1))
        }
        return result
    }
}

extension ThumbnailStore {
    package func qualityMaps(_ urls:[URL]) -> [URL:CropQuality] {
        let pairs = urls.compactMap { url in ids[url].map { ($0,url) } }
        guard !pairs.isEmpty, let maps = perform("crop quality",{ try $0.subjectIndex.qualityMaps(pairs.map { $0.0 }) }) else { return [:] }
        var result = [URL:CropQuality]()
        for (id,url) in pairs { result[url] = maps[id] }
        return result
    }
}

extension ThumbnailStore {
    /// One cached JPEG in flight. No source reads, no decode on the store actor.
    func measureCrops(seed:Int64, db:ThumbnailDatabase) async throws -> PassiveMeasurement {
        var result = PassiveMeasurement.complete
        let sql = db.subjectIndex.db
        var cursor:Int64 = 0
        while true {
            var batch = [(Int64,Int64,Double)]()
            try sql.query("""
                SELECT id,size,mtime FROM files f
                WHERE folder=(SELECT folder FROM files WHERE id=?) AND id>? AND width>0
                AND NOT EXISTS(SELECT 1 FROM crop_quality WHERE file_id=f.id)
                ORDER BY id LIMIT 32
                """,[.int(seed),.int(cursor)]) { batch.append(($0.int(0),$0.int(1),$0.double(2))) }
            guard let last = batch.last else { return result }
            cursor = last.0
            for (id,size,mtime) in batch {
                await Task.yield()
                try Task.checkCancellation()
                guard activity == .idle, jobs.isEmpty, uncommitted.isEmpty, database() === db else { return .interrupted }
                guard let jpeg = try db.thumbnail(id)?.jpeg, let data = await CropQuality.analyze(jpeg) else { result = .incomplete; continue }
                try Task.checkCancellation()
                guard database() === db else { return .interrupted }
                try sql.run("""
                    INSERT OR IGNORE INTO crop_quality(file_id,map)
                    SELECT id,? FROM files WHERE id=? AND size=? AND mtime=?
                    """,[.blob(data),.int(id),.int(size),.double(mtime)])
            }
        }
    }
}
