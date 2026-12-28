import Synchronization
import CoreGraphics
import Foundation
import UniformTypeIdentifiers
import Testing
@testable import LoupeCore

@Suite struct PassiveLibraryTests {
    @Test func registrationDoesNotNeedAnAnalyzerOrReadTheOriginal() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("Album/test.jpg")
        let store = ThumbnailStore(directory: dir, reader: FileReader(threads: 1), thumbSize: 512,
            limitBytes: 8_000_000, locate: { _ in ThumbnailLocation(volume: "test", folder: "/Album", name: "test.jpg") })
        await store.enablePassiveLibrary(nil)
        await store.setViewerActivity(.current)
        let request = ThumbnailRequest(files: [photo], current: -1, visible: [], isKey: true, isHome: true, visibleOnly: true)
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 101), size: 100)
        await store.setRequest(window: 1, request, stamps: [photo: stamp])
        let sets = try await store.collectionSets()
        #expect(sets.map(\.count) == [1])
        let boxes = SubjectBoxes(faces: [CGRect(x: 0, y: 0, width: 1, height: 1)], people: [], objects: [], saliency: [])
        await store.keepSubjects([photo: boxes])
        #expect(try await store.libraryLabels(minimum: 0.5).isEmpty)
        await store.setViewerActivity(.idle)
        let deadline = ContinuousClock.now + .seconds(8)
        while try await store.libraryLabels(minimum: 0.5).isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(try await store.libraryLabels(minimum: 0.5) == ["object:face": 1])
        await store.setRequest(window: 1, request, stamps: [photo: FileStamp(modified: stamp.modified, size: 101)])
        #expect(try await store.libraryLabels(minimum: 0.5).isEmpty)
        await store.pausePassiveLibrary(true)
    }

    @Test func noDiskCacheMeansNoPassiveJobs() async throws {
        let photo = URL(fileURLWithPath: "/example/test.jpg")
        let store = ThumbnailStore(directory: nil, reader: FileReader(threads: 1), thumbSize: 512, limitBytes: 0)
        await store.enablePassiveLibrary { _ in Issue.record("Unexpected analysis"); return [] }
        await store.setRequest(window: 1, ThumbnailRequest(files: [photo], current: 0, visible: [], isKey: true,
            visibleOnly: true), stamps: [photo: FileStamp(modified: Date(), size: 100)])
        #expect(await store.libraryRevision == 0)
        #expect(await store.passive.worker == nil)
    }
}

extension PassiveLibraryTests {
    @Test func coldSetYieldsToViewerThenCompletesAfterLeaving() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = (1...5).map { dir.appendingPathComponent("Set/\($0).jpg") }
        let reader = ThumbReader()
        let data = try TestJPEGs.gradient(width: 640, height: 480)
        for file in files { reader.add(file, data) }
        let gate = reader.hold(files[0])
        defer { gate.open() }
        let store = ThumbnailStore(directory: dir, reader: reader, thumbSize: 320, limitBytes: 8_000_000,
            locate: { ThumbnailLocation(volume: "test", folder: "/Set", name: $0.lastPathComponent) })
        await store.enablePassiveLibrary({ batch in
            batch.flatMap { row in
                ["test", "legacy"].map { provider in
                    LibraryScores(catalog: row.catalog, file: row.file, size: row.size, modified: row.modified,
                                  provider: provider, scores: [provider == "test" ? "garden" : "old": 1])
                }
            }
        }, providers: ["test"], cropQuality:true)
        let request = ThumbnailRequest(files: files, current: -1, visible: [], isKey: true, isHome: true, visibleOnly: true)
        await store.setRequest(window: 1, request, stamps: reader.stamps)
        let boxes = SubjectBoxes(faces: [CGRect(x: 0, y: 0, width: 1, height: 1)], people: [], objects: [], saliency: [])
        await store.keepSubjects([files[0]: boxes])
        await store.setRequest(window: 1, nil, stamps: [:])
        let deadline = ContinuousClock.now + .seconds(14)
        while reader.reads.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        #expect(reader.reads == [files[0]])
        await store.setViewerActivity(.current)
        while reader.cancelled.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        #expect(reader.cancelled == [files[0]])
        gate.open()
        await store.setViewerActivity(.idle)
        while try await store.libraryLabels(minimum: 0.5)["garden"] != 5, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(try await store.libraryLabels(minimum: 0.5) == ["garden": 5])
        #expect(reader.peakConcurrent == 1)
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let set = try #require(try await store.collectionSets().first)
        let map = try await store.collectionMap(set)
        #expect(try db.hasThumbnail(map.ids).count == 5)
        while try db.subjectIndex.qualityMaps(Array(map.ids)).count < 5, ContinuousClock.now < deadline {
            try await Task.sleep(for:.milliseconds(30))
        }
        #expect(try db.subjectIndex.qualityMaps(Array(map.ids)).count == 5)
    }
}

