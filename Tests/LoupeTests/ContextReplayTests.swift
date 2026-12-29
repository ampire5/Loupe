import Foundation
import Testing
import LoupeRender
@testable import LoupeCore
@testable import Loupe

/// Optional read-only audit. Keep missing annotations in the edit and report only aggregate counts.
@MainActor struct ContextReplayTests {
    @Test func compositions() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["LOUPE_REPLAY_CATALOG"], let name = env["LOUPE_REPLAY_PROFILE"],
              let selection = env["LOUPE_REPLAY_FOLDERS"] else { return }
        let folders = selection.split(separator:",").compactMap { Int64($0) }
        try #require(!folders.isEmpty)
        let db = try SQLiteConnection(path:path,pragmas:[],readOnly:true)
        let setup = DetectorSetup.load().0
        let profile = try #require(setup.modes.first { $0.name == name })
        let actions = await CameraAction.rules.value
        var config = Config.load().0
        config.detectorSetup = setup
        config.detector = true
        config.detectorMode = name
        for (key,value) in profile.camera { _ = config.set(key,value) }
        let active:ViewingProfile?
        if let suite = env["LOUPE_REPLAY_PREFERENCES"] {
            let defaults = try #require(UserDefaults(suiteName:suite))
            active = try #require(ViewingProfile.load(name,from:defaults))
            for (key,value) in active?.values ?? [:] { _ = config.set(key,value) }
            for (key,value) in active?.camera[name] ?? [:] { _ = config.set(key,value) }
        } else { active = nil }
        let width = active?.context.width ?? 0, limit = active?.montage.panels == 1 ? 0 : (active?.montage.panels ?? 0)
        let camera = ViewerWindowController.cinematicConfiguration(config)
        let rules = ZoomRules(config:config,editingProfile:true)
        let size = CGSize(width:6144,height:3456)
        #if DEBUG
        let motion = try PhraseMotionBench.make(env)
        defer { motion?.close() }
        #endif
        // Read the same stamp-checked descriptors as the live planner. A
        // missing entry may be inferred from the local preview in memory.
        let features = env["LOUPE_FEATURE_REPLAY"] == "1"
        if features {
            try db.run("ATTACH DATABASE ? AS visual",[.text("file:"+path+".director-v1?mode=ro")])
        }
        let previews = try env["LOUPE_FILL_PREVIEWS"].map { try SQLiteConnection(path:$0,pragmas:[],readOnly:true) }
        let analyzer = ForegroundAnalyzer()
        for (n,folder) in folders.enumerated() {
            var rows = [(Int64,String,CGSize,SubjectBoxes?)]()
            try db.query("""
                SELECT f.id,f.name,f.width,f.height,s.boxes FROM files f LEFT JOIN file_subjects s ON s.file_id=f.id
                WHERE f.folder=? AND f.width>0 AND f.height>0
                """,[.int(folder)]) { row in
                rows.append((row.int(0),row.text(1),CGSize(width:row.double(2),height:row.double(3)),
                             try? JSONDecoder().decode(SubjectBoxes.self,from:row.blob(4))))
            }
            rows.sort { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
            let index = SubjectIndex(db)
            var boxes = [Int64:SubjectBoxes]()
            for start in stride(from:0,to:rows.count,by:32) {
                let chunk = rows[start...].prefix(32)
                let full = Dictionary(uniqueKeysWithValues:chunk.compactMap { row in row.3.map { (row.0,$0) } })
                let found = try index.compositionSubjects(chunk.map { $0.0 },full:full,setup:setup)
                boxes.merge(found,uniquingKeysWith:{ a,_ in a })
            }
            print("COVERAGE",n+1,rows.count,rows.filter { $0.3 != nil }.count,boxes.count)
            let maps = (try? index.qualityMaps(rows.map { $0.0 })) ?? [:]
            var instances = [Int:ForegroundMap]()
            if env["LOUPE_REPLAY_THUMBS"] == nil {
                let cached = (try? index.foregroundMaps(rows.map { $0.0 })) ?? [:]
                for i in rows.indices { instances[i] = cached[rows[i].0] }
            }
            if let cache = env["LOUPE_REPLAY_THUMBS"] {
                let analyzer = ForegroundAnalyzer()
                let previews = try SQLiteConnection(path:cache,pragmas:[],readOnly:true)
                let center = min(rows.count,Int(env["LOUPE_REPLAY_ANCHOR"] ?? "") ?? 1)
                var times = [Double]()
                for i in rows.indices where env["LOUPE_REPLAY_ALL_MASKS"] != nil || abs(i+1-center) <= 6 {
                    var jpeg:Data?
                    try previews.query("SELECT jpeg FROM thumbs WHERE file_id=?",[.int(rows[i].0)]) { jpeg = $0.blob(0) }
                    guard let jpeg else { continue }
                    let start = Date()
                    if let data = await analyzer.analyze(jpeg) {
                        instances[i] = ForegroundMap(data)
                        times.append(Date().timeIntervalSince(start)*1000)
                    }
                }
                print("VISION",n+1,times.map { Int($0) },instances.values.filter { $0.count > 1 }.count)
                #expect(!times.isEmpty)
                if env["LOUPE_REPLAY_MASKS_ONLY"] == "1" { continue }
            }
            var singleActions = Set<Int>()
            var shots = [SequenceLabPlan.Shot]()
            for (i,row) in rows.enumerated() {
                var vector:Data?
                if features {
                    try db.query("""
                        SELECT payload FROM visual.vectors v JOIN files f ON v.id=f.id
                        WHERE f.id=? AND v.catalog=(SELECT value FROM meta WHERE key='catalog_id')
                        AND v.size=f.size AND v.mtime=f.mtime AND length(payload)=?
                        """,[.int(row.0),.int(Int64(DirectorGrid.length))]) { vector = $0.blob(0) }
                }
                if let previews, instances[i] == nil || vector == nil {
                    var jpeg:Data?
                    try previews.query("SELECT jpeg FROM thumbs WHERE file_id=?",[.int(row.0)]) { jpeg = $0.blob(0) }
                    if let jpeg {
                        if instances[i] == nil, let mask = await analyzer.analyze(jpeg) { instances[i] = ForegroundMap(mask) }
                        if features && vector == nil { vector = try? await DirectorEncoder.shared.encode(jpeg) }
                    }
                }
                var cues = [CameraAction]()
                try db.query("SELECT provider,label,score FROM library_scores WHERE file_id=? AND score>=0.5 ORDER BY score DESC,label,provider",[.int(row.0)]) { r in
                    if let action = actions.first(where:{ $0.provider == r.text(0) && $0.label == r.text(1) }) {
                        cues += CameraAction.cues(action,score:r.double(2))
                    }
                }
                if env["LOUPE_REPLAY_MEDIA"] != nil {
                    try #require(!row.1.contains("/") && row.1 != "..")
                }
                let url = env["LOUPE_REPLAY_MEDIA"].map { URL(fileURLWithPath:$0).appendingPathComponent(row.1) }
                    ?? URL(fileURLWithPath:"/sample/\(i)").appendingPathExtension((row.1 as NSString).pathExtension)
                shots.append(SequenceLabPlan.plannedShot(quality:maps[row.0],url:url,gridIndex:i,
                    dimensions:row.2,boxes:boxes[row.0],cues:cues,rules:rules,maximum:camera.maximumFitScale,
                    intensity:camera.intensity,viewport:size,framing:DetectorFraming(setup),instances:instances[i]))
                if env["LOUPE_SOLO_AUDIT"] != nil, let action = shots[i].actionSubject,
                   cues.contains(where:{ $0.subject.rawValue == action && !$0.subject.isCombination }) {
                    singleActions.insert(i)
                }
                if env["LOUPE_LEGACY_EDIT"] == "1" { shots[i].regions.removeAll() }
                if let vector { shots[i].sampleVisual(DirectorGrid(bytes:vector),boxes:boxes[row.0]) }
                shots[i].setForeground(instances[i])
            }
            print("CONTOURS",n+1,shots.count,shots.filter { !$0.outlines.isEmpty }.count,
                  shots.filter { !$0.poseContext.isEmpty }.count,maps.count)
            try #require(!shots.isEmpty)
            for i in shots.indices { shots[i].setQuality(maps[rows[i].0]) }
            SequenceLabPlan.blendReferences(&shots)
            var changed = 0, improved = 0, strong = 0
            let cell = CGSize(width:2048,height:3456)
            for shot in shots where !shot.lenses.isEmpty {
                let targets = shot.lenses
                let ranked = shot.ranked(targets,in:cell,zoom:3.8,pixels:cell)
                if let chosen = ranked.first, chosen != 0 {
                    changed += 1
                    if shot.legibilityLoss(targets[chosen]) < shot.legibilityLoss(targets[0]) { improved += 1 }
                }
                if shot.legibilityLoss(targets[0]) > 0.3 { strong += 1 }
            }
            print("QUALITY",n+1,maps.count,changed,improved,strong)
            var plan = SequenceLabPlan(shots:shots)
            plan.useShotSearch = env["LOUPE_LEGACY_EDIT"] != "1"
            print("FEATURES",n,shots.filter { $0.visual != nil }.count,instances.count)
            plan.screenPixels = size
            plan.viewport = CGSize(width:size.width/2,height:size.height/2)
            plan.emphasis = camera.emphasis
            plan.zoom = max(1,camera.maximumFitScale)*(active?.montage.tuning.zoom ?? 1)
            plan.allowsCloseUps = active?.montage.addsCloseUps ?? true
            plan.prefersDetail = plan.allowsCloseUps && (active?.montage.preferCloseUps ?? (camera.emphasis == .detail))
            if let active {
                plan.mix = active.context.mix
                plan.closeRate = active.context.closeRate
                plan.nativeRate = active.context.nativeRate
                plan.accent = active.context.accent
                print("PROFILE",width,limit,plan.closeRate.rawValue,plan.nativeRate.rawValue,active.montage.tuning.zoom)
            }
            plan.coverage = env["LOUPE_REPLAY_FILL"].flatMap(Int.init).flatMap(ContextSettings.Coverage.init(rawValue:)) ?? active?.context.coverage
            plan.events = plan.eventMap()
            let changes = try await SequenceEvidence.changes(path:path,seed:rows[0].0,setup:setup)
            var saved = [Int64:Set<String>]()
            try db.query("""
                SELECT file_id,label FROM library_scores JOIN files ON files.id=file_id
                WHERE folder=? AND provider='sequence-v1'
                """,[.int(folder)]) { r in saved[r.int(0),default:[]].insert(r.text(1)) }
            for change in changes { saved[change.id] = Set(change.scores.keys) }
            let near = Set(saved.filter { $0.value.contains("event:sequence-proximity") }.keys)
            let grounded = Set(saved.filter { $0.value.contains("event:sequence-interaction") }.keys)
            print("OVERLAP",n+1,near.count,grounded.count,near.intersection(grounded).count)
            print("PHASES",n+1,shots.filter { $0.accentConfidence > 0 }.count,plan.events.values.filter { $0.phase == .peak }.count,
                  grounded.count,boxes.values.filter { !($0.poses ?? []).isEmpty }.count)
            print("SET",n+1,shots.count,shots.filter { $0.focus != nil }.count,shots.filter { $0.interaction != nil }.count)
            for width in [3,5,7,11] {
                let themes = shots.indices.compactMap { plan.theme(at:$0,reach:width) }
                print("THEMES",n+1,width,shots.count,themes.count,themes.filter { $0.companion != nil }.count)
            }
            let widths = shots.indices.map { plan.reach($0,width:0) }
            print("ACTS",n+1,Set(plan.events.values.compactMap { $0.act?.number }).count,
                  [3,5,7,11].map { w in widths.filter { $0 == w }.count })
            #if DEBUG
            if env["LOUPE_SOLO_AUDIT"] != nil, let active {
                plan.editorial = active.context.referenceDirector != true
                plan.prepareQuality(DetailLimit(level:active.context.artifactLimit ?? .normal,pitch:env["LOUPE_REPLAY_PITCH"].flatMap(Double.init) ?? DetailLimit().pitch,
                                                ceiling:active.context.zoomCeiling ?? .automatic),samples:[:])
                print("RUN",n,shots.indices.filter { shots[$0].jointSubject != nil }.count,singleActions.count)
                for story in [true,false] {
                    var settings = active.context
                    settings.mode = story ? 2 : 1
                    guard let options = settings.activeDirection else { continue }
                    if env["LOUPE_DEPTH_AUDIT"] != nil {
                        for depth in env["LOUPE_STUDY_ONLY"] == "1" ? [100] : [40,70,85,100] {
                            let start = ContinuousClock.now
                            var choice = options
                            if env["LOUPE_WOW_AUDIT"] != nil { choice.profile = .wow }
                            choice.depth = depth
                            plan.direction = choice
                            let edit:[SequenceLabPlan.Beat]
                            if story {
                                edit = plan.timeline(stages:[],limit:limit,detail:choice.detail,replayWidth:nil)
                            } else {
                                let script = try await plan.windowScript(anchors:0..<shots.count,width:width,limit:limit,detail:choice.detail)
                                edit = script.keys.sorted().flatMap { script[$0] ?? [] }
                            }
                            print("PLAN_TIME",n,story,depth,start.duration(to:.now))
                            if let motion {
                                if depth == 100 {
                                    try await motion.run(plan,edit,set:n,story:story,names:rows.map { $0.1 })
                                }
                            } else { auditCoverage(plan,pages:edit,set:n,story:story,depth:depth) }
                        }
                        continue
                    }
                    var reference = [SequenceLabPlan.Beat]()
                    var referencePairs = Set<Int>()
                    let keys = Set(shots.flatMap { Array($0.subjects.keys) + Array($0.closeSubjects.keys) })
                    for rate in DirectorPolicy.Solo.allCases {
                        var choice = options
                        if env["LOUPE_WOW_AUDIT"] != nil { choice.profile = .wow }
                        var policy = options.policy
                        policy.solo = Dictionary(uniqueKeysWithValues:keys.map { ($0,rate) })
                        choice.editing = policy
                        plan.direction = choice
                        let pages:[SequenceLabPlan.Beat]
                        if story {
                            pages = plan.timeline(stages:[],limit:limit,detail:choice.detail,replayWidth:nil)
                        } else {
                            let script = try await plan.windowScript(anchors:0..<shots.count,width:width,limit:limit,detail:choice.detail)
                            pages = script.keys.sorted().flatMap { script[$0] ?? [] }
                        }
                        if rate == .normal { reference = pages }
                        let prior = Dictionary(grouping:reference,by:\.lead)
                        let current = Dictionary(grouping:pages,by:\.lead)
                        func content(_ beats:[SequenceLabPlan.Beat]?) -> [SequenceLabPlan.Beat]? {
                            beats?.map { beat in var copy = beat; copy.phrase = nil; return copy }
                        }
                        let changed = shots.indices.filter { content(prior[$0]) != content(current[$0]) }
                        let motionOnly = shots.indices.filter { prior[$0] != current[$0] && !changed.contains($0) }
                        print("SOLO_MOTION",n,story ? "story" : "window",rate.rawValue,motionOnly.count)
                        let outside = changed.filter { shots[$0].jointSubject == nil }
                        var solos = 0, groups = 0, unknown = 0
                        var paired = Set<Int>()
                        var singleCues = 0, outsideSolos = 0
                        for page in pages {
                            for (j,id) in page.panels.enumerated() where !page.originalFrames.contains(id) {
                                let i = SequenceLabPlan.source(id), shot = shots[i]
                                let lens = page.choices[i] ?? 0
                                let implicit = j > 0 && page.inspection && shot.lenses.indices.contains(lens)
                                guard let target = page.matched[id] ?? (implicit ? shot.lenses[lens] : nil) else { continue }
                                if target == shot.interaction && singleActions.contains(i) { singleCues += 1 }
                                else if target == shot.interaction { groups += 1; paired.insert(i) }
                                else if plan.themeKey(target,shot:shot) != nil {
                                    solos += 1
                                    if shots[i].jointSubject == nil { outsideSolos += 1 }
                                }
                                else { unknown += 1 }
                            }
                        }
                        let cuts = pages.filter { $0.cut != nil }.count
                        let moves = pages.filter { $0.destination != nil }.count
                        let inserts = pages.filter { $0.nativeCell != nil }.count
                        let collections = pages.filter { $0.isCollection }.count
                        let overview = pages.filter { $0.panels == [$0.lead] && $0.originalFrames.contains($0.lead) }.count
                        let duration = pages.reduce(0.0) { $0 + plan.readingTime($1,story:story) }
                        if rate == .normal { referencePairs = paired }
                        print("SOLO",n,story ? "story" : "window",rate.rawValue,shots.count,current.count,
                              pages.count,solos,groups,unknown,paired.count,cuts,moves,inserts,collections,overview,
                              changed.count,outside.count,Int(duration.rounded()),singleCues,outsideSolos,
                              referencePairs.subtracting(paired).count,paired.subtracting(referencePairs).count)
                        if rate == .never && limit == 0 && plan.mix != .profile &&
                           plan.allowsCloseUps && !choice.compare {
                            #expect(solos == outsideSolos)
                        }
                        if rate != .normal {
                            #expect(Set(prior.keys).isSubset(of:Set(current.keys)))
                            if !shots.contains(where:{ $0.jointSubject != nil }) { #expect(pages == reference) }
                        }
                    }
                }
                continue
            }
            if env["LOUPE_REPLAY_MEDIA"] != nil, let first = Int(env["LOUPE_REPLAY_ANCHOR"] ?? "") {
                try #require(first > 0 && first <= shots.count)
                let i = first-1
                let schedule = SequenceLabPlan.WindowSchedule(index:i,count:shots.count,width:width)
                let script = try await plan.windowScript(anchors:schedule.anchors,width:width,limit:limit,detail:.detailed)
                var pages = try #require(script[i])
                if let event = plan.events[first] { plan.directEvent(event,at:i,steps:&pages,limit:limit,detail:.detailed) }
                let lab = SequenceLab(frame:.zero)
                let misses = try await lab.auditCuts(pages,plan:plan,path:[0,1,2,3,2,1,2])
                print("CUT misses",misses)
                if env["LOUPE_REPLAY_REQUIRE_WARM"] == "1" {
                    try #require(misses.count == 7)
                    for visit in [2,4,6] { #expect(misses[visit] == 0) }
                }
                continue
            }
            #endif
            var baseline = [String:Set<String>]()
            for detail in [ContextSettings.Detail.detailed,.study] {
                if let directory = env["LOUPE_REPLAY_SHEET"] {
                    let anchor = max(0,min(shots.count-1,(Int(env["LOUPE_REPLAY_ANCHOR"] ?? "") ?? 1)-1))
                    let output = URL(fileURLWithPath:directory).appendingPathComponent("sheet-\(n+1)-\(detail.title).html")
                    try await writeSheet(plan,anchor:anchor,width:width,limit:limit,detail:detail,output:output)
                }
                var window = [SequenceLabPlan.Beat]()
                var changed = [Int]()
                var concentration = [Double]()
                let script = try await plan.windowScript(anchors:shots.indices,width:width,limit:limit,detail:detail)
                // Optional parity check against the former independent block replay.
                if env["LOUPE_REPLAY_CHECK_JOINS"] == "1" {
                    var previous = SequenceLabPlan.WindowScript()
                    for block in SequenceLabPlan.WindowSchedule.blocks(in:shots.indices) {
                        let pages = plan.reel(anchors:block,width:width,limit:limit,detail:detail)
                        previous.merge(pages,uniquingKeysWith:{ _,new in new })
                    }
                    var removed = [Int]()
                    for i in shots.indices where script[i] != previous[i] {
                        let before = try #require(previous[i])
                        let after = try #require(script[i])
                        let exit = try #require(before.last)
                        let entry = try #require(previous[i+1]?.first)
                        #expect(!after.isEmpty && Array(before.dropLast()) == after)
                        #expect(limit == 0 && exit.echoes(entry))
                        #expect(shots[i].gridNumber.isMultiple(of:SequenceLabPlan.WindowSchedule.blockSize))
                        removed.append(shots[i].gridNumber)
                    }
                    print("JOINS",n+1,detail.title,removed)
                }
                var old = SequenceLabPlan.WindowScript()
                if env["LOUPE_REPLAY_EDITOR"] != nil {
                    var before = plan
                    before.mix = .profile
                    old = try await before.windowScript(anchors:shots.indices,width:0,limit:0,detail:detail)
                }
                for anchors in SequenceLabPlan.WindowSchedule.blocks(in:shots.indices) {
                    if env["LOUPE_REPLAY_EDITOR"] != nil {
                        for i in anchors where script[i] != old[i] { changed.append(i+1) }
                        func topShare(_ script:[Int:[SequenceLabPlan.Beat]]) -> Double? {
                            var totals = [String:Double]()
                            for i in anchors {
                                for beat in script[i] ?? [] {
                                    for (key,t) in plan.exposure(beat,story:false).seconds { totals[key,default:0] += t }
                                }
                            }
                            guard totals.count > 1, let largest = totals.values.max() else { return nil }
                            return largest / totals.values.reduce(0,+)
                        }
                        if let a = topShare(old), let b = topShare(script) { concentration.append(b-a) }
                    }
                    for i in anchors {
                        var steps = try #require(script[i])
                        if let event = plan.events[i+1] { plan.directEvent(event,at:i,steps:&steps,limit:limit,detail:detail) }
                        if let requested = env["LOUPE_REPLAY_ANCHOR"], let center = Int(requested), abs(center-i-1) <= 4 {
                            func box(_ rect:CGRect) -> [Int] {
                                [rect.minX,rect.minY,rect.width,rect.height].map { Int(($0*100).rounded()) }
                            }
                            for (k,beat) in steps.enumerated() {
                                if beat.panels.count == 2, beat.overview {
                                    let shot = shots[beat.lead]
                                    let wide = shot.columnCrop(size,target:nil,zoom:plan.zoom) ?? shot.wideCrop(in:size,zoom:plan.zoom)
                                    print("PAIR",n+1,detail.title,i+1,k+1,beat.cut != nil,beat.destination != nil,
                                          beat.nativeCell != nil,shot.standalone,wide.map(box) ?? [],
                                          shot.protectedDetails.count)
                                }
                                print("PAGE",n+1,detail.title,i+1,k+1,beat.layout.rawValue,beat.panels,beat.inspection,beat.studyExtra,
                                      beat.choices,beat.matched.keys.sorted(),beat.leadShare,beat.overview,beat.pageCrops.mapValues(box),beat.spread?.mask ?? -1,
                                      beat.panels.map { id in
                                          let shot = shots[SequenceLabPlan.source(id)]
                                          return [shot.foregroundBounds,shot.pageSubject,shot.focus,beat.matched[id]].map { $0.map(box) ?? [] }
                                      })
                            }
                            for (k,beat) in steps.enumerated() where beat.inspection {
                                guard let j = beat.panels.firstIndex(of:~i), let pick = beat.choices[i],
                                      shots[i].lenses.indices.contains(pick) else { continue }
                                let slots = SequenceLab.slots(count:beat.panels.count,size:plan.viewport,share:beat.leadShare,
                                                              fraction:1,nested:false,columns:beat.columns)
                                let box = shots[i].lenses[pick]
                                let crop = shots[i].detailCrop(box,in:slots[j].size,zoom:beat.detailCeilings[~i] ?? plan.zoom)
                                let gain = slots[j].width/crop.width/min(slots[0].width,slots[0].height*shots[i].aspect)
                                print("INSERT",n+1,detail.title,k+1,steps.count,beat.columns,beat.leadShare,gain,crop)
                            }
                        }
                        window += steps
                    }
                }
                let runs = window.indices.filter { k in
                    let page = window[k]
                    return page.panels.count >= 3 && page.layout != .standard && !page.layout.overlay
                }
                let echoes = runs.filter { k in
                    guard k+1 < window.count else { return false }
                    let next = window[k+1]
                    return next.panels.count > 1 && Set(next.panels.map(SequenceLabPlan.source)).isSubset(of:Set(window[k].panels.map(SequenceLabPlan.source)))
                }
                print("AFTER",n+1,detail.title,runs.count,echoes.count,echoes.prefix(15).map { window[$0].lead+1 })
                let widePairs = window.filter { b in
                    b.panels.count == 2 && b.panels.allSatisfy { $0 >= 0 && shots[$0].aspect > 1 }
                }
                var misses = 0, measured = 0, blank:CGFloat = 0
                for pair in widePairs where [.standard,.soft,.rail].contains(pair.layout) {
                    guard let a = pair.pageCrops[pair.panels[0]], let b = pair.pageCrops[pair.panels[1]] else { continue }
                    let share = pair.spread?.boxes.first.map { $0.width*$0.height } ?? pair.leadShare
                    let x = 1/(max(1,a.width)*max(1,a.height)), y = 1/(max(1,b.width)*max(1,b.height))
                    let fill = share*x+(1-share)*y
                    if fill < 0.90 || min(x,y) < 0.80 { misses += 1 }
                    measured += 1
                    blank += 1-fill
                }
                print("COVERAGE",n+1,detail.title,measured,misses,blank)
                let plain = widePairs.filter { $0.layout == .standard || $0.layout == .soft }
                let weak = plain.filter { b in
                    b.panels.allSatisfy { id in
                        guard let crop = b.pageCrops[id] else { return true }
                        return crop.width >= 0.94 && crop.height >= 0.94
                    }
                }
                print("WIDE",n+1,detail.title,widePairs.count,plain.count,weak.count,
                      weak.filter { $0.inspection }.count,weak.filter { $0.destination != nil }.count,
                      weak.filter { $0.panels.contains { shots[$0].standalone } }.count)
                let cards = window.compactMap { $0.spread }.filter { $0.layout != .oblique }
                print("OBLIQUE",n+1,detail.title,window.filter { $0.layout == .oblique }.count)
                print("CARDS",n+1,detail.title,cards.count,cards.filter { $0.mask > 0 }.count,
                      cards.filter { $0.mask > 0 && $0.mask != 34 }.count)
                let spreads = window.filter { $0.pageCrops.count >= 2 }
                let rail = spreads.filter { $0.panels.count >= 3 }
                let occupied = spreads.map { beat -> CGFloat in
                    if let spread = beat.spread, spread.layout == .oblique {
                        return spread.crops.values.map { min(1,1/$0.height) }.min() ?? 0
                    }
                    if let spread = beat.spread, spread.layout == .framing, let main = spread.crops[beat.lead] {
                        return min(1,1/main.width)*min(1,1/main.height)
                    }
                    let cells = beat.spread?.slots(size) ?? beat.layout.slots(beat.panels,size:size) ??
                        SequenceLab.slots(count:beat.panels.count,size:size,share:beat.leadShare,
                                          fraction:1,nested:false,columns:beat.columns)
                    return zip(cells,beat.panels).reduce(CGFloat.zero) { sum,pair in
                        guard let crop = beat.pageCrops[pair.1] else { return sum }
                        let weight = beat.layout == .diagonal ? 0.5 : pair.0.width*pair.0.height/(size.width*size.height)
                        return sum + weight*min(1,1/crop.width)*min(1,1/crop.height)
                    }
                }
                if let key = env["LOUPE_REPLAY_SUBJECT"] {
                    let ids = shots.indices.filter { shots[$0].subjects[key] != nil }
                    let readable = ids.filter { SequenceLabPlan.readable(shots[$0].subjects[key]!,on:shots[$0].quality,local:true) }
                    let viable = readable.filter { id in
                        let shot = shots[id], target = shot.subjects[key]!
                        guard let native = shot.nativeSize else { return false }
                        let cell = CGSize(width:size.width*(shot.aspect < 1 ? 0.61:0.46),height:size.height)
                        let fit = min(cell.width/native.width,cell.height/native.height)
                        let cap = min(1,8192/max(native.width,native.height),plan.zoom*min(size.width/native.width,size.height/native.height))/fit
                        let crop = shot.detailCrop(target,in:cell,zoom:cap)
                        return target.width*target.height >= 0.14*crop.width*crop.height
                    }
                    let selected = window.filter { beat in
                        guard let box = shots[beat.lead].subjects[key] else { return false }
                        return beat.matched[~beat.lead] == box
                    }
                    let compact = selected.filter { $0.panels.count == 3 && $0.inspection }
                    print("SUBJECT",n+1,detail.title,ids.count,readable.count,viable.count,selected.count,
                          compact.map { $0.lead+1 },selected.map { $0.lead+1 })
                }
                if env["LOUPE_REPLAY_EDITOR"] != nil { print("EDITOR",n+1,detail.title,changed.count,changed)
                    print("MIX",n+1,detail.title,concentration.count,concentration.reduce(0,+),concentration.filter { $0 < -0.01 }.count,concentration.filter { $0 > 0.01 }.count) }
                for (name,pages) in [("window",window)] {
                    let roles = pages.compactMap(\.sceneRole)
                    print("SCENES",n+1,detail.title,name,roles.count,roles.filter{$0 == .accent}.count,
                          roles.filter{$0 == .release}.count,pages.filter{$0.settled}.count)
                }
                print("FOLIO",n+1,detail.title,window.filter{$0.layout == .folio}.count)
                let native = window.filter { $0.nativeCell != nil }
                print("NATIVE",n+1,detail.title,native.count,native.map { $0.lead+1 })
                if !native.isEmpty {
                    for beat in native.prefix(Int(env["LOUPE_REPLAY_SAMPLES"] ?? "") ?? native.count) {
                        let slot = try #require(beat.nativeCell), id = beat.panels[slot]
                        let row = rows[SequenceLabPlan.source(id)], dim = row.2
                        let crop = try #require(beat.pageCrops[id])
                        let cell = SequenceLab.slots(count:beat.panels.count,size:size,share:beat.leadShare,
                                                     fraction:1,nested:false,columns:beat.columns)[slot]
                        let rect = crop.applying(.init(scaleX:dim.width,y:dim.height))
                        print("TARGET",n+1,detail.title,beat.lead+1,beat.panels.count,Int(cell.width),Int(cell.height),
                              Int((100*cell.width/rect.width).rounded()))
                        guard let path = env["LOUPE_REPLAY_REGION_PATH"],
                              env["LOUPE_REPLAY_REGION_FOLDER"] == String(folder) else { continue }
                        let url = URL(fileURLWithPath:path,isDirectory:true).appendingPathComponent(row.1)
                        let full = env["LOUPE_REPLAY_FULL"] != nil && detail == .detailed
                        let elapsed = try await Task.detached(priority:.utility) {
                            let begin = ProcessInfo.processInfo.systemUptime
                            let data = try Data(contentsOf:url)
                            let start = ProcessInfo.processInfo.systemUptime
                            let size = PixelSize(width:Int(dim.width),height:Int(dim.height))
                            let (pixels,box) = try url.pathExtension.lowercased() == "jxl"
                                ? JXLDecoder(role:.other).region(data,size:size,rect:rect)
                                : TurboJPEGDecoder().region(data,size:size,rect:rect)
                            guard box.contains(rect),pixels.pixelSize.width == Int(box.width) else { throw DecodeError.unreadable }
                            let done = ProcessInfo.processInfo.systemUptime
                            _ = try await TiledImage.make(from:pixels)
                            let uploaded = ProcessInfo.processInfo.systemUptime
                            var timings = [data.count,Int((start-begin)*1000),Int((done-start)*1000),
                                           Int((uploaded-done)*1000),Int((uploaded-begin)*1000)]
                            if full {
                                let decoder:any ImageDecoder = url.pathExtension.lowercased() == "jxl" ? JXLDecoder() : TurboJPEGDecoder()
                                let t = ProcessInfo.processInfo.systemUptime
                                let source = try decoder.decodeFull(data,info:decoder.probe(data))
                                let decoded = ProcessInfo.processInfo.systemUptime
                                _ = try await TiledImage.make(from:source)
                                let ready = ProcessInfo.processInfo.systemUptime
                                timings += [Int((decoded-t)*1000),Int((ready-decoded)*1000),Int((ready-t)*1000)]
                            }
                            return timings
                        }.value
                        print("REGION",detail.title,beat.lead+1,SequenceLabPlan.source(id)+1,Int(rect.minX),Int(rect.minY),Int(cell.width),Int(cell.height),
                              Int((100*cell.width/rect.width).rounded()),elapsed)
                    }
                }
                print("SPREADS",n+1,detail.title,spreads.count,rail.count,occupied.reduce(0,+)/CGFloat(max(1,occupied.count)))
                if env["LOUPE_REPLAY_ANCHOR"] != nil {
                    print("SPREAD EXAMPLES",n+1,detail.title,spreads.prefix(5).map { $0.lead+1 })
                    print("SEAMS",n+1,detail.title,window.filter { $0.layout == .diagonal }.map { $0.lead+1 })
                    print("RHYTHM",n+1,detail.title,window.filter { $0.layout == .filmSurround }.map { "\($0.lead+1)/\($0.overview ? "wide":"close")" })
                    let faces = window.filter { beat in
                        guard let area = beat.matched[~beat.lead] else { return false }
                        return shots[beat.lead].faces.contains(area)
                    }
                    print("PORTRAITS",n+1,detail.title,faces.map { $0.lead+1 })
                    print("ROWS",n+1,detail.title,window.filter { $0.layout.isFilm }.map { "\($0.lead+1)/\($0.layout.rawValue)/\($0.panels.count)" })
                    print("FILM",n+1,detail.title,window.filter { $0.layout.isFilm }.map { $0.lead+1 })
                }
                var pairs = 0, longestPairRun = 0
                for page in window {
                    pairs = page.panels.count == 2 && page.layout == .standard ? pairs+1 : 0
                    longestPairRun = max(longestPairRun,pairs)
                }
                let accents = window.filter { $0.layout == .bands || $0.layout == .strip }
                print("ACCENTS",n+1,detail.title,accents.map { ($0.lead+1,$0.panels.count) })
                print("CADENCE",n+1,detail.title,plan.zoom,longestPairRun,
                      window.filter { $0.destination != nil }.count,
                      Dictionary(grouping:window,by:{ $0.layout.rawValue }).mapValues { $0.count })
                if let raw = env["LOUPE_REPLAY_ANCHOR"], let anchor = Int(raw) {
                    for i in shots.indices where abs(i+1-anchor) <= 3 {
                        let shot = shots[i]
                        print("RANGE",n+1,detail.title,i+1,plan.reach(i,width:0),shot.standalone,
                              shot.faces.count,shot.subjects.count,shot.lenses.count,
                              Int((shot.interaction?.width ?? 0)*100),Int((shot.interaction?.height ?? 0)*100),
                              window.filter { $0.lead == i }.map { $0.panels.count })
                    }
                }
                let story = plan.timeline(stages:[],limit:limit,detail:detail,replayWidth:nil)
                if env["LOUPE_REPLAY_RATES"] == String(folder), detail == .study {
                    for (close,extreme) in [(ContextSettings.CloseRate.fewer,ContextSettings.NativeRate.normal),
                        (.normal,.off),(.normal,.rare),(.normal,.normal),(.normal,.often),(.more,.normal)] {
                        var variant = plan
                        variant.closeRate = close
                        variant.nativeRate = extreme
                        let edited = try await variant.windowScript(anchors:shots.indices,width:0,limit:0,detail:detail)
                        let pages = shots.indices.flatMap { edited[$0] ?? [] }
                        let movie = variant.timeline(stages:[],limit:0,detail:detail,replayWidth:nil)
                        for (mode,list) in [("window",pages),("story",movie)] {
                            let pairs = list.filter { $0.panels == [$0.lead,~$0.lead] }.count
                            print("RATES",mode,close.rawValue,extreme.rawValue,list.count,pairs,list.filter{$0.nativeCell != nil}.count)
                        }
                    }
                }
                print("NATIVE-STORY",n+1,detail.title,story.filter{$0.nativeCell != nil}.count,story.count)
                for (mode,beats) in [("window",window),("story",story)] {
                    var solo = 0, narrow = 0, extras = 0, overlays = 0, run = 0, longest = 0, repeats = 0
                    var prior:SequenceLabPlan.Beat?
                    var lastRects = [CGRect]()
                    var detailCells = 0, pairedInspections = 0
                    var narrowWithFocus = 0, strips = 0, narrowWithLenses = 0
                    for beat in beats {
                        let shot = shots[beat.lead]
                        if beat.panels.count == 1 {
                            solo += 1
                            if shot.aspect < 1 && beat.overview && beat.matched.isEmpty {
                                narrow += 1
                                if shot.focus != nil { narrowWithFocus += 1 }
                                if shot.lenses.count > 1 { narrowWithLenses += 1 }
                            }
                        }
                        if beat.inspection {
                            extras += 1
                            detailCells += beat.panels.count - 1
                            if beat.panels.count >= 3 { pairedInspections += 1 }
                        }
                        if beat.layout.overlay { overlays += 1 }
                        let ids = beat.panels
                        let layout = beat.layout.styled(.automatic,count:ids.count)
                        let rects:[CGRect]
                        if let custom = beat.spread?.slots(plan.viewport) ?? layout.slots(ids,size:plan.viewport) {
                            rects = custom
                        } else if case .series = beat.cut {
                            rects = SequenceLabPlan.Layout.strip.slots(ids,size:plan.viewport) ?? []
                        } else if mode == "story", !beat.inspection, (2...3).contains(ids.count), beat.cut == nil {
                            let aspects = ids.map { shots[SequenceLabPlan.source($0)].aspect }
                            rects = SequenceLab.storySlots(aspects:aspects,size:plan.viewport,share:beat.leadShare)
                        } else {
                            rects = SequenceLab.slots(count:ids.count,size:plan.viewport,share:beat.leadShare,
                                                      fraction:1,nested:mode == "story" && !beat.inspection,columns:beat.columns)
                        }
                        if rects.count >= 3 && rects.allSatisfy({ $0.height == plan.viewport.height }) { strips += 1 }
                        if let prev = prior {
                            if prev.layout == beat.layout && rects == lastRects { run += 1 }
                            else { run = 1 }
                            if rects == lastRects && prev.layout == beat.layout && prev.panels == beat.panels && prev.matched == beat.matched
                                && prev.choices == beat.choices && prev.overview == beat.overview &&
                                prev.pageCrops == beat.pageCrops && prev.destination == beat.destination &&
                                prev.spread == beat.spread { repeats += 1 }
                        } else { run = 1 }
                        longest = max(longest,run)
                        lastRects = rects
                        prior = beat
                    }
                    let lenses = Set(beats.filter(\.inspection).flatMap { beat in
                        // Choices include the whole context. Only an on-screen
                        // source can contribute a visible inspection.
                        let visible = Set(beat.panels.map(SequenceLabPlan.source))
                        return beat.choices.filter { visible.contains($0.key) }.map { "\($0.key)/\($0.value)" }
                    })
                    if detail == .detailed { baseline[mode] = lenses }
                    else if let earlier = baseline[mode] {
                        #expect(earlier.subtracting(lenses).isEmpty)
                        print("LENSES",n+1,mode,earlier.count,lenses.count,earlier.subtracting(lenses).count)
                    }
                    if active != nil {
                        let notes = beats.compactMap { $0.editorialNote }
                        let keys = ["Compared","Hold lead","Introduce next","becomes lead","Match subject","Rest after","at peak","Lead becomes","Act accent","Return to overview"]
                        print("CONTINUITY",n+1,mode,detail.title,keys.map { key in notes.filter { $0.contains(key) }.count })
                        print("OUTSIDE",n+1,mode,detail.title,beats.filter { $0.spread?.mask == 38 && $0.panels.count == 2 }.map { $0.lead+1 })
                        print("MEDALLIONS",n+1,mode,detail.title,beats.filter { $0.spread?.mask == 38 && $0.panels.count > 2 }.map { $0.lead+1 })
                        print("SHAPES",n+1,mode,detail.title,beats.filter { $0.spread?.mask == 37 }.map { $0.lead+1 },
                              beats.filter { $0.layout == .lens }.count)
                    }
                    print("MASKS",n+1,mode,detail.title,beats.filter { $0.spread?.mask == 42 }.count,
                          beats.filter { $0.spread?.mask == 37 }.count,shots.filter { !$0.silhouette.isEmpty }.count)
                    print("EDIT",n+1,mode,detail.title,beats.count,solo,narrow,extras,overlays,longest,repeats,narrowWithFocus,narrowWithLenses,strips,detailCells,pairedInspections)
                    #expect(Set(beats.map(\.lead)).count == shots.count)
                }
            }
        }
    }
}

extension ContextReplayTests {
    @Test func detailPrefersReadableSubjectAndKeepsAnInteractionInsideTheCrop() throws {
        var bytes = Data()
        for _ in 0..<CropQuality.side {
            for x in 0..<CropQuality.side {
                bytes.append(contentsOf:x < CropQuality.side/2 ? [20,3,15] : [120,21,75])
            }
        }
        let map = try #require(CropQuality(data:bytes))
        let weak = CGRect(x:0.20,y:0.4,width:0.1,height:0.1)
        let clear = CGRect(x:0.7,y:0.4,width:0.1,height:0.1)
        var shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/sample.jpg"),tags:[],
            focus:weak,pace:1,alternatives:[clear])
        let cell = CGSize(width:1000,height:1000)
        #expect(shot.ranked(shot.targets,in:cell,zoom:4,pixels:cell) == [0,1])
        shot.setQuality(map)
        #expect(shot.ranked(shot.targets,in:cell,zoom:4,pixels:cell) == [1,0])
        let wide = shot.detailCrop(weak,in:cell,zoom:4)
        let tight = shot.detailCrop(clear,in:cell,zoom:4)
        #expect(wide.width > tight.width)
        #expect(wide.contains(weak))
        let pair = CGRect(x:0.59,y:0.4,width:0.21,height:0.1)
        shot.actionSubject = "pair"
        shot.subjects["pair"] = pair
        let joint = shot.detailCrop(clear,in:cell,zoom:4)
        #expect(joint.contains(pair))
        #expect(joint.width == tight.width)
        shot.nativeSize = CGSize(width:1200,height:1200)
        #expect(shot.cropLoss(clear,crop:joint,pixels:cell) > shot.cropLoss(clear,crop:joint,pixels:CGSize(width:250,height:250)))
    }
}

extension ContextReplayTests {
    @Test func optionalStudyViewsCompareAcrossFilesButPreserveScaleChanges() throws {
        var data = Data()
        for _ in 0..<CropQuality.side {
            for x in 0..<CropQuality.side {
                data.append(contentsOf:[UInt8(x*19),20,72])
            }
        }
        let map = try #require(CropQuality(data:data))
        let box = CGRect(x:0.42,y:0.42,width:0.16,height:0.16)
        var shots = (0...2).map {
            SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/\($0).jpg"),tags:[],focus:box,pace:1)
        }
        for i in shots.indices { shots[i].setQuality(map) }
        let plan = SequenceLabPlan(shots:shots)
        let frame = CGRect(x:0.25,y:0.25,width:0.50,height:0.50)
        let view = SequenceLabPlan.ProjectedView(source:0,crop:frame,scale:900)
        #expect(plan.repeats(view,.init(source:1,crop:frame,scale:940)))
        #expect(!plan.repeats(view,.init(source:1,crop:frame,scale:1800)))
        #expect(!plan.repeats(view,.init(source:1,crop:frame.offsetBy(dx:0.24,dy:0),scale:900)))
        var steps = [1,2].map { index in
            SequenceLabPlan.Beat(lead:0,panels:[0,index],seconds:1,chapter:"",
                                 choices:[index:0],leadShare:0.52,inspection:true,studyExtra:index == 2)
        }
        var history = SequenceLabPlan.EditMemory()
        plan.vary(&steps,memory:&history)
        #expect(steps.count == 1)
        #expect(steps.first?.panels == [0,1])
    }
}

extension ContextReplayTests {
    @Test func visibilityNeedsLightContrastAndEdges() throws {
        let rect = CGRect(x:0.4,y:0.4,width:0.2,height:0.2)
        func visible(_ sample:[UInt8]) -> Bool {
            let data = Data(Array(repeating:sample,count:144).flatMap { $0 })
            return SequenceLabPlan.readable(rect,on:CropQuality(data:data))
        }
        #expect(!SequenceLabPlan.readable(rect,on:nil))
        #expect(!visible([22,48,100]))
        #expect(!visible([128,3,100]))
        #expect(!visible([128,48,12]))
        #expect(visible([128,48,100]))
    }

