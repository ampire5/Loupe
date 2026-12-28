import Foundation
import CoreML
import ImageIO
import Accelerate

/// A planning snapshot retains only vectors sampled at the available subjects.
/// The full token map is transient (one 32-photo index batch at most).
package struct DirectorFeatures: Sendable {
    package var scene: [Float]
    package var regions: [String:[Float]]

    static func unit(_ vector:[Float]) -> [Float] {
        let length = sqrt(vDSP.sumOfSquares(vector))
        return length.isFinite && length > 0 ? vDSP.divide(vector,length) : []
    }

    package func similarity(_ other:Self, theme:String) -> (scene:Float, local:Float?) {
        let score = vDSP.dot(scene,other.scene)
        guard let a = regions[theme], let b = other.regions[theme] else { return (score,nil) }
        return (score,vDSP.dot(a,b))
    }
}

package struct DirectorGrid: Sendable {
    static let length = 512*2 + 256*384
    let bytes:Data

    package func sample(_ subjects:[String:CGRect]) -> DirectorFeatures {
        let scene = bytes.prefix(1024).withUnsafeBytes { raw in
            (0..<512).map { Float(raw.loadUnaligned(fromByteOffset:2*$0,as:Float16.self)) }
        }
        var regions = [String:[Float]]()
        bytes.withUnsafeBytes { raw in
            let src = raw.bindMemory(to:Int8.self)
            for (key,box) in subjects {
                let area = box.intersection(CGRect(x:0,y:0,width:1,height:1))
                guard !area.isEmpty else { continue }
                var sum = [Float](repeating:0,count:384)
                for y in Int(area.minY*16)..<min(16,Int(ceil(area.maxY*16))) {
                    for x in Int(area.minX*16)..<min(16,Int(ceil(area.maxX*16))) {
                        let start = 1024+(16*y+x)*384
                        for i in 0..<384 { sum[i] += Float(src[start+i]) }
                    }
                }
                let local = DirectorFeatures.unit(sum)
                if !local.isEmpty { regions[key] = local }
            }
        }
        return DirectorFeatures(scene:scene,regions:regions)
    }
}

/// Same serial background lane as the preview pipeline. Never run inside the
/// thumbnail store actor or the foreground planner.
actor DirectorEncoder {
    static let shared = DirectorEncoder()
    static let directory = URL.applicationSupportDirectory.appending(path:"Loupe/DirectorModels/v1")
    private var models: [String:MLModel] = [:]
    private var release:Task<Void,Never>?

    private func predict(_ image:CGImage, name:String, side:Int) throws -> [Float] {
        if models[name] == nil {
            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndNeuralEngine
            models[name] = try MLModel(contentsOf:Self.directory.appending(path:name+".mlmodelc"),configuration:config)
        }
        try Task.checkCancellation()
        let n = side*side
        var pixels = [UInt8](repeating:0,count:n*4)
        try pixels.withUnsafeMutableBytes { data in
            guard let ctx = CGContext(data:data.baseAddress,width:side,height:side,bitsPerComponent:8,bytesPerRow:side*4,
                space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            ctx.interpolationQuality = .high
            ctx.draw(image,in:CGRect(x:0,y:0,width:side,height:side))
        }
        let x = try MLMultiArray(shape:[1,3,NSNumber(value:side),NSNumber(value:side)],dataType:.float32)
        let mean:[Float] = side == 224 ? [0.485,0.456,0.406] : [0,0,0]
        let std:[Float] = side == 224 ? [0.229,0.224,0.225] : [1,1,1]
        x.withUnsafeMutableBufferPointer(ofType:Float.self) { buffer,_ in
            for c in 0..<3 { for i in 0..<n {
                buffer[c*n+i] = (Float(pixels[i*4+c])/255-mean[c])/std[c]
            }}
        }
        let input = try MLDictionaryFeatureProvider(dictionary:["x":x])
        guard let model = models[name], let key = model.modelDescription.outputDescriptionsByName.keys.first,
              let a = try model.prediction(from:input).featureValue(for:key)?.multiArrayValue,
              a.count == (side == 224 ? 256*384 : 512) else { throw CocoaError(.fileReadCorruptFile) }
        if a.dataType == .float32 && a.strides.last?.intValue == 1 &&
            a.shape.indices.allSatisfy({ a.shape[$0].intValue == 1 || a.strides[$0].intValue == a.shape.dropFirst($0+1).reduce(1){$0*$1.intValue} }) {
            return a.withUnsafeBufferPointer(ofType:Float.self) { Array($0.prefix(a.count)) }
        }
        return (0..<a.count).map { a[$0].floatValue }
    }

    func encode(_ jpeg:Data) throws -> Data {
        release?.cancel()
        defer {
            release = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(30)) } catch { return }
                await self?.unload()
            }
        }
        try Task.checkCancellation()
        guard let src = CGImageSourceCreateWithData(jpeg as CFData,nil),
              let image = CGImageSourceCreateImageAtIndex(src,0,nil) else { throw CocoaError(.fileReadCorruptFile) }
        let scene = try DirectorFeatures.unit(predict(image,name:"Scene",side:256))
        try Task.checkCancellation()
        let z = try predict(image,name:"Regions",side:224)
        guard scene.count == 512 else { throw CocoaError(.fileReadCorruptFile) }
        var data = scene.map(Float16.init).withUnsafeBytes { Data($0) }
        data.reserveCapacity(DirectorGrid.length)
        for start in stride(from:0,to:z.count,by:384) {
            let row = DirectorFeatures.unit(Array(z[start..<start+384]))
            guard !row.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            for v in row { data.append(UInt8(bitPattern:Int8(clamping:Int((254*v).rounded())))) }
        }
        return data
    }
    private func unload() { models.removeAll() }
}