extension PassiveLibraryTests {
    @Test func missingProviderAndReviewSurviveReanalysisButNotReplacement() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("Set", isDirectory: true)
        let file = folder.appendingPathComponent("1.jpg")
        let store = ThumbnailStore(directory: dir, reader: FileReader(threads: 1), thumbSize: 320,
                                   limitBytes: 8_000_000, locate: {
            ThumbnailLocation(volume: "test", folder: "/Set", name: $0.lastPathComponent)
        })
        await store.setViewerActivity(.current)
        let request = ThumbnailRequest(files: [file], current: -1, visible: [], isKey: true, isHome: true, visibleOnly: true)
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 100), size: 100)
        await store.setRequest(window: 1, request, stamps: [file: stamp])
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let data = try #require(try await store.classifierInput(file))
        let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let catalog = try #require(payload["catalog"] as? String)
        let id = try #require(payload["file"] as? Int64)
        func record(_ provider: String, _ score: Double) -> LibraryScores {
            LibraryScores(catalog: catalog, file: id, size: 100, modified: 100, provider: provider, scores: ["cat": score])
        }
        let path = db.subjectIndex.db.path
        #expect(try await store.libraryScores([record("one", 0.9)]) == 1)
        #expect(try await ThumbnailStore.missingPreviews(path, seed: id, providers: ["one","two"]).count == 1)
        #expect(try await store.libraryScores([record("two", 0.1)]) == 1)
        #expect(try await ThumbnailStore.missingPreviews(path, seed: id, providers: ["one","two"]).isEmpty)
        let photo = try #require(try await store.reviewPhotos(folder, provider: "two").first)
        #expect(photo.scores["cat"] == 0.1)
        try await store.markReview(photo, provider: "two", label: "cat", present: true)
        #expect(try await store.libraryScores([record("two", 0.8)]) == 1)
        let updated = try #require(try await store.reviewPhotos(folder, provider: "two").first)
        #expect(updated.marks["cat"] == true)
        #expect(updated.scores["cat"] == 0.8)
        await store.setRequest(window: 1, request, stamps: [file: FileStamp(modified: stamp.modified, size: 101)])
        await #expect(throws: (any Error).self) {
            try await store.markReview(photo, provider: "two", label: "cat", present: false)
        }
        #expect(try await store.libraryScores([record("two", 0.9)]) == 0)
    }
}

