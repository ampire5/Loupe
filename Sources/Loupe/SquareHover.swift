import Foundation

enum SquareHoverMode: String, CaseIterable {
    case expand, fit, pan, off

    var title: String {
        switch self {
        case .expand: "Expand Over Grid"
        case .fit: "Fit Inside Square"
        case .pan: "Auto Pan"
        case .off: "No Motion"
        }
    }

    private static let key = "MissionSquareHover"
    static func read(_ defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .expand
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.key)
    }
}

/// The original tile remains the pointer target, even while its image overlaps another row.
struct SquareHover {
    struct Sample {
        let mode: SquareHoverMode
        let amount: CGFloat
        let animating: Bool

        func frame(in tile: CGRect, aspect: CGFloat, viewport: CGRect) -> CGRect {
            guard mode == .fit || mode == .expand, aspect.isFinite, aspect > 0,
                  !tile.isEmpty, !viewport.isEmpty else { return tile }
            let height = mode == .fit ? min(tile.width / aspect, tile.height)
                : min(max(tile.width / aspect, tile.height), viewport.width / aspect, viewport.height)
            let width = height * aspect
            let x = mode == .fit ? tile.midX - width / 2
                : min(max(viewport.minX, tile.midX - width / 2), viewport.maxX - width)
            let y = mode == .fit ? tile.midY - height / 2
                : min(max(viewport.minY, tile.midY - height / 2), viewport.maxY - height)
            return CGRect(x: tile.minX + (x - tile.minX) * amount, y: tile.minY + (y - tile.minY) * amount,
                          width: tile.width + (width - tile.width) * amount,
                          height: tile.height + (height - tile.height) * amount)
        }
    }

    private(set) var id: String?
    private(set) var mode: SquareHoverMode = .off
    private var start: Double?
    private(set) var departing: (id: String, start: Double, sample: Sample)?
    private static let returnDuration = 0.18

    mutating func move(to key: String, mode: SquareHoverMode, now: Double) -> Bool {
        guard key != id || self.mode != mode else { return false }
        leave(at: now)
        id = key
        self.mode = mode
        return true
    }

    mutating func begin(at now: Double) {
        guard id != nil, mode != .off, start == nil else { return }
        start = now
    }

    mutating func leave(at now: Double) {
        if let id, let sample = current(at: now), sample.amount != 0 {
            departing = (id, now, sample)
        }
        id = nil
        mode = .off
        start = nil
    }

    mutating func expire(at now: Double) {
        if let departing, now - departing.start >= Self.returnDuration { self.departing = nil }
    }

    private func ease(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    private func current(at now: Double) -> Sample? {
        guard let start else { return nil }
        let elapsed = max(0, now - start)
        if mode == .pan {
            // One sweep. The middle leg covers twice the distance of either outer leg.
            let t = elapsed / 0.65
            let offset = t < 1 ? -ease(t) : t < 3 ? 2 * ease((t - 1) / 2) - 1 : 1 - ease(t - 3)
            return Sample(mode: mode, amount: offset, animating: t < 4)
        }
        return Sample(mode: mode, amount: ease(elapsed / 0.24), animating: elapsed < 0.24)
    }

    func sample(for key: String, at now: Double) -> Sample? {
        if let departing, departing.id == key, now - departing.start < Self.returnDuration {
            let weight = 1 - ease((now - departing.start) / Self.returnDuration)
            return Sample(mode: departing.sample.mode, amount: departing.sample.amount * weight, animating: true)
        }
        return key == id ? current(at: now) : nil
    }
}

extension SquareHover.Sample {
    func apply(to cell: inout Cell55, aspect: CGFloat, viewport: CGRect) {
        if mode == .pan {
            // GridMetal 0.22 enables cropAnchor only for a positive hoverAmount.
            // One float ulp enables the anchor while 1 + 0.035 * ulp still rounds to 1.
            cell.hoverAmount = .ulpOfOne
            let anchor = 0.5 + 0.5 * amount
            cell.cropAnchor = CGPoint(x: anchor, y: anchor)
            return
        }
        let tile = cell.rect
        cell.rect = frame(in: tile, aspect: aspect, viewport: viewport)
        if tile.intersects(cell.caption) {
            cell.caption = CGRect(x: cell.rect.minX, y: cell.rect.maxY - 21,
                                  width: cell.rect.width, height: cell.caption.height)
        } else if mode == .expand {
            let dy = min(viewport.maxY - max(cell.caption.maxY, cell.detailRect.maxY), cell.rect.maxY - tile.maxY)
            cell.caption.origin.y += dy
            cell.detailRect.origin.y += dy
        }
    }
}
