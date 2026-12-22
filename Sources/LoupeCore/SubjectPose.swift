import CoreGraphics
import Vision

extension SubjectDetector {
    /// One short Vision request on the existing, already oriented proxy. Failure leaves the primary
    /// detection usable and the pose missing so a later explicit request may retry.
    @discardableResult
    package static func addPoses(to boxes: inout SubjectBoxes, from image: CGImage,
                                 shouldContinue: () -> Bool) -> Bool {
        guard shouldContinue() else { return false }
        let request = VNDetectHumanBodyPoseRequest()
        do { try VNImageRequestHandler(cgImage: image).perform([request]) }
        catch { return shouldContinue() }
        guard shouldContinue() else { return false }

        // Keep this order synchronized with MontageEdit's skeleton edges and framing groups.
        let joints: [VNHumanBodyPoseObservation.JointName] = [
            .nose, .neck, .leftShoulder, .rightShoulder, .leftElbow, .rightElbow,
            .leftWrist, .rightWrist, .root, .leftHip, .rightHip, .leftKnee, .rightKnee,
            .leftAnkle, .rightAnkle, .leftEar, .rightEar
        ]
        let aspect = CGFloat(image.width) / CGFloat(image.height)
        var poses: [[Int: CGPoint]] = []
        for observation in (request.results ?? []).prefix(10) {
            guard let recognized = try? observation.recognizedPoints(.all) else { continue }
            var points: [Int: CGPoint] = [:]
            for (index, name) in joints.enumerated() {
                guard let point = recognized[name], point.confidence >= 0.30 else { continue }
                let p = CGPoint(x: point.location.x, y: 1 - point.location.y)
                guard (0...1).contains(p.x), (0...1).contains(p.y) else { continue }
                points[index] = p
            }
            guard points.count >= 6, [1, 2, 3, 8, 9, 10].filter({ points[$0] != nil }).count >= 3
            else { continue }
            poses.append(points)
        }
        boxes.poses = poses
        boxes.poseAspect = aspect
        return true
    }
}
