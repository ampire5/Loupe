import Foundation

/// Manual framings in one tab, oldest edit first. Nearby crops share a fixed aspect anchor
/// so successive edits cannot gradually move a landscape group toward another proportion.
public struct AspectZoomMemory: Codable, Equatable, Sendable {
    private struct Entry: Codable, Equatable, Sendable {
        var aspect: Double
        var mode: ZoomMode
        var center: CGPoint
        var pixelScale: Double
        var screenShare: Double
        var timesFit: Double
    }

    private var entries: [Entry] = []
    public var enabledOverride: Bool?
    public var carryOverride: ZoomCarry?
    public init() {}
    public var isEmpty: Bool { entries.isEmpty && enabledOverride == nil && carryOverride == nil }

    private func nearest(_ aspect: Double) -> Int? {
        var distance = 1.02
        var result: Int?
        for index in entries.indices {
            let ratio = entries[index].aspect / aspect
            let difference = max(ratio, 1 / ratio)
            if difference <= distance {
                result = index
                distance = difference
            }
        }
        return result
    }

    public mutating func remember(_ view: ViewTransform) {
        let size = view.imageSize
        guard size.width > 0, size.height > 0, view.viewSize.width > 0, view.viewSize.height > 0 else { return }
        var aspect = size.width / size.height
        if let index = nearest(aspect) { aspect = entries.remove(at: index).aspect }
        let fit = min(view.viewSize.width / size.width, view.viewSize.height / size.height)
        entries.append(Entry(aspect: aspect, mode: view.mode, center: view.center, pixelScale: view.scale,
                             screenShare: view.screenShare, timesFit: view.scale / fit))
        if entries.count > 256 { entries.removeFirst() }
    }

    public func framing(size: CGSize, viewport: CGSize, rules: ZoomRules) -> ViewTransform? {
        guard size.width > 0, size.height > 0, viewport.width > 0, viewport.height > 0,
              let index = nearest(size.width / size.height) else { return nil }
        let saved = entries[index]
        var view = ViewTransform(imageSize: size, viewSize: viewport, mode: saved.mode,
                                 center: saved.center, fitUpscale: rules.fitUpscale)
        if case .free = saved.mode {
            let scale: Double = switch rules.carry {
            case .share: saved.timesFit * min(viewport.width / size.width, viewport.height / size.height)
            case .scale: saved.pixelScale
            case .screen: view.scaleCovering(screenShare: saved.screenShare)
            }
            view.mode = .free(scale / view.fitScale)
        }
        return view
    }
}
