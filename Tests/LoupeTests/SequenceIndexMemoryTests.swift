import Darwin
import Foundation
@testable import LoupeCore
import Testing
@testable import Loupe

struct SequenceIndexMemoryTests {
    @Test func longSeriesResidentMemory() throws {
        guard ProcessInfo.processInfo.environment["LOUPE_INDEX_MEMORY"] == "1" else { return }
        func rss() -> Int {
            var info = mach_task_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout.size(ofValue:info)/4)
            let status = withUnsafeMutablePointer(to:&info) { pointer in
                pointer.withMemoryRebound(to:integer_t.self,capacity:Int(count)) {
                    task_info(mach_task_self_,task_flavor_t(MACH_TASK_BASIC_INFO),$0,&count)
                }
            }
            precondition(status == KERN_SUCCESS)
            return Int(info.resident_size)/1024
        }
        let start = rss()
        for turn in 1...3 {
            var high = 0
            autoreleasepool {
                var shots = [SequenceLabPlan.Shot]()
                for i in 0..<8192 {
                    var data = Data(repeating:0,count:12800)
                    data.replaceSubrange(0..<1600,with:repeatElement(UInt8.max,count:1600))
                    data[1600] = UInt8(truncatingIfNeeded:i)
                    data[1601] = UInt8(i>>8)
                    var shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/set/\(i).jpg"),
                        tags:[],focus:nil,pace:1,gridNumber:i+1)
                    let quality = CropQuality(data:Data(repeating:UInt8(truncatingIfNeeded:i),count:432))
                    shot.recordDetails(ForegroundMap(data),quality:quality,compact:true)
                    shots.append(shot)
                    if i.isMultiple(of:32) { high = max(high,rss()) }
                }
                var plan = SequenceLabPlan(shots:shots)
                plan.events = plan.eventMap()
                let snapshot = ViewerEventIndex.Snapshot(plan:plan,offsets:Dictionary(uniqueKeysWithValues:shots.indices.map { ($0+1,$0) }))
                let live = rss()
                let bytes = snapshot.plan.shots.reduce(0) { $0 + ($1.instances?.bits.count ?? 0) }
                print("INDEX_RSS turn=\(turn) liveKiB=\(live-start) peakKiB=\(max(high,live)-start) maskBytes=\(bytes)")
                #expect(snapshot.plan.events.count == shots.count)
            }
            print("INDEX_RSS turn=\(turn) residualKiB=\(rss()-start)")
        }
    }
}

extension SequenceIndexMemoryTests {
    @Test func storyPagesKeepChapterDecisionsAndBoundRasters() async throws {
        let count = StoryDetails.capacity*2+3
        let area = CGRect(x:0.2,y:0.1,width:0.2,height:0.15)
        let mask = try #require(ForegroundMap(Data(repeating:255,count:1600)+Data(repeating:0,count:1600)))
        let quality = try #require(CropQuality(data:Data(repeating:93,count:432)))
        let cache = StoryDetails { _ in (mask,quality) }
        var full = [SequenceLabPlan.Shot](), paged = full
        for index in 0..<count {
            var shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/set/\(index).jpg"),
                tags:[],focus:area,pace:1,gridNumber:index+1,action:index < StoryDetails.capacity ? "walk" : "run",
                subjects:["ball":area])
            var summary = shot
            shot.recordDetails(mask,quality:quality,compact:false)
            summary.recordDetails(mask,quality:quality,compact:true)
            #expect(summary.instances == nil && summary.instanceBands.isEmpty && summary.quality == nil)
            #expect(summary.reference?.light == shot.reference?.light)
            summary.storyDetails = cache
            full.append(shot)
            paged.append(summary)
        }
        let reference = SequenceLabPlan(shots:full), candidate = SequenceLabPlan(shots:paged)
        #expect(reference.eventMap().mapValues(\.role) == candidate.eventMap().mapValues(\.role))
        let edit = reference.timeline(stages:[],limit:0,detail:.balanced,replayWidth:3)
        let replay = await Task.detached {
            candidate.timeline(stages:[],limit:0,detail:.balanced,replayWidth:3)
        }.value
        #expect(edit == replay)
        for shot in paged {
            let page = await cache.load([shot])
            #expect(page[shot.gridNumber]?.instances == mask)
            #expect(page[shot.gridNumber]?.instanceBands == full[shot.gridNumber-1].instanceBands)
            #expect(cache.count <= StoryDetails.capacity)
        }
        #expect(cache.count == StoryDetails.capacity)
        let visible = [paged[0],paged[count-1]]
        cache.pin(await cache.load(visible))
        #expect(cache.contains(visible))
        await MainActor.run {
            #expect(visible[0].instances == mask)
            #expect(visible[1].quality != nil)
        }
        let missing = StoryDetails { _ in (nil,nil) }
        missing.pin(await missing.load(visible))
        #expect(missing.contains(visible))
        let stale = visible[0].restored(ForegroundMap(Data(repeating:1,count:3200)),nil)
        #expect(stale.instances == nil && stale.quality == nil)
    }
}

