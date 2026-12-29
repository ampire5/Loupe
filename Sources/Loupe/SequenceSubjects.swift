import Foundation
import LoupeCore
import Accelerate

extension SequenceLabPlan {
    // A track is local to an episode. It is not an identity and is never persisted.
    struct Region:Sendable {
        let kind:String
        let box:CGRect
        var vector:[Float] = []

        static func collect(_ boxes:SubjectBoxes?, subjects:[String:CGRect], faces:[CGRect]) -> [Self] {
            guard let boxes else { return [] }
            var result = [Self]()
            func add(_ kind:String,_ box:CGRect) {
                guard result.count < 12, !box.isEmpty,
                      !result.contains(where:{ $0.kind == kind && Self.overlaps($0.box,box) }) else { return }
                result.append(Self(kind:kind,box:box))
            }
            for face in faces { add(SubjectKind.face.rawValue,face) }
            for person in boxes.people.prefix(4) { add(SubjectKind.person.rawValue,person) }
            for hit in boxes.detections where hit.score >= 0.65 && subjects[hit.kind.rawValue] != nil {
                add(hit.kind.rawValue,hit.rect)
            }
            return result
        }

        static func overlaps(_ a:CGRect,_ b:CGRect) -> Bool {
            SequenceLabPlan.similar(a,b,threshold:0.8)
        }

        // Reciprocal nearest neighbours with an ambiguity margin. Never
        // propagate an uncertain crossing to the next frame.
        static func links(_ old:[Self],_ new:[Self]) -> [Int:Int] {
            guard !old.isEmpty && !new.isEmpty else { return [:] }
            var rows = [[(Int,Double)]](repeating:[],count:new.count)
            var columns = [[(Int,Double)]](repeating:[],count:old.count)
            for (i,a) in new.enumerated() {
                for (j,b) in old.enumerated() where a.kind == b.kind {
                    let distance = hypot(a.box.midX-b.box.midX,a.box.midY-b.box.midY)
                    let scale = abs(log(max(0.001,a.box.width)/max(0.001,b.box.width)))
                    let visual = !a.vector.isEmpty && a.vector.count == b.vector.count
                    guard distance < (visual ? 0.42 : 0.15), scale < 0.85 else { continue }
                    let affinity = visual ? Double(vDSP.dot(a.vector,b.vector)) : 1
                    guard affinity > 0.55 else { continue }
                    let cost = distance+0.16*scale+0.75*(1-affinity)
                    rows[i].append((j,cost))
                    columns[j].append((i,cost))
                }
            }
            func match(_ values:[(Int,Double)]) -> Int? {
                let sorted = values.sorted { $0.1 < $1.1 }
                guard let best = sorted.first, best.1 < 0.48,
                      sorted.count == 1 || sorted[1].1-best.1 > 0.065 else { return nil }
                return best.0
            }
            var links = [Int:Int]()
            for i in new.indices {
                if let j = match(rows[i]), match(columns[j]) == i { links[i] = j }
            }
            return links
        }
    }

    func sceneAffinity(_ i:Int,_ j:Int) -> Double? {
        guard let a = shots[i].visual?.scene,let b = shots[j].visual?.scene,
              !a.isEmpty, a.count == b.count else { return nil }
        return Double(vDSP.dot(a,b))
    }
}
