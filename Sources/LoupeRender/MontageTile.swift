import CoreGraphics
import Foundation
import LoupeCore

/// A camera in a multi-panel composition. Both rectangles use the top-left origin.
/// The destination is in drawable pixels, and the source uses the oriented photograph's
/// normalized coordinates, including optional overscan.
public struct MontageTile: Equatable, Sendable {
    public let rect: CGRect
    public let source: CGRect
    package var boundary:Data?
    package var mirrorImage = false
    package var keepBackground = false
    package var subjectPreview:ForegroundMap?
    package var diagnosticCrop:CGRect?
    package var diagnosticBoxes:[CGRect] = []
    package var diagnosticTarget:CGRect?

    public init(rect: CGRect, source: CGRect) {
        self.rect = rect
        self.source = source
    }
}

/// Only the lead panel folds inside the image. A signed source coordinate
/// keeps the same original side throughout a camera move.
public enum MontageFold: Equatable, Sendable {
    case none, vertical, horizontal, quad
    case subject(vertical: Bool, position: CGFloat, keepLow: Bool)

    func axes(in crop: CGRect) -> SIMD2<Float> {
        let x = Float(crop.midX), y = Float(crop.midY)
        switch self {
        case .none: return .zero
        case .vertical: return [x,0]
        case .horizontal: return [0,y]
        case .quad: return [x,y]
        case let .subject(vertical, position, keepLow):
            let value = Float(keepLow ? position : -position)
            return vertical ? [value,0] : [0,value]
        }
    }
}

/// Layout mirrored in the Metal fragment. Panel uniforms remain small enough to be inline.
struct MontageUniforms {
    var canvasOrigin: SIMD2<Float>
    var canvasScale: Float
    var viewSize: SIMD2<Float>
    var softness: Float
    var count: UInt32
    var curved: UInt32
    var mirror: UInt32
    var axes: SIMD2<Float>
    var foldOpacity: Float
    var layout: Int32
    var backgroundPanels: UInt32 = 0
}

struct MontagePanelUniforms {
    var rect: SIMD4<Float>
    var source: SIMD4<Float>
    var extent: SIMD2<Float>
    var levelSize: SIMD2<Float>
    var orient: SIMD4<Int32>
    var shift: SIMD2<Float>
    var columns: UInt32
    var pad: UInt32 = 0
    var backdrop: TransparencyParams
    var grain: GrainParams
}