extension PassiveLibraryTests {
    @Test func backfillUsesCachedPreviewsWithoutAVisitAndRequestsOnlyMissingProviders() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 100), size: 100)
        let id = try db.addFile(.init(volume: "test", folder: "/Set", name: "1.jpg"), stamp: stamp)
        let info = ImageInfo(pixelSize: PixelSize(width: 800, height: 600), typeIdentifier: "public.jpeg",
                             isProgressive: false, fileSize: 100, colorSpaceName: nil)
        try db.put([(id, stamp, Data([1]), info)])
        let path = db.subjectIndex.db.path
        let rows = try await ThumbnailStore.missingPreviews(path, seed: id, providers: ["one"])
        let file = try #require(rows.first)
        let first = LibraryScores(catalog: file.catalog, file: id, size: 100, modified: 100,
                                  provider: "one", scores: ["dog": 0.7])
        #expect(try db.subjectIndex.importScores([first]) == 1)
        let store = ThumbnailStore(directory: dir, reader: FileReader(threads: 1), thumbSize: 320, limitBytes: 8_000_000)
        await store.enablePassiveLibrary({ batch in
            let source = try #require(batch.first)
            #expect(source.missingProviders == ["two"])
            #expect(source.existingScores["one"] == ["dog": 0.7])
            return [LibraryScores(catalog: source.catalog, file: id, size: 100, modified: 100,
                                  provider: "two", scores: ["cat": 0.9])]
        }, providers: ["one", "two"])
        let end = ContinuousClock.now + .seconds(8)
        while try await store.libraryLabels(minimum: 0.5)["cat"] == nil, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(try await store.libraryLabels(minimum: 0.5) == ["dog": 1, "cat": 1])
        await store.disablePassiveLibrary()
    }

    @Test func previewSupplementPreservesPrimaryAndRemembersEmptyScans() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 100), size: 100)
        let location = ThumbnailLocation(volume: "test", folder: "/Set", name: "1.jpg")
        let id = try db.addFile(location, stamp: stamp)
        var setup = DetectorSetup.parse("""
        model = /pets.mlmodelc
        supplemental-model = /extra.mlmodelc
        supplemental-labels = DOG
        [classes]
        CAT = cat
        DOG = dog
        """).0
        setup.installed = true
        let passes = setup.passes.map { PassiveDetection($0, combined: setup.analysisID) }
        let hit = SubjectBoxes.Detection(kind: setup.kinds[0], rect: .zero, score: 0.8)
        var boxes = SubjectBoxes(faces: [], people: [], objects: [], saliency: [], detections: [hit])
        boxes.analysisID = passes[0].full
        try db.putSubjects([(id, boxes)])
        let path = db.subjectIndex.db.path
        let rows = try await ThumbnailStore.missingPreviews(path, seed: id, providers: [], passes: passes, classify: false)
        let file = try #require(rows.first)
        #expect(file.passes.map(\.key) == [passes[1].key])
        #expect(!file.missing && file.needsPreview)
        try db.subjectIndex.savePreview(file, results: [(passes[1], [])])
        #expect(try db.subjectIndex.primaryHits(id, pass: passes[0]) == [hit])
        #expect(try db.subjectIndex.primaryHits(id, pass: passes[1]) == [])
        #expect(try db.subjects([id])[id] == boxes)
        #expect(try await ThumbnailStore.missingPreviews(path, seed: id, providers: [], passes: passes, classify: false).isEmpty)
        _ = try db.addFile(location, stamp: FileStamp(modified: stamp.modified, size: 101))
        try db.subjectIndex.savePreview(file, results: [(passes[1], [hit])])
        #expect(try db.subjectIndex.primaryHits(id, pass: passes[1]) == nil)
        let scan = try #require(try await ThumbnailStore.missingPreviews(path,seed:id,providers:[],passes:passes,classify:false).first)
        let region = CGRect(x:0.1,y:0.1,width:0.2,height:0.25)
        let cat = SubjectBoxes.Detection(kind:setup.kinds[0],rect:region,score:0.9)
        let dog = SubjectBoxes.Detection(kind:setup.kinds[1],rect:region,score:0.75)
        try db.subjectIndex.savePreview(scan,results:[(passes[0],[cat]),(passes[1],[dog])])
        let recovered = try db.subjectIndex.compositionSubjects([id],full:[:],setup:setup)
        #expect(recovered[id]?.detections == [cat,dog])
        #expect(try db.subjects([id]).isEmpty)
        #expect(try db.subjectIndex.compositionSubjects([id],full:[id:boxes],setup:setup)[id]?.detections == [hit,dog])
        boxes.analysisID = setup.analysisID
        #expect(try db.subjectIndex.compositionSubjects([id],full:[id:boxes],setup:setup)[id] == boxes)
        var other = setup
        other.lookPeople.toggle()
        #expect(try db.subjectIndex.compositionSubjects([id],full:[:],setup:other).isEmpty)
    }
}

private actor PreviewTrace {
    var batches = [[Int]]()
    var cancelled = 0
    func run(_ batch: [PassivePreview]) async throws -> [LibraryScores] {
        batches.append(batch.map(\.position))
        if batches.count == 1 {
            do { try await Task.sleep(for:.seconds(20)) }
            catch { cancelled += 1; throw error }
        }
        return batch.map {
            LibraryScores(catalog:$0.catalog,file:$0.file,size:$0.size,modified:$0.modified,
                          provider:"motion",scores:["running":0.92])
        }
    }
}

