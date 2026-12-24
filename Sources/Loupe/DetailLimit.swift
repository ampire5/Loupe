import AppKit

/// Pixel pitch is per backing pixel, including scaled desktop modes.
/// Viewing distance is unknown, so keep the physical correction modest.
struct DetailLimit: Equatable, Sendable {
    enum Level:String, Codable, CaseIterable, Sendable {
        case off = "Off", gentle = "Gentle", normal = "Normal", strict = "Strict"
    }
    struct Report: Equatable {
        private var changes = [String]()
        private var checked = 0, missing = 0

        mutating func record(cell:Int, planned:CGRect, shown:CGRect, image:CGSize, pixels:CGSize, loss:Double?) {
            guard loss != nil else { missing += 1; return }
            checked += 1
            if shown.width > planned.width*1.001 {
                let base = pixels.width/image.width*100
                changes.append(String(format:"Cell %d · %.0f%% → %.0f%%",cell+1,base/planned.width,base/shown.width))
            }
        }

        var text:String {
            if !changes.isEmpty { return changes.joined(separator:"   ") }
            if checked > 0 { return missing > 0 ? "No limit · \(missing) unmeasured" : "Checked · No reduction" }
            return missing > 0 ? "No original sample for this view" : "No automatic detail"
        }
    }

    var level:Level = .normal
    var pitch:CGFloat = 0.156 // approximate mm per pixel on a 27-inch UHD panel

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
        guard level != .off, loss > 0.3, image.width > 0, image.height > 0,
              pixels.width > 0, pixels.height > 0, !crop.isEmpty else { return crop }
        let severity = min(1,(loss-0.3)/0.7)
        let weight:CGFloat = level == .strict ? 1.25 : level == .gentle ? 0.72 : 1
        let span = sqrt(pixels.width*pixels.height)*pitch
        let prominence = min(1,max(0.35,span/230))
        let visibility = min(1.35,max(0.75,pitch/0.156))*prominence
        let ceiling = max(0.36,1.10-0.65*severity*weight)/visibility
        let scale = pixels.width/(image.width*crop.width)
        // Do not introduce bars in an otherwise filled cell.
        let growth = min(scale/ceiling,1/crop.width,1/crop.height)
        guard growth > 1.02 else { return crop }
        let w = crop.width*growth, h = crop.height*growth
        return CGRect(x:max(0,min(1-w,crop.midX-w/2)),y:max(0,min(1-h,crop.midY-h/2)),width:w,height:h)
    }
}