struct DirectorInput: Sendable {
    let id, size: Int64
    let modified: Double
    let catalog: String
    init(_ file: ThumbnailStore.File) {
        id = file.id
        size = file.size
        modified = file.modified
        catalog = file.catalog
    }
}

// One entry per catalog file, replaced on modification. A separate disposable
// database keeps the catalog migration and thumbnail budget independent.
final class DirectorCache {
    let db:SQLiteConnection
    init(path:String) throws {
        db = try SQLiteConnection(path:path+".director-v1",pragmas:["journal_mode=WAL","synchronous=NORMAL"])
        try db.run("CREATE TABLE IF NOT EXISTS vectors(id INTEGER PRIMARY KEY,catalog TEXT,mtime REAL,size INTEGER,payload BLOB,created REAL)",[])
    }
    func read(_ id:Int64,_ catalog:String,_ time:Double,_ size:Int64,check:Bool=false) throws -> Data? {
        var data:Data?
        let col = check ? "NULL" : "payload"
        try db.query("SELECT "+col+" FROM vectors WHERE id=? AND catalog=? AND mtime=? AND size=? AND length(payload)=?",
            [.int(id),.text(catalog),.double(time),.int(size),.int(Int64(DirectorGrid.length))]) { data = $0.blob(0) }
        return data
    }
    func save(_ f:DirectorInput,_ data:Data) throws {
        guard data.count == DirectorGrid.length else { return }
        try db.run("INSERT OR REPLACE INTO vectors VALUES(?,?,?,?,?,?)",[.int(f.id),.text(f.catalog),.double(f.modified),.int(f.size),.blob(data),.double(Date.timeIntervalSinceReferenceDate)])
        // 99,328 B per record. Evict a batch around 460 MiB, reusing free pages.
        var full = false
        try db.query("SELECT count(*) FROM vectors",[]) { full = $0.int(0) > 4800 }
        if full { try db.run("DELETE FROM vectors WHERE id IN (SELECT id FROM vectors ORDER BY created LIMIT 128)",[]) }
    }
}

extension ThumbnailStore {
    func directorCache(_ db:ThumbnailDatabase) -> DirectorCache? {
        let path = db.subjectIndex.db.path
        if let cache = directorVectors, cache.db.path == path+".director-v1", !cache.db.fileChanged { return cache }
        guard FileManager.default.fileExists(atPath:DirectorEncoder.directory.appending(path:"Regions.mlmodelc").path),
              FileManager.default.fileExists(atPath:DirectorEncoder.directory.appending(path:"Scene.mlmodelc").path) else { return nil }
        directorVectors = try? DirectorCache(path:path)
        return directorVectors
    }

    package func directorGrids(_ files:[URL:FileStamp]) -> [URL:DirectorGrid] {
        guard !files.isEmpty, let db = database(), let cache = directorCache(db) else { return [:] }
        var catalog = "", output = [URL:DirectorGrid]()
        try? db.subjectIndex.db.query("SELECT value FROM meta WHERE key='catalog_id'",[]) { catalog = $0.text(0) }
        for (url,stamp) in files where !Task.isCancelled && listed[url] == stamp && !provisional.contains(url) {
            if let id = ids[url], let data = try? cache.read(id,catalog,stamp.modified.timeIntervalSinceReferenceDate,Int64(stamp.size)) {
                output[url] = DirectorGrid(bytes:data)
            }
        }
        return output
    }
}