    @Test func portraitUsesNearbyCompanion() throws {
        let face = CGRect(x:0.4,y:0.2,width:0.13,height:0.15)
        let near = CGRect(x:0.34,y:0.4,width:0.25,height:0.18)
        let far = CGRect(x:0.78,y:0.37,width:0.12,height:0.15)
        let joint = try #require(SequenceLabPlan.portraitGroup(face:face,parts:[far,near],poses:[]))
        #expect(joint.contains(face) && joint.contains(near))
        #expect(!joint.intersects(far))
        #expect(SequenceLabPlan.portraitGroup(face:face,parts:[far],poses:[]) == nil)
    }

    @Test func subjectSeriesRespectsWindowAndResolution() throws {
        let size = CGSize(width:6144,height:3456)
        var shots = [SequenceLabPlan.Shot]()
        for i in 0..<5 {
            let x = 0.16 + Double(i)*0.09
            let cat = CGRect(x:x,y:0.18,width:0.12,height:0.32)
            let ball = CGRect(x:x,y:0.64,width:0.24,height:0.15)
            shots.append(.init(url:URL(fileURLWithPath:"/sample/\(i).jpg"),tags:[],focus:cat,pace:1,
                               gridNumber:i+1,aspect:1.5,nativeSize:CGSize(width:12000,height:8000),
                               subjects:["cat":cat,"ball":ball]))
        }
        var plan = SequenceLabPlan(shots:shots)
        plan.screenPixels = size
        let narrow = try #require(plan.comparison(2,reach:3,detail:.detailed))
        #expect(narrow.layout == .strip && Set(narrow.panels) == [1,2,3])
        let wide = try #require(plan.comparison(2,reach:5,detail:.detailed))
        #expect(wide.layout == .bands && wide.matched.count == 5)
        #expect(wide == plan.comparison(2,reach:5,detail:.detailed))
        let cells = try #require(wide.layout.slots(wide.panels,size:size))
        #expect(abs(cells.reduce(0) { $0+$1.width*$1.height } - size.width*size.height) < 1)
        for i in cells.indices {
            #expect(cells.prefix(i).allSatisfy { $0.intersection(cells[i]).isEmpty })
        }
        plan.zoom = 1
        #expect(plan.comparison(2,reach:5,detail:.detailed) == nil)
    }

