import AppKit
import LoupeCore
import LoupeRender

/// The viewer owns a single metadata task across changes of presentation.
/// No image or texture is held here. The dictionary supports bounded
/// Window slices and constant-time lookups from Single.
@MainActor final class ViewerEventIndex {
    struct Snapshot: Sendable {
        let plan: SequenceLabPlan
        let offsets: [Int:Int]
        func slice(_ range:Range<Int>) -> SequenceLabPlan {
            let local = range.compactMap { offsets[$0+1].map { plan.shots[$0] } }
            return SequenceLabPlan(shots:local,events:plan.events)
        }
        func shot(_ number:Int) -> SequenceLabPlan.Shot? { offsets[number].map { plan.shots[$0] } }

        @concurrent func window(_ range:Range<Int>,store:ThumbnailStore) async throws -> SequenceLabPlan {
            try await hydrate(slice(range).shots,store:store)
        }

        @concurrent private func hydrate(_ input:[SequenceLabPlan.Shot],store:ThumbnailStore) async throws -> SequenceLabPlan {
            var local = input
            for start in stride(from:0,to:input.count,by:SubjectIndex.batchSize) {
                try Task.checkCancellation()
                let batch = input[start...].prefix(SubjectIndex.batchSize)
                let masks = await store.foregroundMaps(batch.compactMap { $0.maskFingerprint == nil ? nil : $0.url })
                let quality = await store.qualityMaps(batch.compactMap { $0.qualityFingerprint == nil ? nil : $0.url })
                for i in batch.indices {
                    try Task.checkCancellation()
                    let shot = input[i]
                    local[i].stored = shot.restored(masks[shot.url],quality[shot.url])
                }
            }
            return SequenceLabPlan(shots:local,events:plan.events)
        }

        @concurrent func story(store:ThumbnailStore) async throws -> SequenceLabPlan {
            try Task.checkCancellation()
            if plan.shots.count <= StoryDetails.capacity { return try await hydrate(plan.shots,store:store) }
            guard plan.shots.contains(where:{ $0.maskFingerprint != nil || $0.qualityFingerprint != nil }),
                  let catalog = await store.storyCatalog() else { return plan }
            let cache = StoryDetails(read:catalog.read)
            var local = plan.shots
            for i in local.indices {
                try Task.checkCancellation()
                local[i].storyDetails = cache
            }
            return SequenceLabPlan(shots:local,events:plan.events)
        }
    }
    private struct Key: Equatable {
        let listing: UUID
        let maximum: Double
        let intensity: Double
        let emphasis: CompositionOptions.Emphasis
        let profile: DetectorSetup.Mode?
        let context: Bool
    }
    private var key: Key?
    private var task: Task<Snapshot?,Never>?
    private(set) var snapshot: Snapshot?
    var listingID: UUID? { key?.listing }
    private(set) var builds = 0

    struct SinglePage {
        var range:Range<Int>?
        private(set) var shots = [Int:SequenceLabPlan.Shot]()
        private var awaiting:URL?

        // A distant jump may arrive before its raster batch. Keep showing
        // the photo, but do not commit the first crop with partial evidence.
        mutating func deferComposition(_ summary:SequenceLabPlan.Shot) -> Bool {
            guard range?.contains(summary.gridNumber-1) == true, shots[summary.gridNumber] == nil,
                  summary.maskFingerprint != nil || summary.qualityFingerprint != nil else { return false }
            awaiting = summary.url
            return true
        }

        mutating func publish(_ local:[SequenceLabPlan.Shot]) -> URL? {
            shots = Dictionary(uniqueKeysWithValues:local.map { ($0.gridNumber,$0) })
            defer { awaiting = nil }
            return awaiting
        }
    }

    private var focusTask:Task<Void,Never>?
    private var single = SinglePage()

    func shot(_ number:Int) -> SequenceLabPlan.Shot? { single.shots[number] ?? snapshot?.shot(number) }

    func deferComposition(_ list:Playlist) -> Bool {
        guard listingID == list.listingID, let summary = snapshot?.shot(list.index+1),
              summary.url == list.current else { return false }
        return single.deferComposition(summary)
    }

    func focus(_ list:Playlist,viewer:ViewerView) {
        guard let snapshot, listingID == list.listingID else { return }
        let range = SequenceLabPlan.WindowSchedule(index:list.index,count:list.files.count,width:0).metadata
        guard single.range != range else { return }
        focusTask?.cancel()
        single.range = range
        let store = viewer.session.thumbnails
        let priority:TaskPriority = single.shots[list.index+1] == nil ? .userInitiated : .utility
        focusTask = Task(priority:priority) { [weak self,weak viewer] in
            guard let local = try? await snapshot.window(range,store:store),
                  !Task.isCancelled,let self else { return }
            let awaiting = single.publish(local.shots)
            guard let viewer, !viewer.contextSettings.usesSequence else { return }
            if viewer.subjectOverlayView.isOn { viewer.refreshSubjectPreview() }
            else if let awaiting, viewer.session.playlist?.current == awaiting,
                    viewer.session.entry?.url == awaiting { viewer.sessionDidChange() }
        }
    }