extension SequenceIndexMemoryTests {
    @Test func windowAndStoryRestoreTheSameCatalogRows() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let store = ThumbnailStore(directory:directory,reader:FileReader(threads:1),thumbSize:64,limitBytes:1<<20)
        let mask = try #require(ForegroundMap(Data(repeating:15,count:3200)))
        let quality = try #require(CropQuality(data:Data(repeating:123,count:432)))
        let shots = (0...StoryDetails.capacity).map { i in
            var shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/set/\(i).jpg"),
                                            tags:[],focus:nil,pace:1,gridNumber:i+1)
            shot.recordDetails(mask,quality:quality,compact:true)
            return shot
        }
        try await Self.seed(store,shots:shots,mask:mask,quality:quality)
        let snapshot = ViewerEventIndex.Snapshot(plan:.init(shots:shots),
            offsets:Dictionary(uniqueKeysWithValues:shots.indices.map { ($0+1,$0) }))
        let window = try await snapshot.window(1..<3,store:store)
        #expect(window.shots.map(\.gridNumber) == [2,3])
        #expect(window.shots[0].instances == mask)
        let story = try await snapshot.story(store:store)
        let details = try #require(story.shots[1].storyDetails)
        let page = await details.load([story.shots[1]])
        #expect(page[2]?.instances == mask)
        #expect(page[2]?.quality?.bytes == quality.bytes)
        #expect(snapshot.plan.shots.allSatisfy { $0.instances == nil && $0.quality == nil })
    }

    private static func seed(_ store:isolated ThumbnailStore,shots:[SequenceLabPlan.Shot],
                             mask:ForegroundMap,quality:CropQuality) throws {
        let database = store.database()
        let db = try #require(database)
        let stamp = FileStamp(modified:Date(),size:1)
        let ids = try db.sync(folder:.init(volume:"uuid:ABC",folder:"/set",name:""),
                              files:shots.map { ($0.url.lastPathComponent,stamp) })
        for shot in shots {
            let id = try #require(ids[shot.url.lastPathComponent])
            store.ids[shot.url] = id
            try db.subjectIndex.db.run("INSERT INTO foreground_maps VALUES(?,?)",
                [.int(id),.blob(ForegroundMap.stored(mask.bits))])
            try db.subjectIndex.db.run("INSERT INTO crop_quality VALUES(?,?)",
                [.int(id),.blob(Data(quality.bytes))])
        }
    }
}

extension SequenceIndexMemoryTests {
    @Test func distantSingleJumpWaitsForEvidenceOnceEvenOnAMiss() throws {
        let mask = try #require(ForegroundMap(Data(repeating:127,count:3200)))
        let url = URL(fileURLWithPath:"/set/101.jpg")
        var summary = SequenceLabPlan.Shot(url:url,tags:[],focus:nil,pace:1,gridNumber:101)
        var page = ViewerEventIndex.SinglePage()
        page.range = 90..<110
        let empty = page.deferComposition(summary)
        #expect(!empty)
        summary.recordDetails(mask,quality:nil,compact:true)
        let pending = page.deferComposition(summary)
        #expect(pending)
        var ready = summary
        ready.stored = summary.restored(mask,nil)
        #expect(page.publish([ready]) == url)
        #expect(page.shots[101]?.instances == mask)
        let loaded = page.deferComposition(summary)
        #expect(!loaded)
        page = .init()
        page.range = 90..<110
        let retry = page.deferComposition(summary)
        #expect(retry)
        #expect(page.publish([summary]) == url)
        let miss = page.deferComposition(summary)
        #expect(!miss)
    }
}