    @Test func cameraRestsOnTarget() {
        let start = CGRect(x:0,y:0,width:1,height:1)
        let end = CGRect(x:0.25,y:0.25,width:0.5,height:0.5)
        let beat = SequenceLabPlan.Beat(lead:0,panels:[0],seconds:3,chapter:"",destination:end)
        #expect(beat.cameraCrop(from:start,phase:0.05) == start)
        #expect(beat.cameraCrop(from:start,phase:0.8) == end)
        #expect(beat.cameraCrop(from:start,phase:1) == end)
    }
}

extension ContextReplayTests {
    @Test func contextPairKeepsActionAndProtectedMargins() throws {
        let group = CGRect(x:0.55,y:0.23,width:0.30,height:0.45)
        let other = CGRect(x:0.04,y:0.3,width:0.14,height:0.20)
        var shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/sample/1.jpg"),tags:[],focus:group,pace:1,
            aspect:1.5,actionSubject:"group",nativeSize:CGSize(width:12000,height:8000),
            subjects:["group":group,"ball":other])
        let cell = CGSize(width:2800,height:3456)
        let crop = try #require(shot.contextOverview(in:cell,aspect:1.5))
        #expect(crop.contains(group) && crop.width < 1 && crop.height > 1)
        shot.faces = [other]
        let safe = try #require(shot.contextOverview(in:cell,aspect:1.5))
        #expect(safe.contains(group) && safe.contains(other))
        var plan = SequenceLabPlan(shots:[shot])
        plan.screenPixels = CGSize(width:6144,height:3456)
        #expect(plan.studyView(0,key:"ball",cell:cell) == nil)
    }
}

