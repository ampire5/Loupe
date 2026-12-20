import Foundation

extension ThumbnailStore {
    private func waitForViewer() async throws {
        while activity == .current { try await Task.sleep(for: idleDelay) }
        try Task.checkCancellation()
    }

    /// An explicit pass owns just one source buffer. Repeated passes skip unchanged
    /// files that already have both the requested analysis and a thumbnail.
    public func indexLibraryFile(_ url: URL, setup: DetectorSetup) async throws -> Bool {
        try await waitForViewer()
        let resolve = locate
        guard let location = await Self.offActor(qos: .utility, { resolve(url) }),
              let db = database() else { throw CocoaError(.fileReadNoSuchFile) }
        let epoch = databaseEpoch
        let stamp = try await reader.stamp(url, priority: ReadPriority.background)
        guard epoch == databaseEpoch, self.database() === db else { throw CancellationError() }
        if let old = try db.file(at: location), old.stamp == stamp,
           let boxes = try db.subjects([old.id])[old.id], boxes.analysisID == setup.analysisID,
           boxes.applied, try db.hasThumbnail([old.id]).contains(old.id) { return false }

        try await waitForViewer()
        let bytes = try await reader.read(url, priority: ReadPriority.background)
        try await waitForViewer()
        let size = thumbSize
        let prepared = try await Self.prepareLibraryPhoto(bytes.data, size: size, setup: setup)
        try await waitForViewer()
        let current = try await reader.stamp(url, priority: ReadPriority.background)
        try Task.checkCancellation()
        guard epoch == databaseEpoch, size == thumbSize, self.database() === db else { throw CancellationError() }
        guard current == bytes.stamp else { throw CocoaError(.fileReadUnknown) }
        let id = try db.addFile(location, stamp: current)
        if try !db.hasThumbnail([id]).contains(id) {
            try db.put([(id, current, prepared.jpeg, prepared.info)])
            storedBytes += prepared.jpeg.count
            if storedBytes > limitBytes { enforceLimit() }
        }
        try db.putSubjects([(id, prepared.boxes)])
        return true
    }

    @concurrent private static func prepareLibraryPhoto(_ data: Data, size: Int, setup: DetectorSetup)
        async throws -> (jpeg: Data, info: ImageInfo, boxes: SubjectBoxes) {
        try autoreleasepool {
            let decoder = DecoderRegistry.decoder(for: data).forRole(.thumbnail)
            let (jpeg, header) = try ThumbnailMaker.make(from: data, decoder: decoder, maxSide: size)
            var info = header
            info.facts = PhotoFacts.read(data)
            try Task.checkCancellation()
            let proxy = try ThumbnailMaker.make(from: data, decoder: decoder, maxSide: 1536).jpeg
            guard let image = ThumbnailMaker.decodeImage(proxy),
                  var boxes = SubjectDetector.boxes(from: image,
                    chain: SubjectKind.vision + (setup.detects ? setup.kinds : []),
                    detector: setup.detects ? setup : nil, shouldContinue: { !Task.isCancelled })
            else { throw CocoaError(.fileReadCorruptFile) }
            boxes.analysisID = setup.analysisID
            boxes.proxySide = max(image.width, image.height)
            return (jpeg, info, boxes)
        }
    }
}