    var native = [URL:[(CGRect,NativeDetail.Reading)]]()
    private var singleFrozen = [URL:[(CGRect,NativeDetail.Reading)]]()
    private var nextProbe:Task<Void,Never>?
    private var lastProbe:URL?

    // Only an explicit guard edit may adopt a later measurement for this stop.
    func refreshSingleQuality(_ url:URL) -> [(CGRect,NativeDetail.Reading)] {
        if let latest = native[url] { singleFrozen[url] = latest }
        return singleFrozen[url] ?? []
    }

    func singleQuality(_ list:Playlist,cache:ImageCache<MetalPyramidLoader>) -> [(CGRect,NativeDetail.Reading)] {
        guard list.listingID == listingID, let snapshot else { return [] }
        let url = list.current
        if singleFrozen[url] == nil { singleFrozen[url] = native[url] ?? [] }
        if lastProbe != url {
            lastProbe = url
            nextProbe?.cancel()
            let candidates = [list.index+1,list.index-1,list.index].compactMap { i -> SequenceLabPlan.Shot? in
                guard let shot = snapshot.shot(i+1), !shot.lenses.isEmpty, native[shot.url] == nil,
                      i == list.index || singleFrozen[shot.url] == nil else { return nil }
                return shot
            }
            nextProbe = Task(priority:.utility) { [weak self] in
                for shot in candidates {
                    guard !Task.isCancelled, let size = shot.nativeSize, let entry = await cache.entry(shot.url),
                          entry.sourceStamp == list.stamps[shot.url], !entry.pyramidIsSeeded,
                          entry.info?.orientation == .up, let image = entry.pyramid, image.finestResidentLevel == 0 else { continue }
                    let targets = shot.probeTargets
                    if let losses = await NativeDetail.shared.losses(image,native:size,targets:targets), !Task.isCancelled {
                        self?.native[shot.url] = Array(zip(targets,losses))
                    }
                }
            }
        }
        return singleFrozen[url] ?? []
    }

    // Keep the published snapshot until a new planning pass. A notification
    // must never change the composition under the pointer.
    private var preparedURL:URL?
    func needsPreparation(_ list:Playlist) -> Bool {
        listingID != list.listingID || (analysisChanged && preparedURL != list.current)
    }
    private var analysisChanged = false
    func markAnalysisChanged(at url:URL) {
        preparedURL = url
        analysisChanged = true
    }

    func reset() {
        focusTask?.cancel()
        focusTask = nil
        single = SinglePage()
        analysisChanged = false
        preparedURL = nil
        nextProbe?.cancel()
        lastProbe = nil
        singleFrozen.removeAll()
        native.removeAll()
        task?.cancel()
        task = nil
        snapshot = nil
        key = nil
    }

    @discardableResult
    func prepare(_ list:Playlist, viewer:ViewerView) -> Task<Snapshot?,Never> {
        let session = viewer.session
        let camera = viewer.cinematicConfiguration
        var rules = session.zoomRules(list.current)
        let context = viewer.montageOptions.context
        rules.composition.sceneContext = rules.composition.sceneContext && context
        let next = Key(listing:list.listingID,maximum:camera.maximumFitScale,intensity:camera.intensity,
                       emphasis:camera.emphasis,profile:rules.detector,context:context)
        if let task, key == next, !analysisChanged { return task }
        reset()
        key = next
        builds += 1
        let viewport = session.transform.viewSize
        let store = session.thumbnails
        let setup = rules.detector == nil ? nil : Settings.shared.config.detectorSetup
        let registration = session.catalogRegistration
        let build = Task(priority:.utility) { @concurrent [weak self, weak viewer, rules] () -> Snapshot? in
            guard await registration?.wait() != false else { return nil }
            guard !Task.isCancelled, var plan = try? await SequenceLabPlan.index(list,range:list.files.indices,store:store,rules:rules,
                setup:setup,maximum:camera.maximumFitScale,intensity:camera.intensity,
                viewport:viewport.width > 0 && viewport.height > 0 ? viewport : CGSize(width:1600,height:900),compact:true),
                !Task.isCancelled else { return nil }
            plan.events = plan.eventMap()
            var offsets = [Int:Int]()
            for i in plan.shots.indices {
                if Task.isCancelled { return nil }
                offsets[plan.shots[i].gridNumber] = i
            }
            let result = Snapshot(plan:plan,offsets:offsets)
            await self?.publish(result,viewer:viewer)
            return result
        }
        task = build
        return build
    }

    private func publish(_ result:Snapshot,viewer:ViewerView?) {
        guard !Task.isCancelled else { return }
        snapshot = result
        if let viewer, !viewer.contextSettings.usesSequence, let list = viewer.session.playlist {
            focus(list,viewer:viewer)
        }
    }
}