extension ContextReplayTests {
    private func landscapePlan() -> SequenceLabPlan {
        var frames = [SequenceLabPlan.Shot]()
        for i in 0..<5 {
            let box = CGRect(x:0.25+Double(i)*0.09,y:0.37,width:0.18,height:0.23)
            let head = CGRect(x:box.minX,y:0.24,width:0.16,height:0.20)
            frames.append(.init(url:URL(fileURLWithPath:"/samples/\(i).jpg"),tags:[],focus:box,pace:1,
                                gridNumber:i+1,faces:[head],portraitBounds:[head],aspect:1.50,
                                actionSubject:"play",nativeSize:CGSize(width:10800,height:7200),subjects:["play":box]))
        }
        var plan = SequenceLabPlan(shots:frames)
        plan.screenPixels = CGSize(width:6144,height:3456)
        return plan
    }

    @Test func outsideInsetPreservesCameraAndRestoresHiddenSubject() throws {
        var shots = landscapePlan().shots
        let face = CGRect(x:0.22,y:0.04,width:0.10,height:0.12)
        shots[0].faces = [face]
        var plan = SequenceLabPlan(shots:shots)
        plan.zoom = 5
        var beat = SequenceLabPlan.Beat(lead:0,panels:[0],seconds:2,chapter:"")
        let screen = CGSize(width:3840,height:2160)
        let main = CGRect(x:0.1,y:0.30,width:0.64,height:0.54)
        beat.pageCrops[0] = main
        let page = try #require(plan.outsideInset(beat,screen:screen))
        #expect(page.panels == [0,~0])
        #expect(page.pageCrops[0] == main)
        #expect(page.matched[~0] == face)
        #expect(page.pageCrops[~0]?.contains(face) == true)
        #expect(page.spread?.mask == 38)
        let box = try #require(page.spread?.boxes.last)
        #expect(box.minX > (0.43-main.minX)/main.width)
        shots[0].silhouette = [main]
        #expect(SequenceLabPlan(shots:shots).outsideInset(beat,screen:screen) == nil)
        beat.pageCrops[0] = CGRect(x:0,y:0,width:1,height:1)
        #expect(plan.outsideInset(beat,screen:screen) == nil)
    }