extension PassiveLibraryTests {
    @Test func focusPreemptsOldFolderButKeepsInFlightNeighbor() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let reader = ThumbReader()
        let data = TestJPEGs.gradient(width:640,height:480)
        let a = (0..<12).map { dir.appendingPathComponent("A/\($0).jpg") }
        let b = (0..<12).map { dir.appendingPathComponent("B/\($0).jpg") }
        for url in a+b { reader.add(url,data) }
        let trace = PreviewTrace()
        let store = ThumbnailStore(directory:dir,reader:reader,thumbSize:320,limitBytes:8_000_000,
            locate:{ ThumbnailLocation(volume:"test",folder:$0.deletingLastPathComponent().path,name:$0.lastPathComponent) })
        await store.enablePassiveLibrary({ _ in [] },providers:["motion"],
            priority:PriorityPreview(provider:"motion",classify:{ try await trace.run($0) }))
        func show(_ urls: [URL], _ index: Int) async {
            let request = ThumbnailRequest(files:urls,current:index,visible:[],isKey:true,visibleOnly:true)
            await store.setRequest(window:1,request,stamps:reader.stamps)
        }
        // The first batch may legitimately contain just the current photo.
        // Stage a neighbor before starting the worker to test reusing a running batch.
        await store.pausePassiveLibrary(true)
        let firstRequest = ThumbnailRequest(files:a,current:6,visible:[6,7],isKey:true,visibleOnly:true)
        await store.setRequest(window:1,firstRequest,stamps:reader.stamps)
        let ready = ContinuousClock.now + .seconds(8)
        for url in [a[6],a[7]] {
            while await store.status(url) == .pending, ContinuousClock.now < ready {
                try await Task.sleep(for:.milliseconds(20))
            }
            try #require(await store.status(url) == .ready)
        }
        await store.pausePassiveLibrary(false)
        let deadline = ContinuousClock.now + .seconds(8)
        while await trace.batches.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(20)) }
        let first = try #require(await trace.batches.first)
        #expect(first.first == 6)
        #expect(first.allSatisfy { abs($0-6) <= 2 })
        let neighbor = try #require(first.dropFirst().first)
        await show(a,neighbor)
        await store.passiveInput()
        #expect(await store.passive.worker?.isCancelled == false)
        await show(b,2)
        while try await store.libraryLabels(minimum:0.5)["running"] != 5, ContinuousClock.now < deadline {
            try await Task.sleep(for:.milliseconds(30))
        }
        await store.pausePassiveLibrary(true)
        await show(b,3)
        #expect(await store.passive.focus.map(\.position) == [5])
        await store.prioritizeContextPreviews([b[9],b[9],b[2],b[8],b[11],a[10]])
        #expect(await store.passive.focus.map(\.url) == [b[9],b[8],b[11]])
        #expect(await trace.cancelled == 1)
        #expect(await trace.batches.dropFirst().first?.first == 2)
        #expect(try await store.libraryLabels(minimum:0.5)["running"] == 5)
    }
}

extension PassiveLibraryTests {
    @Test func derivedEventsAreSearchableButNeverCompleteClassification() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let db = try ThumbnailDatabase(directory:dir,thumbSize:320)
        let stamp = FileStamp(modified:Date(timeIntervalSinceReferenceDate:100),size:100)
        let id = try db.addFile(.init(volume:"test",folder:"/Set",name:"1.jpg"),stamp:stamp)
        let index = db.subjectIndex
        let rows = try await ThumbnailStore.missingPreviews(index.db.path,seed:id,providers:[])
        let catalog = try #require(rows.first?.catalog)
        let key = "event:sequence-peak"
        func change(_ scores:[String:Double],size:Int64 = 100) -> SequenceEvidence.Change {
            .init(id:id,size:size,modified:100,catalog:catalog,scores:scores)
        }
        try index.applySequence([change([key:1])])
        #expect(try index.labels(minimum:0.5)[key] == 1)
        let pending = try await ThumbnailStore.missingPreviews(index.db.path,seed:id,providers:[])
        #expect(pending.count == 1)
        let record = LibraryScores(catalog:catalog,file:id,size:100,modified:100,provider:"model",scores:["cat":1])
        #expect(try index.importScores([record]) == 1)
        try index.applySequence([change([:],size:101)])
        #expect(try index.labels(minimum:0.5)[key] == 1)
        try index.applySequence([change([:])])
        #expect(try index.labels(minimum:0.5) == ["cat":1])
    }
}

