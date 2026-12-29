import LoupeRender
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
        private struct Cell: Equatable {
            let number:Int, requested:Int, shown:Int, maximum:Int
            let loss:Double?
            let reading:NativeDetail.Reading?
            let fixed:Bool
            let forecast:Forecast, image:CGSize, pixels:CGSize, target:CGRect?, pitch:Double
            let before:Double, after:Double
            func points(_ x:Double) -> Int { Int(x.rounded()) }
            func axes(_ r:NativeDetail.Reading) -> String {
                func value(_ x:Double,_ c:Double) -> String { c > 0 ? String(points(100*x)) : "—" }
                return "Focus \(value(r.focus,r.focusConfidence)) · Clean \(value(r.cleanliness,r.cleanConfidence))"
            }

            var evidence:String {
                guard let reading else {
                    return loss == nil ? "Resolution only" : "Preview · " + ((loss ?? 0) > 0.3 ? "Low legibility" : "No strong deficit")
                }
                if reading.sampleScale < 1 { return "Preview at \(Int((reading.sampleScale*100).rounded()))% · Soft edges" }
                switch reading.signal {
                case .clear: return "Original · Clear"
                case .sparse: return "Original · Too little texture"
                case .soft: return "Original · Soft edges"
                case .resampled: return "Original · Possible upscale"
                case .noise: return "Original · Noise"
                case .blocks: return "Original · Block artifacts"
                case .halos: return "Original · Edge halos"
                }
            }

            var summary:String {
                let zoom = requested == shown ? "\(shown)% unchanged" : "\(requested)% → \(shown)%"
                var text = "Cell \(number) · \(zoom)\n\(evidence) · \(fixed ? "Pixel limit" : "Auto") \(maximum)%"
                if let reading { text += "\n"+axes(reading) }
                text += "\nQuality \(points(forecast.score(before))) → \(points(forecast.score(after))) / 100 · Safe \(points(100*forecast.safe))%"
                return text
            }

            var details:String {
                var lines = [summary]
                func size(_ w:Double,_ h:Double) -> String { "\(points(w))×\(points(h))" }
                lines.append("Quality target \(points(forecast.threshold))/100 · Pixel limit " +
                             (forecast.fixedScale > 0 ? "\(points(forecast.fixedScale*100))%" : "Auto"))
                lines.append("Source \(size(image.width,image.height)) px · Cell \(size(pixels.width,pixels.height)) px · \(points(pitch*1000)) µm/px")
                if let target {
                    let w = target.width*image.width, h = target.height*image.height
                    lines.append("Subject \(size(w,h)) px → \(size(w*before,h*before)) requested → \(size(w*after,h*after)) shown px (\(size(w*after*pitch,h*after*pitch)) mm)")
                }
                if let reading {
                    lines.append("\(reading.patches)/\(reading.sampleCount) informative patches in the subject")
                    lines.append("Confidence · Focus \(points(100*reading.focusConfidence))% · Clean \(points(100*reading.cleanConfidence))%")
                } else {
                    lines.append("No original sample for this view")
                }
                if let loss, reading?.signal != .sparse {
                    lines.append("Estimated detail loss \(Int((loss*100).rounded()))/100")
                }
                if requested > maximum, shown < requested {
                    var reasons = [String]()
                    if forecast.fixedScale > 0 && before > forecast.fixedScale { reasons.append("Pixel limit") }
                    if before > forecast.safe {
                        let focus = reading.map { (1-$0.focus)*$0.focusConfidence } ?? 0
                        let defects = reading.map { (1-$0.cleanliness)*$0.cleanConfidence } ?? 0
                        var quality = [String]()
                        if focus > 0.05 { quality.append("Focus") }
                        if defects > 0.05 { quality.insert("Artifacts",at:defects > focus ? 0 : quality.count) }
                        if quality.isEmpty { quality.append(loss != nil && reading == nil ? "Preview / resolution" : "Resolution") }
                        reasons.insert(contentsOf:quality,at:fixed ? reasons.count : 0)
                    }
                    if !reasons.isEmpty { lines.append("Limits in order · "+reasons.joined(separator:" · ")) }
                }
                if shown > maximum+1 {
                    lines.append("Further reduction would add margins or falls within tolerance.")
                }
                return lines.joined(separator:"\n")
            }
        }

        private var cells = [Cell]()
        var isEmpty:Bool { cells.isEmpty }
        var cameraStart = false
        mutating func record(cell:Int, planned:CGRect, shown:CGRect, image:CGSize, pixels:CGSize,
                             loss:Double?, reading:NativeDetail.Reading?, limit:DetailLimit, target:CGRect? = nil) {
            guard image.width > 0, image.height > 0, !planned.isEmpty, !shown.isEmpty else { return }
            func scale(_ crop:CGRect) -> Double {
                max(pixels.width/(image.width*crop.width),pixels.height/(image.height*crop.height))
            }
            let cap = limit.forecast(image:image,pixels:pixels,target:target,loss:loss ?? 0,reading:reading)
            func percent(_ crop:CGRect) -> Int { Int((100*scale(crop)).rounded()) }
            cells.append(Cell(number:cell+1,requested:percent(planned),shown:percent(shown),
                              maximum:Int((100*cap.scale).rounded()),loss:loss,reading:reading,fixed:cap.fixed,
                              forecast:cap,image:image,pixels:pixels,target:target,pitch:limit.pitch,
                              before:scale(planned),after:scale(shown)))
        }

        var text:String {
            if cells.isEmpty { return "No automatic detail" }
            return (cameraStart ? "Camera start · " : "") + cells.map(\.summary).joined(separator:"\n")
        }
        var details:String {
            guard !cells.isEmpty else { return "Zoom guard checks automatic close-ups." }
            return "Requested → shown, relative to original pixels.\n\n" + cells.map(\.details).joined(separator:"\n\n")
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

    struct Forecast:Equatable {
        let capacity:Double, threshold:Double, fixedScale:Double
        // At capacity the projected score is 70. Invert the same curve
        // for every threshold so ranking, framing and diagnostics agree.
        func score(_ scale:Double) -> Double {
            let ratio = scale/capacity
            return 100/(1+3/7*ratio*ratio)
        }
        var safe:Double { capacity*sqrt((100/threshold-1)*7/3) }
        var fixed:Bool { fixedScale > 0 && fixedScale <= safe }
        var scale:Double { fixed ? fixedScale : safe }
    }

    func forecast(image:CGSize,pixels:CGSize,target:CGRect?,loss:Double,reading:NativeDetail.Reading?) -> Forecast {
        let threshold:Double = level == .strict ? 85 : level == .gentle ? 55 : 70
        let span = sqrt(pixels.width*pixels.height)*pitch
        let prominence = min(1,max(0.35,span/230))
        var capacity = 1.65
        if let r = reading {
            let focusRisk = (1-r.focus)*r.focusConfidence
            let dirt = (1-r.cleanliness)*r.cleanConfidence
            let risk = max(focusRisk,dirt)+0.25*min(focusRisk,dirt)
            let good = max(0,(min(r.focus,r.cleanliness)-0.68)/0.32)
            capacity += good*min(r.focusConfidence,r.cleanConfidence)
            capacity -= min(1.24,1.38*risk)
        } else {
            capacity -= min(1.2,1.45*max(0,loss-0.12))
        }
        let base = capacity/(min(1.35,max(0.75,pitch/0.156))*prominence)
        // Project the subject at the reference scale. This is independent
        // of the proposed crop, so reapplying a limit cannot cause drift.
        var footprint = 1.0
        // A tiny target alone cannot justify extra enlargement without
        // any local evidence. Keep the source budget for that case.
        if let target, !target.isEmpty, reading != nil || loss > 0 {
            let w = min(pixels.width,image.width*target.width*base)
            let h = min(pixels.height,image.height*target.height*base)
            footprint = 0.78+0.22*min(1,sqrt(w*h)*pitch/145)
        }
        return Forecast(capacity:base/footprint,threshold:threshold,fixedScale:Double(ceiling.rawValue)/100)
    }

    /// Enlarge the source rectangle without losing any of the intended crop.
    /// The caller supplies actual backing pixels, never points or preview sizes.
    func adjusted(_ crop:CGRect, image:CGSize, pixels:CGSize, loss:Double,
                  target:CGRect? = nil, reading:NativeDetail.Reading? = nil) -> CGRect {
        guard level != .off, image.width > 0, image.height > 0,
              pixels.width > 0, pixels.height > 0, !crop.isEmpty else { return crop }
        let maximum = forecast(image:image,pixels:pixels,target:target,loss:loss,reading:reading).scale
        let scale = max(pixels.width/(image.width*crop.width),pixels.height/(image.height*crop.height))
        // Preserve the composition's existing margins and never add bars.
        let growth = min(scale/maximum,1/crop.width,1/crop.height)
        guard growth > (ceiling != .automatic && scale > CGFloat(ceiling.rawValue)/100 ? 1.000001 : 1.02) else { return crop }
        let w = crop.width*growth, h = crop.height*growth
        return CGRect(x:max(0,min(1-w,crop.midX-w/2)),y:max(0,min(1-h,crop.midY-h/2)),width:w,height:h)
    }
}

extension SequenceLabPlan {
    struct DetailHistory {
        struct Stop:Hashable { let grid:Int, step:Int }
        typealias Evidence = [URL:[(CGRect,NativeDetail.Reading)]]
        var samples = [URL:[(CGRect,NativeDetail.Reading)]]()
        private var frozen = [Stop:Evidence]()
        mutating func resetEdit() { frozen.removeAll() }

        func reading(grid:Int, step:Int, url:URL, target:CGRect) -> NativeDetail.Reading? {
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
                    let value = reading(grid:stop.grid,step:step,url:shot.url,target:target)
                    let risk = shot.zoomLoss(target,native:value?.loss)
                    beat.projectedNativeCrop = limit.adjusted(crop,image:size,pixels:slots[j].size,loss:risk ?? 0,target:target,reading:value)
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
        guard let quality, let reference, !target.isEmpty else { return nil }
        let local = quality.sample(target)
        // Uniform blur can match the rest of the photo. Only trust an
        // absolute edge deficit where the preview has measurable contrast.
        let contrast = min(1,max(0,(local.contrast-6)/8))
        let softness = min(1,max(0,(38-local.edge)/24))
        return max(local.penalty(relativeTo:reference),contrast*softness)*0.75
    }
}
