import AppKit

/// Pixel pitch is per backing pixel, including scaled desktop modes.
/// Viewing distance is unknown, so keep the physical correction modest.
struct DetailLimit: Equatable, Sendable {
    enum Level:String, Codable, CaseIterable, Sendable {
        case off = "Off", gentle = "Gentle", normal = "Normal", strict = "Strict"
    }
    enum Ceiling:Int, Codable, CaseIterable, Sendable {
        case automatic = 0, native = 100, modest = 125, medium = 150, double = 200
        var title:String { self == .automatic ? "Auto" : "\(rawValue)%" }
    }
    struct Report: Equatable {
        private var changes = [String]()
        private var checked = 0, missing = 0

        mutating func record(cell:Int, planned:CGRect, shown:CGRect, image:CGSize, pixels:CGSize, loss:Double?) {
            if loss == nil { missing += 1 } else { checked += 1 }
            if shown.width > planned.width*1.001 {
                let base = pixels.width/image.width*100
                changes.append(String(format:"Cell %d · %.0f%% → %.0f%%",cell+1,base/planned.width,base/shown.width))
            }
        }

        var text:String {
            if !changes.isEmpty { return changes.joined(separator:"   ") }
            if checked > 0 { return missing > 0 ? "No limit · \(missing) unmeasured" : "Checked · No reduction" }
            return missing > 0 ? "Checked resolution only" : "No automatic detail"
        }
    }

    var level:Level = .normal
    var pitch:CGFloat = 0.156 // approximate mm per pixel on a 27-inch UHD panel

    var ceiling:Ceiling = .automatic

    @MainActor static func pitch(on screen:NSScreen?) -> CGFloat {
        guard let screen, let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return DetailLimit().pitch }
        let mm = CGDisplayScreenSize(id.uint32Value)
        let size = screen.frame.size
        let value = sqrt(mm.width*mm.height/(size.width*size.height))/screen.backingScaleFactor
        return (0.05...0.6).contains(value) ? value : DetailLimit().pitch
    }

    /// Enlarge the source rectangle without losing any of the intended crop.
    /// The caller supplies actual backing pixels, never points or preview sizes.
    func adjusted(_ crop:CGRect, image:CGSize, pixels:CGSize, loss:Double) -> CGRect {
        guard level != .off, image.width > 0, image.height > 0,
              pixels.width > 0, pixels.height > 0, !crop.isEmpty else { return crop }
        let severity = max(0,min(1,(loss-0.3)/0.7))
        let weight:CGFloat = level == .strict ? 1.25 : level == .gentle ? 0.72 : 1
        let span = sqrt(pixels.width*pixels.height)*pitch
        let prominence = min(1,max(0.35,span/230))
        let visibility = min(1.35,max(0.75,pitch/0.156))*prominence
        // A missing native patch still has a known source pixel budget.
        // Taper continuously into the artifact ceiling instead of switching
        // from unlimited zoom to near-native at the first imperfect sample.
        let clean:CGFloat = level == .strict ? 1.25 : level == .gentle ? 2.25 : 1.65
        let artifact = max(0.36,1.10-0.65*severity*weight)
        let blend = min(1,severity*3)
        let adaptive = (clean+(artifact-clean)*blend)/visibility
        let maximum = ceiling == .automatic ? adaptive : min(adaptive,CGFloat(ceiling.rawValue)/100)
        let scale = max(pixels.width/(image.width*crop.width),pixels.height/(image.height*crop.height))
        // Preserve the composition's existing margins and never add bars.
        let growth = min(scale/maximum,1/crop.width,1/crop.height)
        guard growth > 1.02 else { return crop }
        let w = crop.width*growth, h = crop.height*growth
        return CGRect(x:max(0,min(1-w,crop.midX-w/2)),y:max(0,min(1-h,crop.midY-h/2)),width:w,height:h)
    }
}

extension SequenceLabPlan {
    struct DetailHistory {
        struct Stop:Hashable { let grid:Int, step:Int }
        typealias Evidence = [URL:[(CGRect,Double)]]
        var samples = [URL:[(CGRect,Double)]]()
        private var frozen = [Stop:Evidence]()
        mutating func resetEdit() { frozen.removeAll() }

        func loss(grid:Int, step:Int, url:URL, target:CGRect) -> Double? {
            let scores = frozen[Stop(grid:grid,step:step)]?[url]
            return scores?.first { SequenceLabPlan.similar($0.0,target,threshold:0.76) }?.1
        }

        mutating func prepare(_ beat:inout Beat,step:Int,shots:[Shot],slots:[CGRect], limit:DetailLimit, refresh:Bool = false) {
            beat.projectedNativeCrop = nil
            if beat.spread?.mask == 38 && beat.panels.count == 2 { return }
            guard !beat.layout.customSpread else { return }
            let stop = Stop(grid:shots[beat.lead].gridNumber,step:step)
            if refresh || frozen[stop] == nil {
                var evidence = frozen[stop] ?? Evidence()
                for id in beat.panels {
                    let url = shots[SequenceLabPlan.source(id)].url
                    if let sample = samples[url] { evidence[url] = sample }
                }
                frozen[stop] = evidence
            }
            // Resolve native geometry before requesting a high-resolution patch.
            // Applying the same ceiling to an already adjusted crop is a no-op.
            if let j = beat.nativeCell, beat.panels.indices.contains(j), slots.indices.contains(j),
               !beat.layout.customSpread {
                let id = beat.panels[j], shot = shots[SequenceLabPlan.source(id)]
                if let target = beat.matched[id], let crop = beat.pageCrops[id], let size = shot.nativeSize {
                    let value = loss(grid:stop.grid,step:step,url:shot.url,target:target)
                    let risk = shot.zoomLoss(target,native:value)
                    beat.projectedNativeCrop = limit.adjusted(crop,image:size,pixels:slots[j].size,loss:risk ?? 0)
                }
            }
        }
    }
}

extension SequenceLabPlan.Shot {
    /// A preview has no reliable native grain or compression signal. Use it
    /// conservatively for local softness only until the original is sampled.
    func zoomLoss(_ target:CGRect,native:Double?) -> Double? {
        if let native { return native }
        guard quality != nil, reference != nil, !target.isEmpty else { return nil }
        return legibilityLoss(target)*0.75
    }
}