extension PassiveLibraryTests {
    @Test func qualitySamplesClampProjectedMarginsAndDistinguishLowKeyFromMuddyShadows() throws {
        let map = try #require(CropQuality.measure(TestJPEGs.gradient(width:384,height:256)))
        let all = map.sample(CGRect(x:0,y:0,width:1,height:1))
        let larger = map.sample(CGRect(x:-0.2,y:-0.3,width:1.6,height:1.5))
        #expect(all.light == larger.light)
        #expect(map.sample(CGRect(x:1.1,y:1.1,width:0.2,height:0.2)).edge.isFinite)
        #expect(CropQuality(data:Data([0])) == nil)
        let normal = CropQuality.Sample(light:120,contrast:20,edge:70)
        let dark = CropQuality.Sample(light:36,contrast:21,edge:68)
        let muddy = CropQuality.Sample(light:36,contrast:3,edge:22)
        let soft = CropQuality.Sample(light:120,contrast:20,edge:28)
        #expect(normal.penalty(relativeTo:normal) == 0)
        #expect(soft.penalty(relativeTo:normal) > 0.2)
        #expect(dark.penalty(relativeTo:normal) > 0)
        #expect(muddy.penalty(relativeTo:normal) > dark.penalty(relativeTo:normal))
        #expect(dark.penalty(relativeTo:dark) == 0)
    }
}

extension PassiveLibraryTests {
    @Test func measuredQualityRespectsOrientationAndFileReplacement() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let db = try ThumbnailDatabase(directory:dir,thumbSize:320)
        let location = ThumbnailLocation(volume:"test",folder:"/A",name:"1.jpg")
        let stamp = FileStamp(modified:Date(timeIntervalSinceReferenceDate:1),size:150)
        let id = try db.addFile(location,stamp:stamp)
        let jpeg = TestJPEGs.halves(width:384,height:256,orientation:6)
        let map = try #require(CropQuality.measure(jpeg))
        let top = map.sample(CGRect(x:0,y:0,width:1,height:0.4))
        let bottom = map.sample(CGRect(x:0,y:0.6,width:1,height:0.4))
        #expect(top.light > bottom.light)
        let index = db.subjectIndex
        try index.db.run("INSERT INTO crop_quality VALUES(?,?)",[.int(id),.blob(Data(map.bytes))])
        #expect(try index.qualityMaps([id])[id]?.bytes == map.bytes)
        let bits = Data(repeating:1,count:ForegroundMap.plane)
        try index.db.run("INSERT INTO foreground_maps VALUES(?,?)",[.int(id),.blob(bits)])
        #expect(try index.foregroundMaps([id]).isEmpty)
        try index.db.run("UPDATE foreground_maps SET bits=? WHERE file_id=?",[.blob(ForegroundMap.stored(bits)),.int(id)])
        #expect(try index.foregroundMaps([id])[id]?.bits == bits)
        _ = try db.addFile(location,stamp:FileStamp(modified:stamp.modified,size:151))
        #expect(try index.qualityMaps([id]).isEmpty)
        #expect(try index.foregroundMaps([id]).isEmpty)
    }
}

extension PassiveLibraryTests {
    @Test func qualityDistinguishesHardEdgesFromSoftGradientsAtSimilarBrightness() throws {
        let size = CropQuality.side*12
        let ctx = try #require(CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:size,
            space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue))
        let p = try #require(ctx.data).assumingMemoryBound(to:UInt8.self)
        for y in 0..<size {
            for x in 0..<size {
                let wave = sin(2*Double.pi*(Double(x)+0.5)/12)
                let v = x < size/2 ? (wave < 0 ? -1.0 : 1.0) : wave
                p[y*size+x] = UInt8(120+80*v)
            }
        }
        let jpeg = TestJPEGs.encode(try #require(ctx.makeImage()),type:.jpeg)
        let map = try #require(CropQuality.measure(jpeg))
        let sharp = map.sample(CGRect(x:0,y:0,width:0.49,height:1))
        let soft = map.sample(CGRect(x:0.51,y:0,width:0.49,height:1))
        #expect(abs(sharp.light-soft.light) < 5)
        #expect(soft.edge < sharp.edge)
        #expect(soft.penalty(relativeTo:sharp) > 0.1)
    }
}