    @Test func framingNeedsRelatedViewsAndDoesNotReplaceARelease() throws {
        var plan = landscapePlan()
        var beat = SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:2,chapter:"")
        #expect(plan.framingSubject(beat) == "play")
        beat.cut = .preview("walk")
        #expect(plan.framingSubject(beat) == nil)
        beat.cut = nil
        plan.events[1] = .init(scene:0,role:"Close",score:0)
        let screen = try #require(plan.screenPixels)
        #expect(plan.spread(for:beat,screen:screen,story:false,previous:nil)?.layout != .framing)
        var shots = plan.shots
        shots[1].subjects = [:]
        #expect(SequenceLabPlan(shots:shots).framingSubject(beat) == nil)
    }

    @Test func sparseNoiseDoesNotWidenTheComposition() throws {
        var bits = Data(repeating:0,count:ForegroundMap.plane)
        for y in 24..<124 { for x in 5..<14 { bits[y*20+x] = 255 } }
        bits[0] = 1
        let map = try #require(ForegroundMap(bits))
        #expect(map.needsVerification)
        let box = map.occupiedRows().reduce(CGRect.null) { $0.union($1) }
        #expect(box.minX == 0.25 && box.minY == 0.15)
        #expect(map.contains(.zero))
    }

    @Test func arcUsesSupportingPhotoAndStopsAtSceneBoundary() throws {
        var plan = landscapePlan()
        plan.events[1] = .init(scene:1,role:"Opening",score:0)
        plan.events[2] = .init(scene:1,role:"Return",score:0)
        let a = SequenceLabPlan.Beat(lead:0,panels:[0,1,2],seconds:2,chapter:"",layout:.film,reach:5)
        let b = SequenceLabPlan.Beat(lead:1,panels:[1],seconds:2,chapter:"",overview:true)
        let screen = try #require(plan.screenPixels)
        var pages = [a,b]
        plan.finishArc(&pages,screen:screen,detail:.study)
        #expect(pages[0].intent == .bridge && pages[1].intent == .resolve)
        #expect(pages[1].emphasisHold > 1)
        #expect(pages[1].editorialNote?.contains("becomes lead") == true)
        plan.events[2] = .init(scene:2,role:"Opening",score:0)
        var separate = [a,b]
        plan.finishArc(&separate,screen:screen,detail:.study)
        #expect(separate == [a,b])
    }

    @Test func mappedPeakHoldsOneAccentAndOneLaterOverview() throws {
        var plan = landscapePlan()
        let act = SequenceLabPlan.Act(number:1,range:1...3,chapter:1...3,peak:2)
        for n in 1...3 { plan.events[n] = .init(scene:1,role:"Development",score:1,act:act) }
        let wide = SequenceLabPlan.Beat(lead:1,panels:[1],seconds:2,chapter:"",overview:true)
        var detail = wide
        detail.overview = false
        detail.inspection = true
        let end = SequenceLabPlan.Beat(lead:2,panels:[2],seconds:2,chapter:"",overview:true)
        var pages = [wide,detail,end]
        let screen = try #require(plan.screenPixels)
        plan.finishArc(&pages,screen:screen,detail:.study,story:true)
        #expect(pages[0].emphasisHold == 1)
        #expect(pages[1].emphasisHold > pages[2].emphasisHold)
        #expect(pages[2].emphasisHold > 1)
        #expect(pages.map { $0.lead } == [1,1,2])
    }

    @Test func soloFillUsesGoalAndHonoursSubjectAndResolution() {
        var shot = landscapePlan().shots[0]
        let screen = CGSize(width:3840,height:2160)
        let ratio = screen.width/screen.height/shot.aspect
        let fit = CGRect(x:(1-ratio)/2,y:0,width:ratio,height:1)
        for goal in ContextSettings.Coverage.allCases {
            let result = shot.fillOverview(fit,screen:screen,goal:goal,zoom:2)
            #expect(abs(1/result.width-goal.floor) < 0.001)
            #expect(result.contains(shot.faces[0]))
            #expect(abs(result.width/result.height-ratio) < 0.001)
        }
        shot.protectedDetails = [CGRect(x:0.2,y:0,width:0.4,height:1)]
        #expect(shot.fillOverview(fit,screen:screen,goal:.dense,zoom:2) == fit)
        shot.protectedDetails = []
        shot.nativeSize = CGSize(width:1200,height:800)
        #expect(shot.fillOverview(fit,screen:screen,goal:.dense,zoom:2) == fit)
    }

    @Test func narrowBackgroundAllowsTallInset() throws {
        let shot = landscapePlan().shots[0]
        let view = CGRect(x:0,y:0,width:1,height:1)
        let anchor = CGRect(x:0,y:0,width:0.70,height:1)
        let screen = CGSize(width:1000,height:1000)
        let box = try #require(shot.lensFrame(crop:view,screen:screen,preferRight:true,anchor:anchor,shape:0.65))
        #expect(box.height > box.width && box.minX > 700)
        #expect(shot.lensFrame(crop:view,screen:screen,preferRight:true,anchor:anchor) == nil)
    }

    @Test func repeatNeedsMatchingGeometryAndScale() {
        var beat = SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:2,chapter:"")
        let crop = CGRect(x:0.1,y:0.1,width:0.7,height:0.7)
        beat.pageCrops = [0:crop,1:crop]
        var next = beat
        next.pageCrops[0] = crop.offsetBy(dx:0.04,dy:0)
        #expect(next.nearRepeat(of:beat))
        next.layout = .strip
        #expect(!next.nearRepeat(of:beat))
        next.layout = beat.layout
        next.pageCrops[0] = crop.insetBy(dx:0.15,dy:0.15)
        #expect(!next.nearRepeat(of:beat))
    }

    @Test func cutoutRepairsSmallHolesWithoutGrowingTheOuterEdge() throws {
        var bits = Data(repeating:0,count:ForegroundMap.plane)
        bits[80*20+10] = 0b01100110
        let raw = try #require(ForegroundMap(bits))
        let matte = raw.insetMatte()
        #expect(matte.bits[80*20+10] == 0b01111110)
        #expect(raw.bits == bits)
        #expect(matte.bits[79*20+10] == 0)
    }

    @Test func contactEdgesStayOpaqueToTheFrameEvenAcrossMissingRows() throws {
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let rows = [CGRect(x:0.2,y:0,width:0.3,height:0.4),CGRect(x:0.4,y:0.55,width:0.4,height:0.45)]
        for right in [true,false] {
            let profile = ForegroundMap.contactWidths(rows,trim:unit,right:right)
            let matte = try #require(ForegroundMap.contactMatte(profile,right:right))
            for y in 0..<160 {
                var outside = false
                for x in 0..<160 {
                    let p = CGPoint(x:(CGFloat(right ? 159-x : x)+0.5)/160,y:(CGFloat(y)+0.5)/160)
                    if !matte.contains(p) { outside = true }
                    else if outside { Issue.record("Interior hole"); return }
                    if x == 0 || rows.contains(where:{ $0.contains(p) }) {
                        if outside { Issue.record("Missing protected region"); return }
                    }
                }
            }
        }
    }

    @Test func editorialRowProtectsTheLeadAndHoldsItsExit() throws {
        var shots = landscapePlan().shots
        let box = CGRect(x:0.39,y:0.08,width:0.22,height:0.22)
        shots[0] = .init(url:shots[0].url,tags:[],focus:box,pace:1,gridNumber:1,aspect:1.5,
                         actionSubject:"play",nativeSize:CGSize(width:10800,height:7200))
        shots[0].subjects = ["play":box]
        shots[0].faces = []
        shots[0].portraitBounds = []
        let plan = SequenceLabPlan(shots:shots)
        let size = CGSize(width:1600,height:900)
        var row = SequenceLabPlan.Beat(lead:0,panels:[0,1,2],seconds:1,chapter:"")
        row.layout = .strip
        row.matched = [1:CGRect(x:0.21,y:0.5,width:0.15,height:0.2),
                       2:CGRect(x:0.65,y:0.3,width:0.15,height:0.2)]
        let spread = try #require(plan.medallions(row,screen:size,previous:nil))
        #expect(spread.mask == 38 && spread.boxes.count == 3)
        #expect(spread.crops[0]?.contains(box) == true)
        row.spread = spread
        row.pageCrops = spread.crops
        var exit = SequenceLabPlan.Beat(lead:0,panels:[0],seconds:1,chapter:"",overview:true)
        plan.carryLead(&exit,from:row)
        #expect(exit.pageCrops[0] == spread.crops[0])
        shots[0].protectedDetails = [CGRect(x:0,y:0,width:1,height:0.48),
                                    CGRect(x:0,y:0.48,width:1,height:0.48)]
        #expect(SequenceLabPlan(shots:shots).medallions(row,screen:size,previous:nil) == nil)
    }

    @Test func roundStripKeepsTheBaseVisibleBetweenCells() {
        let box = CGRect(x:0.1,y:0.2,width:0.3,height:0.4)
        let spread = SequenceLabPlan.CardSpread(aspect:1.6,boxes:[.zero,box],crops:[:],mask:38,reason:"Film")
        let cell = spread.slots(CGSize(width:1600,height:1000))[1]
        #expect(spread.contains(CGPoint(x:cell.midX,y:cell.midY),in:cell))
        #expect(!spread.contains(CGPoint(x:cell.minX+2,y:cell.minY+2),in:cell))
    }

    @Test func transparentMarginsDoNotBlockANarrowCorner() throws {
        var shots = landscapePlan().shots
        var bits = Data(repeating:0,count:ForegroundMap.plane)
        for y in 0..<160 { for x in 6..<11 { bits[y*20+x] = 255 } }
        shots[1].setForeground(ForegroundMap(bits))
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let plan = SequenceLabPlan(shots:shots)
        let guarded = CGRect(x:0,y:0,width:0.68,height:1)
        let card = try #require(plan.foregroundCard([0,1],theme:"play",main:unit,guards:[guarded],aspect:1.78))
        #expect(card.mask == 37)
        let crop = try #require(card.crops[1])
        #expect(crop.contains(CGRect(x:0.30,y:0,width:0.25,height:1)))
        #expect(card.boxes[1].minX >= guarded.maxX)
    }

    @Test func isolatedForegroundUsesOnlyFreeSpaceOnTheLead() throws {
        var shots = landscapePlan().shots
        var bits = Data(repeating:0,count:ForegroundMap.plane)
        for y in 24..<124 { for x in 5..<14 { bits[y*20+x] = 255 } }
        shots[1].setForeground(ForegroundMap(bits))
        let unit = CGRect(x:0,y:0,width:1,height:1)
        let plan = SequenceLabPlan(shots:shots)
        let clear = CGRect(x:0,y:0,width:0.46,height:1)
        let card = try #require(plan.foregroundCard([0,1],theme:"play",main:unit,guards:[clear],aspect:1.78))
        #expect(card.mask == 37 && card.matte != nil && card.boxes[1].maxX == 1)
        #expect(plan.foregroundCard([0,1],theme:"play",main:unit,guards:[unit],aspect:1.78) == nil)
    }

    @Test func contourCropKeepsLocalMarginWithoutFollowingDistantBands() {
        let target = CGRect(x:0.42,y:0.38,width:0.12,height:0.14)
        let crop = CGRect(x:0.34,y:0.30,width:0.30,height:0.30)
        var shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/sample.jpg"),tags:[],focus:target,pace:1)
        #expect(shot.protect(crop,focus:target) == crop)
        shot.outlines = [[CGRect(x:0.50,y:0.42,width:0.16,height:0.04),
                          CGRect(x:0.51,y:0.88,width:0.38,height:0.04)]]
        let moved = shot.protect(crop,focus:target)
        #expect(moved.contains(target) && moved.maxX > 0.66)
        #expect(moved.size == crop.size)
        #expect(moved.maxY < 0.88)
    }

    @Test func splitUsesFreeCornersOfBothMasks() throws {
        let left = [CGRect(x:0.1,y:0,width:0.42,height:0.8),CGRect(x:0.1,y:0.8,width:0.63,height:0.2)]
        let right = [CGRect(x:0.27,y:0,width:0.63,height:0.2),CGRect(x:0.48,y:0.2,width:0.42,height:0.8)]
        var shots = [left,right].enumerated().map { i,bands in
            SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/samples/\(i).jpg"),tags:[],
                focus:bands[0].union(bands[1]),pace:1,aspect:1.5,nativeSize:CGSize(width:6000,height:4000))
        }
        let beat = SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:1,chapter:"")
        let size = CGSize(width:1600,height:900)
        let previous = SequenceLabPlan(shots:shots).sharedHeight(beat,screen:size)
        shots[0].outlines = [left]
        shots[1].outlines = [right]
        let fit = try #require(SequenceLabPlan(shots:shots).sharedHeight(beat,screen:size))
        #expect((previous?.crops[0]?.height ?? 2) > 1)
        for i in 0...1 {
            let c = try #require(fit.crops[i])
            #expect(c.height == 1)
            let slot = fit.slots(size)[i]
            for b in shots[i].outlines[0] {
                for x in [b.minX+0.0001,b.maxX-0.0001] {
                    for y in [b.minY+0.0001,b.maxY-0.0001] {
                        let p = CGPoint(x:slot.minX+slot.width*(x-c.minX)/c.width,y:slot.height*y)
                        #expect(fit.contains(p,in:slot,index:i))
                    }
                }
            }
        }
    }

    @Test func fullWidthMoveRequiresProtectedVerticalClearance() throws {
        let screen = CGSize(width:1600,height:900)
        let area = CGRect(x:0.2,y:0.25,width:0.5,height:0.45)
        var shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/sample.jpg"),tags:[],focus:area,pace:1,
                                       aspect:1.5,nativeSize:CGSize(width:3600,height:2400))
        let start = CGRect(x:-5.0/54,y:0,width:32.0/27,height:1)
        let page = SequenceLabPlan.Beat(lead:0,panels:[0],seconds:2,chapter:"",overview:true,pageCrops:[0:start])
        var moving = page
        SequenceLabPlan(shots:[shot]).approachWidth(&moving,screen:screen)
        let end = try #require(moving.destination)
        #expect(end.width == 1 && end.contains(area))
        #expect(moving.cameraCrop(from:start,phase:0.5).width < start.width)
        #expect(moving.cameraCrop(from:start,phase:1) == end)
        shot.protectedDetails = [CGRect(x:0.3,y:0.02,width:0.12,height:0.96)]
        var still = page
        SequenceLabPlan(shots:[shot]).approachWidth(&still,screen:screen)
        #expect(still.destination == nil)
    }

    @Test func jointFitKeepsBothPortraitsAtFullHeightAcrossBroadSceneHints() throws {
        let size = CGSize(width:10800,height:7200)
        let group = CGRect(x:0,y:0.18,width:0.8,height:0.82)
        let poses = [CGRect(x:0.41,y:0.19,width:0.30,height:0.45),
                     CGRect(x:0.25,y:0,width:0.5,height:0.75)]
        let targets = [CGRect(x:0.56,y:0,width:0.12,height:0.29), CGRect(x:0.01,y:0.63,width:0.34,height:0.37)]
        let shots = poses.indices.map { j in
            SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/samples/\(j).jpg"),tags:[],focus:j == 0 ? group : targets[j],
                                 pace:1,gridNumber:j+1,faces:[poses[j].insetBy(dx:0.06,dy:0.10)],portraitBounds:[poses[j]],
                                 aspect:1.5,nativeSize:size,protectedDetails:[targets[j]])
        }
        var p = SequenceLabPlan(shots:shots)
        let screen = CGSize(width:6144,height:3456)
        p.screenPixels = screen
        for layout in [SequenceLabPlan.Layout.standard,.arc] {
            var pages = [SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:1,chapter:"",layout:layout)]
            p.finishPages(&pages,map:[:],story:false,detail:.detailed)
            let split = try #require(pages[0].spread)
            #expect(split.layout == .oblique)
            for i in poses.indices {
                let crop = try #require(split.crops[i])
                #expect(crop.height <= 1.09 && crop.contains(poses[i]) && crop.contains(targets[i]))
            }
        }
    }

    @Test func transitionUsesTwoSidesOfASeamWithoutCoveringEitherSubject() throws {
        let plan = landscapePlan(), screen = try #require(plan.screenPixels)
        let beat = SequenceLabPlan.Beat(lead:0,panels:[0,4],seconds:2,chapter:"",cut:.arrival("play"))
        let spread = try #require(plan.spread(for:beat,screen:screen,story:false,previous:nil))
        #expect(spread.layout == .oblique)
        #expect(spread.boxes.allSatisfy { $0.height == 1 && $0.width < 1 })
        for (j,id) in beat.panels.enumerated() {
            let crop = try #require(spread.crops[id])
            let r = spread.boxes[j]
            let rect = CGRect(x:r.minX*screen.width,y:0,width:r.width*screen.width,height:screen.height)
            for box in plan.shots[id].faces + plan.shots[id].targets {
                for x in [box.minX,box.maxX] {
                    for y in [box.minY,box.maxY] {
                        let point = CGPoint(x:rect.minX+(x-crop.minX)/crop.width*rect.width,
                                            y:(y-crop.minY)/crop.height*rect.height)
                        #expect(spread.contains(point,in:rect))
                    }
                }
            }
        }
    }

    @Test func cardsRespectBothPicturesAndUseTheSameHitBoundary() throws {
        let plan = landscapePlan(), screen = try #require(plan.screenPixels)
        let beat = SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:2,chapter:"")
        let page = try #require(plan.spread(for:beat,screen:screen,story:false,previous:nil))
        #expect(page.mask >= 32)
        #expect(page.boxes[1].minX > 0.5)
        #expect(page.crops[1] == CGRect(x:0,y:0,width:1,height:1))
        var pages = [beat]
        plan.finishPages(&pages,map:[:],story:false,detail:.detailed)
        #expect(pages[0].spread == page)
        #expect(pages[0].layout == .framing)
        #expect(pages[0].pageCrops == page.crops)
        let main = try #require(page.crops[0])
        #expect(main.contains(plan.shots[0].faces[0]))
        let angled = SequenceLabPlan.CardSpread(aspect:page.aspect,boxes:page.boxes,crops:page.crops,mask:36,reason:"")
        let rect = CGRect(x:0,y:0,width:40,height:23)
        #expect(angled.contains(CGPoint(x:33,y:4),in:rect))
        #expect(!angled.contains(CGPoint(x:33,y:20),in:rect))
        #expect(page.slots(screen).count == 2)
        var shots = plan.shots
        shots[0].protectedDetails = [CGRect(x:0,y:0,width:1,height:1)]
        let blocked = SequenceLabPlan(shots:shots).spread(for:beat,screen:screen,story:false,previous:nil)
        #expect((blocked?.mask ?? 0) == 0)
    }

    @Test func landscapeSpreadProtectsBothHeadsAndUsesTheRail() throws {
        let plan = landscapePlan(), screen = try #require(plan.screenPixels)
        let original = SequenceLabPlan.Beat(lead:2,panels:[2,1],seconds:0,chapter:"",overview:true,reach:3)
        let spread = plan.composePage(original,screen:screen,allowRail:true,allowSeam:false)
        #expect(spread == plan.composePage(original,screen:screen,allowRail:true,allowSeam:false))
        #expect(Set(spread.panels) == [1,2,3])
        for id in spread.panels {
            let crop = try #require(spread.pageCrops[id])
            #expect(crop.contains(plan.shots[id].faces[0]))
            let target = try #require(plan.shots[id].interaction)
            #expect(crop.contains(target))
            #expect(min(1,1/crop.width)*min(1,1/crop.height) >= 0.88)
        }
        let pair = plan.composePage(original,screen:screen,allowRail:false,allowSeam:false)
        #expect(pair.panels == original.panels)
        let peer = try #require(pair.pageCrops[1])
        #expect(peer.width < 1)
    }

    @Test func pageDoesNotExpandSingleSourceOrAnExplicitCount() throws {
        let plan = landscapePlan(), screen = try #require(plan.screenPixels)
        let original = SequenceLabPlan.Beat(lead:2,panels:[2,~2],seconds:0,chapter:"",inspection:true,reach:1)
        let page = plan.composePage(original,screen:screen,allowRail:true,allowSeam:true)
        #expect(page.panels == original.panels)
        let manual = plan.reel(anchors:0..<5,width:3,limit:2,detail:.study)
        #expect(manual.values.flatMap { $0 }.allSatisfy { $0.pageCrops.isEmpty && $0.panels.count <= 2 })
    }

    @Test func rejectedInsertCanKeepTheContextOnASinglePage() throws {
        let plan = landscapePlan(), screen = try #require(plan.screenPixels)
        let beat = SequenceLabPlan.Beat(lead:2,panels:[2,~2],seconds:0,chapter:"",inspection:true,reach:5)
        let rail = try #require(plan.contactPage(beat,screen:screen))
        #expect(rail.panels.first == 2 && rail.panels.count >= 3)
        #expect(Set(rail.panels).count == rail.panels.count)
        #expect(rail.pageCrops.count == rail.panels.count)
        #expect(!rail.panels.contains(~2))
        let single = try #require(plan.shots[2].wideCrop(in:screen,zoom:plan.zoom))
        #expect(single.width <= 1 && single.height <= 1)
    }
}

