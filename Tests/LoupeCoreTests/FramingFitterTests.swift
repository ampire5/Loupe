import Foundation
import Testing
@testable import LoupeCore

struct FramingFitterTests {
    @Test func lateExplicitGroupsAreProposedBeyondSpatialNeighbors() throws {
        var sample = try FramingReferenceTests.sample()
        let cat = SubjectKind(rawValue: "cat")!, ball = SubjectKind(rawValue: "ball")!, cup = SubjectKind(rawValue: "cup")!
        let pair = SubjectKind(rawValue: "cat+ball")!
        sample.profile.chain = [.face, pair]
        sample.profile.composition.maxZoom = 4
        sample.profile.composition.maxCrop[.face] = 1
        sample.input = try FramingGeometry(ViewTransform(imageSize: .init(width: 1600, height: 1200),
            viewSize: .init(width: 1500, height: 300), mode: .fit))
        sample.boxes.faces = [.init(x: 0.5, y: 0.02, width: 0.1, height: 0.1)]
        sample.boxes.detections = [
            .init(kind: cat, rect: .init(x: 0.12, y: 0.78, width: 0.08, height: 0.1), score: 1),
            .init(kind: ball, rect: .init(x: 0.8, y: 0.78, width: 0.08, height: 0.1), score: 1)
        ] + (0..<10).map { i in
            .init(kind: cup, rect: .init(x: 0.4 + Double(i) * 0.015, y: 0.78, width: 0.04, height: 0.1), score: 1)
        }
        sample.evidence.classes = ["CAT": cat, "BALL": ball, "CUP": cup]
        let composition = try #require(SubjectFraming.composition(sample.boxes, kind: pair,
            options: sample.profile.composition, imageSize: sample.input.imageSize, framing: sample.evidence.framing))
        let expected = composition.resolve(sample.input.transform, autoZoom: true, size: sample.profile.size).transform
        let proposals = FramingCandidates.generate(reference: sample, profile: sample.profile, limit: 96)
        #expect(proposals.contains { abs($0.scale - expected.scale) < 1e-8 && $0.center == expected.center })
    }
    @Test func candidatesIncludeInstancesAndVisionAndAreBounded() throws {
        var sample = try FramingReferenceTests.sample()
        sample.boxes.people = [.init(x: 0.1, y: 0.1, width: 0.4, height: 0.8)]
        sample.boxes.saliency = [.init(x: 0.7, y: 0.4, width: 0.1, height: 0.1)]
        let proposals = FramingCandidates.generate(reference: sample, profile: sample.profile, limit: 48)
        #expect(proposals.count <= 48 && proposals.count > 3)
        #expect(proposals.allSatisfy { $0.scale.isFinite && $0.center.x.isFinite })
        #expect(proposals.contains { $0.center.x > 0.5 })
    }
    @Test func fittingIsDeterministicAndValidationDoesNotTrain() async throws {
        var sample = try FramingReferenceTests.sample()
        sample.target = try FramingGeometry(FramingReplay.transform(reference: sample, profile: sample.profile))
        let first = try await FramingFitter.fit(profile: sample.profile, references: [sample], budget: .testing)
        var heldOut = sample; heldOut.id = UUID(); heldOut.validation = true; heldOut.group = "held-out"
        heldOut.source = URL(fileURLWithPath: "/held-out.jpg")
        heldOut.target.center.x = 0.7
        let second = try await FramingFitter.fit(profile: sample.profile, references: [sample, heldOut], budget: .testing)
        heldOut.target = try FramingGeometry(heldOut.input.transform.withMode(.fit))
        let third = try await FramingFitter.fit(profile: sample.profile, references: [sample, heldOut], budget: .testing)
        #expect(first.policy == second.policy)
        #expect(second.policy == third.policy)
        #expect(first.trainingLoss.isFinite && first.evaluations <= FramingFitBudget.testing.maximumEvaluations)
        #expect(first.validation == nil && first.exploratory)
        #expect(second.validationLoss != nil)
    }
    @Test func validationPairsBaselineAndFitAndGivesEachSeriesEqualWeight() async throws {
        var training = try FramingReferenceTests.sample(path: "/training/sample.jpg")
        let budget = FramingFitBudget(maximumEvaluations: 16, candidateLimit: 48, epochs: 16)
        let proposals = FramingCandidates.generate(reference: training, profile: training.profile, limit: budget.candidateLimit)
        training.target = try FramingGeometry(#require(proposals.max(by: { $0.scale < $1.scale })))
        func heldOut(group: String, frame: Int, target: FramingGeometry) -> FramingReference {
            var row = training
            row.id = UUID()
            row.group = group
            row.source = URL(fileURLWithPath: "/\(group)/\(frame).jpg")
            row.validation = true
            row.target = target
            return row
        }
        let long = (0..<8).map { heldOut(group: "long", frame: $0, target: training.target) }
        let baseline = try FramingGeometry(FramingReplay.transform(reference: training, profile: training.profile))
        let regression = heldOut(group: "short-a", frame: 0, target: baseline)
        let otherShort = heldOut(group: "short-b", frame: 0,
                                 target: try FramingGeometry(training.input.transform.withMode(.fit)))
        let run = try await FramingFitter.fit(profile: training.profile, references: [training, regression, otherShort] + long, budget: budget)
        let validation = try #require(run.validation)
        let byID = Dictionary(uniqueKeysWithValues: run.samples.map { ($0.id, $0) })
        let expectedLongBaseline = long.map { byID[$0.id]!.baseline.loss }.reduce(0, +) / 8
        let expectedLongFit = long.map { byID[$0.id]!.candidate.loss }.reduce(0, +) / 8
        let a = try #require(byID[regression.id])
        let b = try #require(byID[otherShort.id])
        #expect(validation.seriesCount == 3)
        #expect(abs(validation.baselineLoss - (expectedLongBaseline + a.baseline.loss + b.baseline.loss) / 3) < 1e-10)
        #expect(abs(validation.candidateLoss - (expectedLongFit + a.candidate.loss + b.candidate.loss) / 3) < 1e-10)
        #expect(abs(validation.baselineLoss - (8 * expectedLongBaseline + a.baseline.loss + b.baseline.loss) / 10) > 0.01)
        #expect(a.baseline.loss == 0 && a.candidate.loss > a.baseline.loss)
        #expect(validation.regressions.contains(regression.id))
        #expect(!validation.regressions.contains(training.id))
        let deltas = validation.regressions.map { byID[$0]!.candidate.loss - byID[$0]!.baseline.loss }
        #expect(deltas == deltas.sorted(by: >))

        let chosen = try #require(run.policy.predict(input: regression.input.transform, boxes: regression.boxes,
            evidence: regression.evidence, profile: regression.profile, behavior: regression.behavior))
        let candidateSet = FramingCandidates.generate(reference: regression, profile: run.policy.profile, limit: run.policy.candidateLimit)
        let best = candidateSet.map { FramingEvaluation.measure(reference: regression, predicted: $0).loss }.min()
        #expect(a.candidateView == (try FramingGeometry(chosen)))
        #expect(a.bestProposalLoss == best)
        #expect(!a.usedBaselineFallback)
    }
    @Test func noScorableProposalsReportsAFallbackAndDoesNotInventAZeroLoss() async throws {
        let training = try FramingReferenceTests.sample(path: "/training/sample.jpg")
        var reserved = try FramingReferenceTests.sample(path: "/reserved/sample.jpg"); reserved.validation = true
        let budget = FramingFitBudget(maximumEvaluations: 1, candidateLimit: 257, epochs: 1)
        let run = try await FramingFitter.fit(profile: training.profile, references: [training, reserved], budget: budget)
        let sample = try #require(run.samples.first { $0.id == reserved.id })
        #expect(sample.usedBaselineFallback && sample.candidateView == sample.baselineView)
        #expect(sample.candidate == sample.baseline)
        #expect(sample.bestProposalLoss == nil)
        #expect(run.validation?.regressions.isEmpty == true)
    }
    @Test func differentIntentsDoNotTrainOneCompromise() async throws {
        let sample = try FramingReferenceTests.sample()
        var other = sample; other.id = UUID(); other.intent = .overview
        let one = try await FramingFitter.fit(profile: sample.profile, references: [sample], budget: .testing)
        let two = try await FramingFitter.fit(profile: sample.profile, references: [sample, other], budget: .testing)
        #expect(one.policy == two.policy)
    }
    @Test func cancellationAndEmptyTrainingAreExplicit() async throws {
        let sample = try FramingReferenceTests.sample()
        await #expect(throws: Error.self) {
            try await FramingFitter.fit(profile: sample.profile, references: [], budget: .testing)
        }
        let task = Task { try await FramingFitter.fit(profile: sample.profile, references: [sample], budget: .testing,
            checkpoint: { throw CancellationError() }) }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
    @Test func policyRoundTripAndMismatchFallback() async throws {
        let sample = try FramingReferenceTests.sample()
        let run = try await FramingFitter.fit(profile: sample.profile, references: [sample], budget: .testing)
        let policy = try JSONDecoder().decode(FramingPolicy.self, from: JSONEncoder().encode(run.policy))
        #expect(policy == run.policy)
        var wrong = sample.evidence; wrong.analysisID = "other-detector"
        #expect(policy.predict(input: sample.input.transform, boxes: sample.boxes, evidence: wrong,
            profile: sample.profile, behavior: .auto) == nil)
    }
    @Test func learnsDistinctDetailAndOverviewWithoutAveraging() async throws {
        var sample = try FramingReferenceTests.sample()
        let proposals = FramingCandidates.generate(reference: sample, profile: sample.profile, limit: 48)
        let close = try #require(proposals.max(by: { $0.scale < $1.scale }))
        sample.target = try FramingGeometry(close)
        var wide = sample; wide.id = UUID(); wide.intent = .overview
        wide.target = try FramingGeometry(sample.input.transform.withMode(.fit))
        let budget = FramingFitBudget(maximumEvaluations: 16, candidateLimit: 48, epochs: 16)
        let detail = try await FramingFitter.fit(profile: sample.profile, references: [sample, wide], budget: budget)
        let overview = try await FramingFitter.fit(profile: sample.profile, references: [sample, wide], intent: .overview, budget: budget)
        #expect(detail.samples[0].candidateView.scale > overview.samples[0].candidateView.scale)
        #expect(detail.trainingLoss < detail.baselineTrainingLoss)
    }
    @Test func frameOccupancyConditionsFeaturesRatherThanUniversalCategoryWeights() throws {
        let sample = try FramingReferenceTests.sample()
        var far = sample.boxes; far.faces[0].size = .init(width: 0.05, height: 0.05)
        let crop = sample.target.transform
        let nearFeatures = FramingFeatures.values(input: sample.input.transform, boxes: sample.boxes,
            evidence: sample.evidence, crop: crop, kinds: [.face])
        let farFeatures = FramingFeatures.values(input: sample.input.transform, boxes: far,
            evidence: sample.evidence, crop: crop, kinds: [.face])
        #expect(nearFeatures != farFeatures)
    }
    @Test func detailAndOverviewPoliciesMatchTheSameExternalProfile() async throws {
        var sample = try FramingReferenceTests.sample()
        var wide = sample; wide.id = UUID(); wide.intent = .overview
        wide.target = try FramingGeometry(wide.input.transform.withMode(.fit))
        sample.target = try FramingGeometry(sample.input.transform.withMode(.actual(2)).clamped)
        for intent in FramingIntent.allCases {
            let run = try await FramingFitter.fit(profile: sample.profile, references: [sample, wide], intent: intent, budget: .testing)
            #expect(run.policy.baseline.fingerprint == sample.profile.fingerprint)
            #expect(run.policy.predict(input: sample.input.transform, boxes: sample.boxes, evidence: sample.evidence,
                profile: sample.profile, behavior: .auto) != nil)
        }
    }
    @Test func denseScenesStillProposeNewNeighborGroups() throws {
        var sample = try FramingReferenceTests.sample()
        sample.profile.composition.maxZoom = 4
        sample.profile.composition.maxCrop[.face] = 1
        sample.boxes.faces = (0..<32).map { i in
            CGRect(x: 0.12 + Double(i % 8) * 0.1, y: 0.12 + Double(i / 8) * 0.18, width: 0.12, height: 0.12)
        }
        let selected = Array(sample.boxes.faces.prefix(2)).map { SubjectComposition.Region(kind: .face, rect: $0) }
        let c = try #require(SubjectFraming.composition(sample.boxes, selected: selected, expandHeads: false,
            options: sample.profile.composition, imageSize: sample.input.imageSize, framing: sample.evidence.framing))
        let expected = c.resolve(sample.input.transform, autoZoom: true, size: sample.profile.size).transform
        let proposals = FramingCandidates.generate(reference: sample, profile: sample.profile, limit: 20)
        #expect(proposals.contains { abs($0.scale - expected.scale) < 1e-8 && $0.center == expected.center })
    }
    @Test func samePhotoCannotLeakAcrossTrainingAndValidation() async throws {
        let sample = try FramingReferenceTests.sample()
        var other = sample; other.id = UUID(); other.group = "other-series"; other.validation = true
        other.source = URL(fileURLWithPath: "/placeholder/../sample.jpg")
        await #expect(throws: FramingSeriesConflict.photo(sample.source, sample.group, other.group)) {
            try await FramingFitter.fit(profile: sample.profile, references: [sample, other], budget: .testing)
        }
    }
    @Test func differentPhotosInTheSameSeriesCannotLeakAcrossTrainingAndValidation() async throws {
        let sample = try FramingReferenceTests.sample(path: "/burst/a.jpg")
        var other = try FramingReferenceTests.sample(path: "/burst/b.jpg"); other.validation = true
        do {
            _ = try await FramingFitter.fit(profile: sample.profile, references: [sample, other], budget: .testing)
            Issue.record("A series shared across training and validation was accepted.")
        } catch {
            #expect(error.localizedDescription.contains(sample.group))
        }
        // References captured for a different intent do not participate in this split.
        other.intent = .overview
        let run = try await FramingFitter.fit(profile: sample.profile, references: [sample, other], budget: .testing)
        #expect(run.samples.map(\.id) == [sample.id])
    }
    @Test func duplicateReferenceIdentityIsRejectedWithoutATrap() async throws {
        let sample = try FramingReferenceTests.sample()
        await #expect(throws: Error.self) {
            try await FramingFitter.fit(profile: sample.profile, references: [sample, sample], budget: .testing)
        }
    }
}