struct DirectorCacheTests {
    @Test func invalidationAndRegionalLookup() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let cache = try DirectorCache(path:dir.appending(path:"catalog").path)
        let file = ThumbnailStore.File(id:12,size:200,modified:3,catalog:"a",name:"a.jpg",missing:false,missingProviders:[],passes:[])
        try cache.save(DirectorInput(file),Data([0]))
        #expect(try cache.read(12,"a",3,200) == nil)
        var bytes = Data(repeating:0,count:DirectorGrid.length)
        bytes[1] = 60
        bytes[1024] = 1
        bytes[1024+255*384+1] = 50
        try cache.save(DirectorInput(file),bytes)
        #expect(try cache.read(12,"a",3,200,check:true) != nil)
        #expect(try cache.read(12,"b",3,200) == nil)
        #expect(try cache.read(12,"a",4,200) == nil)
        #expect(try cache.read(12,"a",3,201) == nil)
        let data = try #require(try cache.read(12,"a",3,200))
        let grid = DirectorGrid(bytes:data)
        let a = grid.sample(["ball":CGRect(x:0,y:0,width:0.05,height:0.05)])
        let b = grid.sample(["ball":CGRect(x:0.97,y:0.97,width:0.05,height:0.05)])
        #expect(a.similarity(b,theme:"ball").scene == 1)
        #expect(a.similarity(b,theme:"ball").local == 0)
        #expect(a.similarity(a,theme:"ball").local == 1)
        #expect(a.similarity(b,theme:"dog").local == nil)
    }
}

extension PassiveLibraryTests {
    @Test func folderRevisionTracksInputsAcrossConnectionsOnlyInAffectedFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let sql = db.subjectIndex.db
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 1), size: 10)
        let first = try db.addFile(.init(volume: "test", folder: "/A", name: "1.jpg"), stamp: stamp)
        let other = try db.addFile(.init(volume: "test", folder: "/B", name: "1.jpg"), stamp: stamp)
        func key() throws -> PassiveFolder { try #require(try PassiveFolder.read(sql, seed: first)) }
        var before = try key()
        let writer = try SQLiteConnection(path: sql.path, pragmas: [])
        try writer.run("INSERT INTO library_scores VALUES(?,'test','garden',1)", [.int(other)])
        try writer.run("UPDATE files SET last_access=100,size=size,mtime=mtime WHERE id=?", [.int(first)])
        #expect(try key() == before)
        let next = try db.addFile(.init(volume: "test", folder: "/A", name: "2.jpg"), stamp: stamp)
        #expect(try PassiveFolder.read(sql, seed: next) == key())
        #expect(try key() != before)
        try writer.run("INSERT INTO crop_quality VALUES(?,x'00')", [.int(next)])
        try writer.run("INSERT INTO foreground_maps VALUES(?,x'02')", [.int(next)])
        for statement in [
            "UPDATE files SET width=100 WHERE id=?",
            "DELETE FROM crop_quality WHERE file_id=?",
            "DELETE FROM foreground_maps WHERE file_id=?",
            "INSERT INTO library_scores VALUES(?,'test','garden',1)",
            "UPDATE library_scores SET score=0.4 WHERE file_id=?",
            "INSERT INTO subject_scans(file_id,analysis,version,applied,searched) VALUES(?,'test',1,1,'[]')",
            "INSERT INTO subject_hits SELECT id,'cat',1,'[]' FROM subject_scans WHERE file_id=?",
            "UPDATE files SET mtime=2 WHERE id=?",
            "DELETE FROM files WHERE id=?"
        ] {
            before = try key()
            try writer.run(statement, [.int(next)])
            #expect(try key() != before)
        }
    }

    @Test func recycledFolderIDCannotReusePreviousCompletion() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let sql = db.subjectIndex.db
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 1), size: 10)
        let location = ThumbnailLocation(volume: "test", folder: "/Set", name: "1.jpg")
        let seed = try db.addFile(location, stamp: stamp)
        let first = try #require(try PassiveFolder.read(sql, seed: seed))
        try sql.execute("DELETE FROM files; DELETE FROM folders;")
        let replacement = try db.addFile(location, stamp: stamp)
        let second = try #require(try PassiveFolder.read(sql, seed: replacement))
        #expect(first.folder == second.folder)
        #expect(first != second)
    }

    @Test func passiveRevisitBenchmark() async throws {
        guard ProcessInfo.processInfo.environment["LOUPE_PASSIVE_REVISIT_BENCH"] == "1" else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ThumbnailDatabase(directory: dir, thumbSize: 320)
        let sql = db.subjectIndex.db
        let stamp = FileStamp(modified: Date(timeIntervalSinceReferenceDate: 100), size: 100)
        for count in [1000,5000,10000] {
            let files = (0..<count).map { ("photo\($0).jpg", stamp) }
            let ids = try db.sync(folder: .init(volume: "test", folder: "/Set", name: ""), files: files)
            let seed = try #require(ids["photo0.jpg"])
            let key = try #require(try PassiveFolder.read(sql, seed: seed))
            for _ in 0..<3 {
                let start = ContinuousClock.now
                let rows = try await ThumbnailStore.missingPreviews(sql.path, seed: seed, providers: [], classify: false, includeAnalyzed: true)
                let changes = try await SequenceEvidence.changes(path: sql.path, files: rows, setup: .init())
                let cold = start.duration(to: .now)
                #expect(rows.count == count && changes.isEmpty)
                let repeatStart = ContinuousClock.now
                for name in files.prefix(100) {
                    guard let id = ids[name.0], try PassiveFolder.read(sql, seed: id) == key else {
                        Issue.record("A selection changed the folder revision")
                        return
                    }
                }
                print("passive folder", count, "scan + sequence", cold, "revisit probe", repeatStart.duration(to: .now) / 100)
            }
        }
    }
}