extension ContextReplayTests {
    @Test func filmIsOrderedAndRespectsHistory() throws {
        let plan = landscapePlan()
        let beat = try #require(plan.filmPage(2,reach:5))
        #expect(beat.isCollection)
        #expect(beat.panels[0] == 2)
        #expect(Array(beat.panels.suffix(3)) == beat.panels.suffix(3).sorted())
        #expect(beat.pageCrops.count == beat.panels.count)
        #expect(plan.filmPage(2,reach:3) == nil)
        #expect(plan.filmPage(2,reach:5,history:0...2) == nil)
        #expect(beat == plan.filmPage(2,reach:5))
        for id in beat.panels {
            let crop = try #require(beat.pageCrops[id])
            let subject = try #require(plan.shots[id].interaction)
            #expect(crop.insetBy(dx:-0.001,dy:-0.001).contains(subject))
        }
        var split = plan.shots
        split[2].action = "run"
        split[1].action = "rest"
        var limited = SequenceLabPlan(shots:split)
        limited.screenPixels = plan.screenPixels
        #expect(limited.filmPage(2,reach:5) == nil)
    }

    @Test func filmExitHasOneRestAndNoDuplicatePair() throws {
        let plan = landscapePlan()
        let film = try #require(plan.filmPage(2,reach:5))
        let duplicate = try #require(film.matched[2])
        let pair = SequenceLabPlan.Beat(lead:2,panels:[2,~2],seconds:0,chapter:"",overview:true,matched:[~2:duplicate])
        let close = SequenceLabPlan.Beat(lead:2,panels:[2],seconds:0,chapter:"",overview:true)
        var sequence = [film,pair,close]
        plan.finishSeries(&sequence,story:false)
        #expect(sequence.count == 2)
        let last = try #require(sequence.last)
        #expect(last.panels == [2] && last.settled && last.destination == nil)
        var next = [film,SequenceLabPlan.Beat(lead:3,panels:[3,2],seconds:3,chapter:"")]
        let original = next
        plan.finishSeries(&next,story:true)
        #expect(next == original)
    }

    @Test func filmCellsCoverTheCanvasWithoutOverlap() throws {
        let size = CGSize(width:6144,height:3456)
        for layout in [SequenceLabPlan.Layout.filmColumn,.filmPair,.filmSurround] {
            let counts = layout == .filmSurround ? 6...8 : layout == .filmPair ? 4...8 : 5...5
            for count in counts {
                let rects = try #require(layout.slots(Array(0..<count),size:size))
                #expect(rects.count == count)
                #expect(abs(rects.reduce(0) { $0+$1.width*$1.height } - size.width*size.height) < 0.01)
                for (j,r) in rects.enumerated() {
                    #expect(!r.isEmpty && CGRect(origin:.zero,size:size).contains(r.insetBy(dx:0.01,dy:0.01)))
                    #expect(rects.prefix(j).allSatisfy { $0.intersection(r.insetBy(dx:0.01,dy:0.01)).isEmpty })
                }
            }
        }
    }

    @Test func layeredFilmKeepsOrderAndStoryBounds() throws {
        var frames = [SequenceLabPlan.Shot]()
        for i in 0..<11 {
            let box = CGRect(x:0.08+Double(i)*0.07,y:0.35,width:0.14,height:0.18)
            frames.append(.init(url:URL(fileURLWithPath:"/samples/\(i).jpg"),tags:[],focus:box,pace:1,
                                gridNumber:i+1,aspect:1.50,actionSubject:"play",
                                nativeSize:CGSize(width:12000,height:8000),subjects:["play":box]))
        }
        var plan = SequenceLabPlan(shots:frames)
        plan.screenPixels = CGSize(width:6144,height:3456)
        plan.zoom = 2.7
        let page = try #require(plan.filmPage(5,reach:11))
        #expect(page == plan.filmPage(5,reach:11))
        #expect(page.panels.count == 8 && page.sourceSet.count == 8)
        #expect(page.pageCrops.count == 8)
        #expect(Array(page.panels.dropFirst(2)) == page.panels.dropFirst(2).sorted())
        #expect(!page.detailCeilings.isEmpty && page.detailCeilings.count < 8)
        let story = try #require(plan.filmPage(8,reach:8,history:1...8))
        #expect(story.panels.allSatisfy { (1...8).contains($0) })
    }
}

extension ContextReplayTests {
    @Test func companionNeedsRepeatedSpatialEvidenceWithinReach() throws {
        var shots = landscapePlan().shots
        for id in shots.indices {
            let focus = try #require(shots[id].interaction)
            shots[id].subjects["background"] = CGRect(x:0,y:0,width:0.08,height:0.08)
            shots[id].attention["background"] = 50
            if id == 0 || id == 4 {
                shots[id].subjects["ball"] = focus.insetBy(dx:0.05,dy:0.05)
            }
        }
        let plan = SequenceLabPlan(shots:shots)
        let narrow = try #require(plan.theme(at:2,reach:3))
        let broad = try #require(plan.theme(at:2,reach:5))
        #expect(narrow.subject == "play" && narrow.companion == nil)
        #expect(broad.subject == "play" && broad.companion == "ball")
        #expect(plan.theme(at:2,reach:5,history:0...2)?.companion == nil)
        let source = SequenceLabPlan.Beat(lead:2,panels:[2,1],seconds:2,chapter:"",inspection:true)
        var edit = [source]
        plan.develop(&edit,theme:broad,detail:.study)
        #expect(edit.count == 1 && edit[0].panels == source.panels && edit[0].companion == "ball")
    }
}

extension ContextReplayTests {
    @Test func spotlightNeedsReadablePixelsAndCanLeaveTheGroup() throws {
        var shot = landscapePlan().shots[0]
        let face = CGRect(x:0.35,y:0.27,width:0.22,height:0.24)
        shot.faces = [face]
        shot.portraitBounds = [face]
        shot.subjects = [SubjectKind.face.rawValue:face,SequenceLabPlan.portraitKey:face.union(CGRect(x:0.25,y:0.6,width:0.4,height:0.2))]
        shot.actionSubject = nil
        func feature(_ pixel:[UInt8], width:CGFloat = 12000) -> SequenceLabPlan.Beat? {
            shot.nativeSize = CGSize(width:width,height:width/1.5)
            shot.setQuality(CropQuality(data:Data(Array(repeating:pixel,count:144).flatMap { $0 })))
            var plan = SequenceLabPlan(shots:[shot])
            plan.screenPixels = CGSize(width:6144,height:3456)
            return plan.spotlight([0],excluding:[])
        }
        let clear:[UInt8] = [135,42,99]
        #expect(feature(clear)?.matched[~0] == face)
        #expect(feature([12,42,99]) == nil)
        #expect(feature([135,42,8]) == nil)
        #expect(feature(clear,width:1800) == nil)
    }

    @Test func filmRejectsReturningToFirstCropEvenAfterADifferentView() {
        var frames = landscapePlan().shots
        let box = CGRect(x:0.2,y:0.3,width:0.15,height:0.12)
        let crop = CGRect(x:0.1,y:0.15,width:0.45,height:0.45)
        let ids = [0,1,2]
        let page = SequenceLabPlan.Beat(lead:0,panels:ids,seconds:0,chapter:"",
            matched:[0:box,1:box.offsetBy(dx:0.4,dy:0)],pageCrops:[0:crop,1:crop.offsetBy(dx:0.4,dy:0)])
        #expect(landscapePlan().repeatsFilmView(2,target:box,crop:crop,in:page,against:ids[..<2]))
        let pixels = Data((0..<144).flatMap { [UInt8(($0%12)*18),45,80] })
        for i in [0,2] { frames[i].setQuality(CropQuality(data:pixels)) }
        let plan = SequenceLabPlan(shots:frames)
        #expect(plan.repeatsFilmView(2,target:box.offsetBy(dx:0.15,dy:0),crop:crop,in:page,against:ids[..<2]))
        #expect(!plan.repeatsFilmView(2,target:box,crop:crop.insetBy(dx:0.12,dy:0.12),in:page,against:ids[..<2]))
    }
}

extension ContextReplayTests {
    @Test func texturedBackgroundDoesNotDisqualifyReadableDetail() throws {
        var bytes = [UInt8]()
        for y in 0..<12 {
            for x in 0..<12 {
                let inside = (3...8).contains(x) && (3...8).contains(y)
                bytes += [125,34,inside ? 65 : 125]
            }
        }
        let map = try #require(CropQuality(data:Data(bytes)))
        let box = CGRect(x:0.43,y:0.42,width:0.14,height:0.16)
        #expect(!SequenceLabPlan.readable(box,on:map))
        #expect(SequenceLabPlan.readable(box,on:map,local:true))
        var shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/samples/0.jpg"),tags:[],focus:box,pace:1,
                                        gridNumber:1,aspect:1.5,actionSubject:"play",nativeSize:CGSize(width:10800,height:7200),
                                        subjects:["play":box],featureKeys:["play"])
        shot.setQuality(map)
        var plan = SequenceLabPlan(shots:[shot,landscapePlan().shots[1]])
        plan.screenPixels = CGSize(width:6144,height:3456)
        let beat = SequenceLabPlan.Beat(lead:0,panels:[0,~0,1],seconds:3,chapter:"",choices:[0:0,1:0],
                                        leadShare:0.55,inspection:true)
        var steps = [beat]
        plan.promoteDetail(&steps,avoiding:box)
        #expect(steps == [beat])
        plan.promoteDetail(&steps,avoiding:nil)
        #expect(steps[0].matched[~0] == box)
        #expect(steps[0].panels == beat.panels)
        let cap = try #require(steps[0].detailCeilings[~0])
        #expect(cap > plan.zoom)
        #expect(cap * (6144*(1-steps[0].leadShare)) <= 8192.01)
    }
}

extension ContextReplayTests {
    @Test func editorWeightsVisibleAreaAndRespectsChapterBoundary() throws {
        let ball = CGRect(x:0.1,y:0.2,width:0.20,height:0.24)
        let kite = ball.offsetBy(dx:0.50,dy:0.18)
        var shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/example.jpg"),tags:[],focus:ball,pace:1,
                                       gridNumber:1,aspect:1.5,nativeSize:CGSize(width:12000,height:8000),
                                       subjects:["ball":ball,"kite":kite])
        shot.setQuality(CropQuality(data:Data(Array(repeating:[UInt8(120),40,85],count:144).flatMap { $0 })))
        var plan = SequenceLabPlan(shots:[shot])
        plan.screenPixels = CGSize(width:6144,height:3456)
        func page(_ chapter:String) -> SequenceLabPlan.Beat {
            .init(lead:0,panels:[0,~0],seconds:4,chapter:chapter,leadShare:0.5,inspection:true,matched:[~0:ball])
        }
        let view = plan.exposure(page("A"),story:true)
        #expect(view.seconds["ball"] == 2)
        var edit = [page("A"),page("A"),page("B")]
        let baseline = edit
        plan.editExposure(&edit,story:true,detail:.study)
        #expect(edit[1].matched[~0] == kite)
        #expect(edit[2] == baseline[2])
        var again = baseline
        plan.editExposure(&again,story:true,detail:.study)
        #expect(again == edit)
        plan.mix = .profile
        var control = baseline
        plan.editExposure(&control,story:true,detail:.study)
        #expect(control == baseline)
        #expect(plan.readingTime(control[0],story:true,hold:.long) > plan.readingTime(control[0],story:true))
    }

    @Test func editorPreferencesRoundTrip() throws {
        let key = "test.editor."+UUID().uuidString
        let store = try #require(UserDefaults(suiteName:key))
        defer { store.removePersistentDomain(forName:key) }
        var settings = ContextSettings()
        settings.coverage = .dense
        settings.closeRate = .more
        settings.nativeRate = .rare
        settings.mix = .explore
        settings.accent = .action
        settings.hold = .long
        settings.save(to:store)
        #expect(ContextSettings.load(from:store) == settings)
    }
}

extension ContextReplayTests {
    @Test func editorReleasesMirroredBridgeWithoutDroppingAnchor() {
        let plan = landscapePlan()
        let opening = SequenceLabPlan.Beat(lead:1,panels:[1,0],seconds:0,chapter:"")
        let exit = SequenceLabPlan.Beat(lead:1,panels:[1,2],seconds:0,chapter:"")
        let entry = SequenceLabPlan.Beat(lead:2,panels:[2,1],seconds:0,chapter:"")
        var beats = [opening,exit,entry]
        plan.editExposure(&beats,story:false,detail:.study)
        #expect(beats[1].panels == [1] && beats[1].settled)
        #expect(beats[0] == opening && beats[2] == entry)
        var preview = exit
        preview.cut = .preview("event")
        var authored = [opening,preview,entry]
        plan.editExposure(&authored,story:false,detail:.study)
        #expect(authored == [opening,preview,entry])
    }
}

extension ContextReplayTests {
    @Test func nativeAccentKeepsSubjectAndReadingOrder() throws {
        let box = CGRect(x:0.46,y:0.44,width:0.105,height:0.14)
        var shot = SequenceLabPlan.Shot(url:URL(fileURLWithPath:"/sample.jpg"),tags:[],focus:box,pace:1,
            gridNumber:1,aspect:1.4,actionSubject:"ball",nativeSize:CGSize(width:14000,height:10000),
            subjects:["ball":box],featureKeys:["ball"])
        let screen = CGSize(width:6144,height:3456)
        let beat = SequenceLabPlan.Beat(lead:0,panels:[0,~0],seconds:3,chapter:"",leadShare:0.52,
                                        inspection:true,overview:true,matched:[~0:box])
        let original = Array(repeating:beat,count:5)
        var steps = original
        var missing = SequenceLabPlan(shots:[shot])
        missing.screenPixels = screen
        missing.nativeAccents(&steps,story:false,detail:.study)
        #expect(steps == original)
        let clear = Data(Array(repeating:[UInt8(130),48,90],count:144).flatMap{$0})
        shot.setQuality(CropQuality(data:clear))
        var plan = SequenceLabPlan(shots:[shot])
        plan.screenPixels = screen
        plan.nativeAccents(&steps,story:false,detail:.balanced)
        #expect(steps == original)
        plan.nativeAccents(&steps,story:false,detail:.study)
        #expect(steps.map(\.panels) == original.map(\.panels))
        #expect(steps.compactMap(\.nativeCell) == [1])
        let crop = try #require(steps[0].pageCrops[~0])
        let cell = SequenceLab.slots(count:2,size:screen,share:0.52,fraction:1,nested:false,columns:false)[1]
        #expect(abs(crop.width*14000-cell.width) < 0.01)
        #expect(abs(crop.height*10000-cell.height) < 0.01)
        #expect(crop.contains(box.insetBy(dx:-0.007,dy:-0.01)))
        var replay = original
        plan.nativeAccents(&replay,story:false,detail:.study)
        #expect(steps == replay)
        plan.nativeRate = .off
        replay = original
        plan.nativeAccents(&replay,story:false,detail:.study)
        #expect(replay == original)
        plan.nativeRate = .normal
        plan.mix = .profile
        replay = original
        plan.nativeAccents(&replay,story:false,detail:.study)
        #expect(replay == original)
        plan.mix = .balanced
        shot.setQuality(CropQuality(data:Data(repeating:1,count:clear.count)))
        plan = SequenceLabPlan(shots:[shot])
        plan.screenPixels = screen
        plan.nativeAccents(&replay,story:false,detail:.study)
        #expect(replay == original)
        shot.setQuality(CropQuality(data:clear))
        plan = SequenceLabPlan(shots:[shot])
        plan.screenPixels = screen
        var chapter = Array(repeating:beat,count:25)
        plan.nativeAccents(&chapter,story:true,detail:.detailed)
        #expect(chapter.indices.filter { chapter[$0].nativeCell != nil } == [0,12,24])
    }
}

extension ContextReplayTests {
    @Test func screenShapedOutlierKeepsItsEdges() throws {
        var frames = landscapePlan().shots
        frames[3].nativeSize = CGSize(width:3840,height:2161)
        frames[3].aspect = 3840.0/2161
        var plan = SequenceLabPlan(shots:frames)
        plan.screenPixels = CGSize(width:6144,height:3456)
        #expect(plan.fullPage(3))
        #expect(!plan.fullPage(2))
        frames[2].standalone = true
        var protected = SequenceLabPlan(shots:frames)
        protected.screenPixels = plan.screenPixels
        #expect(protected.fullPage(2))
        let reel = plan.reel(anchors:0..<5,width:0,limit:0,detail:.study)
        let steps = try #require(reel[3])
        #expect(steps.map(\.panels) == [[3]])
        #expect(steps.first?.pageCrops[3] == CGRect(x:0,y:0,width:1,height:1))
        #expect(!plan.window(2,size:5,limit:0).panels.contains(3))
        #expect(plan.window(2,size:5,limit:5).panels.contains(3))
        let story = plan.timeline(stages:[],limit:0,detail:.study,replayWidth:nil)
        #expect(story.filter{$0.lead == 3}.map(\.panels) == [[3]])
    }

    @Test func wideOverviewCanShareAColumn() throws {
        let plan = landscapePlan(), screen = try #require(plan.screenPixels)
        let source = SequenceLabPlan.Beat(lead:2,panels:[2,1,3],seconds:3,chapter:"",leadShare:0.48,inspection:true)
        let page = try #require(plan.quadrant(source,screen:screen))
        #expect(page.sourceSet == source.sourceSet)
        let cells = try #require(page.layout.slots(page.panels,size:screen))
        #expect(cells[0].size == CGSize(width:3072,height:1728))
        #expect(cells[1].height == screen.height)
        #expect(cells[0].intersection(cells[2]).isEmpty)
        #expect(page.pageCrops.count == 3)
    }
}

extension ContextReplayTests {
    @Test func circleAlwaysOverlaysRealPixels() throws {
        var shot = landscapePlan().shots[2]
        let screen = CGSize(width:1600,height:900)
        let crop = CGRect(x:-1,y:0,width:3,height:1)
        let photo = CGRect(x:1600.0/3,y:0,width:1600.0/3,height:900)
        for right in [false,true] {
            let box = try #require(shot.lensFrame(crop:crop,screen:screen,preferRight:right))
            #expect(photo.contains(box))
            #expect(box.width == box.height)
            #expect((box.midX > photo.midX) == right)
        }
        shot.faces = [CGRect(x:0,y:0,width:1,height:1)]
        #expect(shot.lensFrame(crop:crop,screen:screen,preferRight:false) == nil)
    }
}

extension ContextReplayTests {
    @Test func forecastCrossesShortPassagesInBothDirections() {
        let frames = (0..<5).map { SequenceLabPlan.Beat(lead:$0,panels:[$0],seconds:2,chapter:"") }
        let scripts = Dictionary(grouping:frames,by: \.lead)
        for delta in [-1,1] {
            let lead = 2-delta
            let next = SequenceLabPlan.upcoming([frames[lead]],at:0,direction:delta,count:3,scripts:scripts)
            #expect(next.map(\.lead) == [2,2+delta,2+2*delta])
            #expect(SequenceLabPlan.upcoming([frames[lead]],at:0,direction:delta,count:3,scripts:[:]).isEmpty)
        }
    }