extension PassiveLibraryTests {
    @Test func coldMarkupPublishesBeforeNextPreview() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let files = (1...40).map { dir.appendingPathComponent("Set/\($0).jpg") }
        let reader = ThumbReader()
        let data = TestJPEGs.gradient(width:1280,height:960)
        for file in files { reader.add(file,data) }
        let store = ThumbnailStore(directory:dir,reader:reader,thumbSize:512,limitBytes:16_000_000,
            locate:{ ThumbnailLocation(volume:"test",folder:"/Set",name:$0.lastPathComponent) })
        let first = Mutex<Int?>(nil)
        let masks = Mutex(0)
        let classified = Mutex<Int?>(nil)
        func countMasks(_ store:isolated ThumbnailStore) {
            let analyze = store.passive.analyzeMask
            let bench = ProcessInfo.processInfo.environment["LOUPE_MARKUP_BENCH"] == "1"
            store.passive.analyzeMask = { jpeg in
                masks.withLock { $0 += 1 }
                return bench ? await analyze(jpeg) : Data()
            }
        }
        await countMasks(store)
        let start = ContinuousClock.now
        await store.enablePassiveLibrary({ batch in
            classified.withLock { count in
                guard count == nil else { return }
                count = masks.withLock { $0 }
                print("First classifier batch",start.duration(to:.now),batch.count)
            }
            return []
        },providers:["test"],cropQuality:true)
        let folder = files[0].deletingLastPathComponent()
        let observer = NotificationCenter.default.addObserver(forName:ThumbnailStore.personMasksReady,object:nil,queue:nil) { note in
            guard (note.object as? URL)?.path == folder.path else { return }
            first.withLock { count in
                if count == nil {
                    count = reader.reads.count
                    print("Cold markup",start.duration(to:.now),reader.reads.count)
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let request = ThumbnailRequest(files:files,current:-1,visible:[],isKey:true,isHome:true,visibleOnly:true)
        await store.setRequest(window:1,request,stamps:reader.stamps)
        await store.setRequest(window:1,nil,stamps:[:])
        while classified.withLock({ $0 == nil }), ContinuousClock.now < start + .seconds(25) {
            try await Task.sleep(for:.milliseconds(20))
        }
        await store.pauseForManualAnalysis()
        await store.disablePassiveLibrary()
        #expect(first.withLock { $0 } == 1)
        #expect(classified.withLock { $0 } == 1)
    }
}