    @Test func sceneEditKeepsRequiredAnglesAndIsReplayable() {
        let plan = landscapePlan()
        let original = plan.shots.indices.map { i in
            SequenceLabPlan.Beat(lead:i,panels:[i,~i],seconds:2,chapter:"A",choices:[i:0],inspection:true)
        }
        var first = original, replay = original
        plan.directScenes(&first,story:true,detail:.study)
        plan.directScenes(&replay,story:true,detail:.study)
        #expect(first == replay)
        #expect(first.map(\.panels) == original.map(\.panels))
        #expect(first.map(\.choices) == original.map(\.choices))
        #expect(first.first?.sceneRole == .establish)
        #expect(first.last?.sceneRole == .release)
        #expect(first.filter { $0.sceneRole == .accent }.count == 1)
        var locked = plan
        locked.mix = .profile
        var unedited = original
        locked.directScenes(&unedited,story:true,detail:.study)
        #expect(unedited == original)
    }

    @Test func printMatchesOnlyComparableCrops() {
        var shot = landscapePlan().shots[0]
        let crop = CGRect(x:0.2,y:0.2,width:0.3,height:0.3)
        shot.setQuality(CropQuality(data:Data(repeating:110,count:432)))
        let first = SequenceLabPlan.ViewPrint(2,shot:shot,crop:crop,theme:"cat")
        #expect(first.repeats(.init(3,shot:shot,crop:crop,theme:"cat")))
        #expect(!first.repeats(.init(3,shot:shot,crop:crop,theme:"dog")))
        #expect(!first.repeats(.init(3,shot:shot,crop:crop.insetBy(dx:-0.1,dy:-0.1),theme:"cat")))
        shot.setQuality(CropQuality(data:Data(repeating:170,count:432)))
        #expect(!first.repeats(.init(3,shot:shot,crop:crop,theme:"cat")))
    }
}

extension ContextReplayTests {
    @Test func collapseOnlyIdenticalStaticViews() {
        let plan = landscapePlan()
        let a = SequenceLabPlan.Beat(lead:1,panels:[1],seconds:2,chapter:"A",overview:true)
        var moving = a
        moving.destination = CGRect(x:0.1,y:0.1,width:0.5,height:0.5)
        var steps = [a,a,moving]
        plan.directScenes(&steps,story:true,detail:.study)
        #expect(steps.count == 2)
        #expect(steps.last?.destination == moving.destination)
        var crop = a
        crop.pageCrops[1] = moving.destination
        #expect(!crop.sameView(as:a))
    }
}

extension ContextReplayTests {
    @Test func changingOnlySeparatorAndLeadDoesNotEarnAnotherStop() {
        let plan = landscapePlan()
        let solo = SequenceLabPlan.Beat(lead:0,panels:[0],seconds:2,chapter:"")
        var exit = SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:2,chapter:"")
        exit.layout = .diagonal
        let entry = SequenceLabPlan.Beat(lead:1,panels:[1,0],seconds:2,chapter:"")
        var script = [0:[solo,exit],1:[entry]]
        plan.joinWindows(&script)
        #expect(script[0] == [solo])
        #expect(script[1] == [entry])
        exit.pageCrops[1] = CGRect(x:0.1,y:0.2,width:0.45,height:0.44)
        #expect(!exit.echoes(entry))
    }

    @Test func landscapePreviewRetainsItsCueAndSelectedSubject() throws {
        var plan = landscapePlan()
        plan.zoom = 4
        let target = try #require(plan.shots[1].interaction)
        var page = SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:2,chapter:"",leadShare:0.73,cut:.preview("play"))
        page.matched[1] = target
        let screen = CGSize(width:3840,height:2160)
        plan.rebalance(&page,screen:screen,story:false)
        #expect(page.cut == .preview("play"))
        #expect(page.panels == [0,1])
        let spread = try #require(page.spread)
        #expect(spread.crops[1]?.contains(target) == true)
        #expect(spread.boxes[0].width >= 0.60)
        var series = SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:2,chapter:"",cut:.series("play"))
        plan.rebalance(&series,screen:screen,story:false)
        #expect(series.spread == nil)
    }

    @Test func broadSubjectsCanShareTwoFullWidthRows() throws {
        var shots = landscapePlan().shots
        let band = CGRect(x:0.03,y:0.23,width:0.94,height:0.32)
        for i in 0...1 { shots[i].portraitBounds = [band] }
        var plan = SequenceLabPlan(shots:shots)
        plan.zoom = 4
        var page = SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:2,chapter:"")
        plan.rebalance(&page,screen:CGSize(width:3840,height:2160),story:false)
        let spread = try #require(page.spread)
        for i in 0...1 {
            #expect(spread.boxes[i].width == 1)
            let crop = try #require(spread.crops[i])
            #expect(crop.contains(band))
            #expect(crop.width < 1.15)
        }
    }

    @Test func balancedColumnsFillAFormerlyEmptyLead() throws {
        var shots = landscapePlan().shots
        var bits = Data(repeating:0,count:ForegroundMap.plane)
        for y in 38..<100 { for x in 5..<10 { bits[y*20+x] = 255 } }
        shots[0].setForeground(ForegroundMap(bits))
        let plan = SequenceLabPlan(shots:shots)
        var page = SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:2,chapter:"")
        page.pageCrops[0] = CGRect(x:0,y:-0.25,width:1,height:1.5)
        plan.rebalance(&page,screen:CGSize(width:3840,height:2160),story:false)
        let spread = try #require(page.spread)
        for i in 0...1 {
            let crop = try #require(spread.crops[i])
            #expect(crop.height <= 1.01)
            #expect(crop.contains(shots[i].faces[0]))
            let target = try #require(shots[i].interaction)
            #expect(crop.contains(target))
        }
    }

    @Test func contextualPortraitStaysInsideThePhotoAndInThePast() throws {
        var shots = landscapePlan().shots
        shots[1].silhouette = [CGRect(x:0.28,y:0.2,width:0.4,height:0.6)]
        var plan = SequenceLabPlan(shots:shots)
        plan.zoom = 5
        for i in 1...5 { plan.events[i] = .init(scene:0,role:"Development",score:0) }
        var lead = SequenceLabPlan.Beat(lead:1,panels:[1],seconds:2,chapter:"",overview:true)
        lead.intent = .focus
        let screen = CGSize(width:3840,height:2160)
        let page = try #require(plan.portraitInset(lead,screen:screen,story:true))
        #expect(page.panels == [1,0])
        let box = try #require(page.lensBox)
        #expect(CGRect(x:0,y:0,width:1,height:1).contains(box))
        #expect(abs(box.width*screen.width-box.height*screen.height) < 0.001)
        var pair = lead
        pair.panels = [1,0]
        pair.matched[0] = page.matched[0]
        #expect(plan.portraitInset(pair,screen:screen,story:true)?.panels == [1,0])
        pair.matched[0] = CGRect(x:0,y:0,width:0.01,height:0.01)
        #expect(plan.portraitInset(pair,screen:screen,story:true) == nil)
        plan.events[1] = .init(scene:1,role:"Development",score:0)
        #expect(plan.portraitInset(lead,screen:screen,story:true) == nil)
    }
}

extension ContextReplayTests {
    @Test func legacyContextHasNoCoverageOverride() throws {
        let data = try JSONEncoder().encode(ContextSettings())
        #expect(try JSONDecoder().decode(ContextSettings.self,from:data).coverage == nil)
    }

    @Test func collapseWeakInsertBeforeCountingStops() {
        let plan = landscapePlan()
        let screen = CGSize(width:6144,height:3456)
        var page = SequenceLabPlan.Beat(lead:0,panels:[0,~0],seconds:1,chapter:"")
        page.leadShare = 0.54
        page.inspection = true
        page.soloFallback = CGRect(x:-0.08,y:0.03,width:1.15,height:0.97)
        page.pageCrops = [0:CGRect(x:0.29,y:-0.05,width:0.70,height:1.1),
                          ~0:CGRect(x:0.30,y:0.05,width:0.52,height:0.95)]
        let fallback = plan.projectedStop(page,screen:screen)
        #expect(fallback.panels == [0])
        var first = fallback
        first.leadShare = 0.67
        #expect(first.nearRepeat(of:fallback))
        page.pageCrops[~0] = CGRect(x:0.30,y:0.05,width:0.23,height:0.42)
        #expect(plan.projectedStop(page,screen:screen).panels.count == 2)
    }

    @Test func rimPrefersSmoothSilhouettes() {
        let rows = (0..<12).map { CGRect(x:Double($0)*0.01,y:Double($0)/32,width:0.3,height:1.0/32) }
        let torn = rows.enumerated().map { $0.element.offsetBy(dx:$0.offset.isMultiple(of:2) ? 0.4 : 0,dy:0) }
        #expect(ForegroundMap.rimLoss(rows) < ForegroundMap.rimLoss(torn))
    }

    @Test func fillSearchKeepsBothSubjects() throws {
        var plan = landscapePlan()
        plan.coverage = .dense
        var page = SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:1,chapter:"")
        page.cameraTarget = plan.shots[0].focus
        page.destination = CGRect(x:0.1,y:0.2,width:0.5,height:0.6)
        page.pageCrops = [0:CGRect(x:0,y:-0.13,width:1,height:1.26),
                          1:CGRect(x:0,y:-0.78,width:1,height:2.56)]
        plan.rebalance(&page,screen:CGSize(width:3840,height:2160),story:false)
        let spread = try #require(page.spread)
        if let end = page.destination {
            let main = try #require(page.pageCrops[0])
            #expect(main.contains(end) && main.width >= end.width*1.35)
        }
        for id in page.panels {
            let crop = try #require(spread.crops[id])
            let target = try #require(plan.shots[id].pageSubject)
            #expect(crop.contains(target))
            #expect(max(crop.width,crop.height) < 1.06)
        }
    }
}

extension ContextReplayTests {
    @Test func sparseComparisonNeedsAnotherAppearance() {
        var plan = landscapePlan()
        let screen = CGSize(width:3840,height:2160)
        var pair = SequenceLabPlan.Beat(lead:0,panels:[0,1],seconds:1,chapter:"",overview:true)
        pair.pageCrops = [0:CGRect(x:0,y:-0.13,width:1,height:1.26),
                          1:CGRect(x:0,y:-0.78,width:1,height:2.56)]
        let series = SequenceLabPlan.Beat(lead:0,panels:[0,1,2],seconds:1,chapter:"")
        plan.releaseSparsePair(&pair,nearby:[series],screen:screen)
        #expect(pair.panels == [0,1])
        plan.coverage = .balanced
        plan.releaseSparsePair(&pair,nearby:[],screen:screen)
        #expect(pair.panels == [0,1])
        plan.releaseSparsePair(&pair,nearby:[series],screen:screen)
        #expect(pair.panels == [0])
        #expect(pair.settled && pair.pageCrops[0] != nil)
    }
}

extension ContextReplayTests {
    @Test func broadContextCanYieldToAnIntactSubject() throws {
        var shot = landscapePlan().shots[0]
        shot.standalone = true
        shot.aspect = 4/3
        shot.protectedBand = CGRect(x:0.2,y:0.05,width:0.56,height:0.88)
        let size = CGSize(width:6144,height:3456)
        let wide = try #require(shot.standaloneCrop(in:size,zoom:2))
        #expect(wide.width == 1 && abs(wide.height-0.75) < 0.001)
        #expect(shot.faces.allSatisfy(wide.contains))
        let cell = CGSize(width:size.width*0.65,height:size.height)
        let column = try #require(shot.standaloneCrop(in:cell,zoom:2))
        #expect(column.height == 1 && column.width < 0.88)
        shot.faces.append(CGRect(x:0.5,y:0.89,width:0.2,height:0.1))
        #expect(shot.standaloneCrop(in:size,zoom:2) == nil)
    }

    @Test func weakRailUsesActualCardSizes() throws {
        let plan = landscapePlan()
        let screen = CGSize(width:6144,height:3456)
        var page = SequenceLabPlan.Beat(lead:0,panels:[0,~0],seconds:1,chapter:"")
        page.layout = .rail
        page.leadShare = 0.5
        page.inspection = true
        page.pageCrops = [0:CGRect(x:0.04,y:-0.04,width:0.78,height:1.08),
                          ~0:CGRect(x:0.38,y:0.13,width:0.42,height:0.87)]
        page.spread = .init(aspect:16/9,boxes:[CGRect(x:0,y:0,width:0.6,height:1),
                                           CGRect(x:0.6,y:0,width:0.4,height:1)],
                            crops:page.pageCrops,mask:0,reason:"Comparison")
        let stop = plan.projectedStop(page,screen:screen)
        #expect(stop.panels == [0] && stop.spread == nil && stop.layout == .standard)
    }
}
