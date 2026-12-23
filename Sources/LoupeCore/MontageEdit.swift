import CoreGraphics
import Foundation

// All positions are normalized to the oriented photo. The first candidate
// is the chosen ending, with alternatives in descending Director rank.
package struct MontageEdit: Sendable {
  package enum Role { case face, link, reverse, detail }
  package static let bones: [(Int, Int)] = [
    (0, 1), (1, 2), (1, 3), (2, 3), (2, 4), (4, 6), (3, 5), (5, 7), (1, 8), (2, 9), (3, 10), (8, 9),
    (8, 10), (9, 10), (9, 11), (11, 13), (10, 12), (12, 14), (0, 15), (0, 16),
  ]
  package struct Interaction {
    package let name: String, frame: CGRect, members: [CGRect]
    package let rank: Double, finish: Double, hold: Double
    package static func ranked(_ input: [Self]) -> [Self] {
      var kept = [Self]()
      for v in input.sorted(by: { $0.rank == $1.rank ? $0.name < $1.name : $0.rank > $1.rank }) {
        if kept.contains(where: { item in
          let a = item.frame
          let b = v.frame
          let i = a.intersection(b)
          let area = i.isNull ? 0 : i.width * i.height
          return area > 0.7 * max(a.width * a.height, b.width * b.height)
            || (hypot(a.midX - b.midX, a.midY - b.midY) < 0.05
              && item.members.contains(where: v.members.contains))
        }) {
          continue
        }
        kept.append(v)
        if kept.count == 5 { break }
      }
      return kept
    }
  }
  package enum SequenceStyle: String, CaseIterable {
    case response, reveal, parallel
    case trace, gather, feint
  }
  package var sequenceHistory = [SequenceStyle]()
  package var sequence: SequenceStyle?
  package var recentInteractions = [CGRect]()
  package var inserts = [CGRect]()
  package mutating func sequencePlan(
    _ previous: Beat, index: Int, limit: Int, layout: Int, clock: Double, flip: Bool
  ) -> Bool {
    sequence = nil
    inserts = []
    guard layout == 0, phase != .rest, index % 2 == 0, !(limit > 3 && index % 5 == 2) else {
      return false
    }
    let links = scene.interactions
    let options = scene.targets
    guard !links.isEmpty || options.count >= 2 else { return false }
    let unit = max(1, ratio)
    let faces = options.filter { scene.role($0) == .face }
    var priorities: [(SequenceStyle, Int)] = [(.reveal, 5), (.feint, 4)]
    if !faces.isEmpty && !links.isEmpty { priorities.append((.response, 10)) }
    if links.first?.members.count == 2 { priorities.append((.trace, 8)) }
    if limit >= 2 {
      priorities.append((.parallel, links.count > 1 ? 11 : 6))
      priorities.append((.gather, options.count >= 3 ? 9 : 5))
    }
    func value(_ item: (SequenceStyle, Int)) -> Int {
      let age = Array(sequenceHistory.reversed()).firstIndex(of: item.0) ?? 7
      let phaseBonus =
        (phase == .peak && [.response, .feint].contains(item.0))
        || (phase == .explore && item.0 == .reveal)
      let active = (scene.action?.speed ?? 1) > 1
      let affinity = active ? [.trace,.parallel,.response].contains(item.0) : [.gather,.reveal].contains(item.0)
      let genre = scene.action?.affinity(item.0) ?? 0
      let fallback = scene.action != nil && scene.action?.grammar == nil && affinity
      return age * 12 + item.1 + (phaseBonus ? 4 : 0) + genre + (fallback ? 5 : 0)
    }
    guard let style = priorities.max(by: { value($0) < value($1) })?.0,
      style != sequenceHistory.last
    else { return false }
    let pick = links.max { a, b in
      func merit(_ z: Interaction) -> Double {
        let base = style == .feint ? z.finish : z.rank
        return base * (recentInteractions.last == z.frame ? 0.34 : 1)
      }
      return merit(a) < merit(b)
    }
    let lead = pick?.frame ?? options[index / 2 % options.count]
    func away(_ r: CGRect) -> Bool {
      hypot((lead.midX - r.midX) * photoAspect, lead.midY - r.midY) > 0.075
    }
    let other =
      links.map(\.frame).first(where: away) ?? options.first(where: away) ?? pick?.members.last
      ?? lead
    let face = faces.filter(away).min {
      hypot($0.midX - lead.midX, $0.midY - lead.midY)
        < hypot($1.midX - lead.midX, $1.midY - lead.midY)
    }
    let wide = lead.union(face ?? other)
    let detail = pick?.members.first ?? other
    sequence = style
    sequenceHistory = Array((sequenceHistory + [style]).suffix(6))
    if pick != nil { recentInteractions = Array((recentInteractions + [lead]).suffix(3)) }
    denseCount = 0
    beats = []
    cuts = [0]
    let q = ratio
    let floorWidth = minimumWidth
    let boost = scene.boost
    func shot(_ r: CGRect, _ zoom: CGFloat) -> CGRect {
      let w = min(
        unit,
        max(
          floorWidth, unit / (zoom > 1.4 ? zoom * boost : zoom), max(r.width, r.height * q) * 1.14))
      let h = w / q
      func start(_ c: CGFloat, _ d: CGFloat) -> CGFloat {
        d >= 1 ? (1 - d) / 2 : min(1 - d, max(0, c - d / 2))
      }
      return CGRect(x: start(r.midX, w), y: start(r.midY, h), width: w, height: h)
    }
    var last = previous
    func put(_ kind: Kind, _ r: CGRect, _ zoom: CGFloat, _ seconds: Double) {
      let dest = kind == .still ? last.to : shot(r, zoom)
      let factor = r == lead ? min(1.5, max(0.7, pick?.hold ?? 1)) : 1
      let dt = Self.duration(kind, seconds * max(0.76, min(1.4, clock)) * factor, last.to, dest)
      last = Beat(
        kind: kind, start: cuts.last!, duration: dt, from: last.to, to: dest, vertical: false,
        reverse: (lead.midX > 0.5) != flip, extra: nil, subject: r, outgoing: last.subject)
      beats.append(last)
      cuts.append(last.start + dt)
    }
    switch style {
    case .response:
      put(.establish, wide, 1.12, 1.6)
      put(.pan, lead, 1.85, 2.25)
      put(.match, face ?? other, 1.9, 1.8)
      put(.land, lead, 1.72, 2.0)
    case .reveal:
      put(.orbit, detail, 2.1, 2.1)
      put(.pan, lead.union(detail), 1.48, 2.3)
      put(.land, wide, 1.05, 2.4)
    case .parallel, .gather:
      inserts = Self.panelTargets(
        scene, aspect: photoAspect, lead: lead, variant: index / 2, slots: 3)
      for r in [other, face ?? detail] + options where !inserts.contains(r) && r != lead {
        inserts.append(r)
      }
      if inserts.count < 2 { inserts += [other, detail] }
      let anchor = style == .parallel ? lead : wide
      put(.pan, anchor, style == .parallel ? 1.5 : 1.12, 1.9)
      put(.montage, anchor, style == .parallel ? 1.5 : 1.12, style == .parallel ? 6.8 : 5.7)
      put(.land, style == .parallel ? other : wide, style == .parallel ? 1.75 : 1.02, 2.0)
    case .trace:
      put(.pan, detail, 1.7, 1.8)
      put(.pan, lead, 1.55, 1.8)
      put(.land, pick?.members.last ?? other, 1.8, 1.9)
    case .feint:
      put(.land, lead, 1.92, 2.25)
      put(.still, lead, 1, 0.72)
      put(.bridge, other, 1.65, 3.2)
    }
    decision =
      style.rawValue + " · " + (pick?.name ?? "scene targets") + " · " + String(beats.count)
      + " shots"
    return true
  }

  package var montagePanels = 2
  // Scale at Fit is the smaller viewport/source ratio. Its inverse is
  // the available magnification before output pixels exceed input pixels.
  package static func headroom(_ source: CGSize, _ pixels: CGSize) -> CGFloat {
    max(source.width / max(1, pixels.width), source.height / max(1, pixels.height))
  }
  // Height-fit landscape images can start above native resolution. Leave
  // room for a useful nested detail (1.4x plus framing margin) or width fit.
  // Keep the native ceiling on large files and bound extreme window ratios.
  package static func landscapeAllowance(_ source: CGSize, _ pixels: CGSize) -> CGFloat? {
    guard source.width > source.height, source.height > 0, pixels.height > 0,
          pixels.width >= source.width else { return nil }
    let fit = min(pixels.width / source.width, pixels.height / source.height)
    // A width fit may require enlargement even when the image is slightly
    // taller than the display. Preserve native resolution on large originals.
    guard fit * 1.55 > 1 else { return nil }
    return min(1.8 * fit, max(1.55 * fit, pixels.width / source.width))
  }

  package static func pixelAllowance(_ source: CGSize, _ pixels: CGSize) -> CGFloat {
    if let scale = landscapeAllowance(source,pixels) { return scale }
    let room = headroom(source,pixels)
    return room > 0 && room < 1 ? 1.16 / room : 1
  }

  package static func limitPixels(
    _ frame: consuming [SIMD4<Float>], source: CGSize, pixels: CGSize, manual: Bool = false
  ) -> [SIMD4<Float>] {
    var f = consume frame
    guard source.width > 0, source.height > 0, pixels.width > 0, pixels.height > 0,
      f[0].x > 0, f[0].y > 0, f[0].w >= 1
    else { return f }
    let room = headroom(source, pixels)
    // Small files may already be enlarged by Fit. Do not force them
    // into a tiny inset. Explicit inspection stays available for them.
    if manual && room < 1 { return f }
    let allowance = pixelAllowance(source,pixels)
    let x = Float(pixels.width / source.width / allowance) / f[0].x
    let y = Float(pixels.height / source.height / allowance) / f[0].y
    for i in 1...Int(f[0].w) {
      let b = f[i]
      let r = f[i + 5]
      let scale = max(x * b.z / r.z, y * b.w / r.w)
      if scale <= 1.000001 { continue }
      let w = r.z * scale
      let h = r.w * scale
      func origin(_ c: Float, _ v: Float) -> Float {
        v > 1 ? (1 - v) / 2 : max(0, min(1 - v, c - v / 2))
      }
      f[i + 5] = SIMD4(origin(r.x + r.z / 2, w), origin(r.y + r.w / 2, h), w, h)
    }
    return f
  }
  package struct Scene {
    package init() {}
    package var action: CameraAction?
    package var emphasis: CompositionOptions.Emphasis = .narrative
    package var openingTake: Take {
      switch emphasis {
      case .wide: return .reveal
      case .contrast: return .accent
      case .detail, .narrative: return action?.opening ?? .original
      }
    }
    package var pixelRoom: CGFloat?
    package var widthOpening: CGRect?
    package func ceiling(_ nominal: CGFloat) -> CGFloat {
      if emphasis == .wide { return min(1.36, max(1, pixelRoom ?? 1.36)) }
      guard let room = pixelRoom else { return nominal }
      if room < 1 { return 1.16 }
      // Use native detail for large files. The subject and the per-panel pixel
      // clamp still set the actual crop. Keep the pace boost bounded separately.
      return min(room, nominal + 0.88 * max(0, room - nominal))
    }
    package var boost: CGFloat { min(2.5, max(1, ceiling(2.35) / 2.35)) }
    package func isDetail(_ r: CGRect) -> Bool {
      panelDetails.contains(r) || reserve.contains(r) || role(r) == .link
        || interactions.contains(where: { $0.frame == r })
    }

    // Protect the endpoints before interpolation. Testing containment on a
    // moving crop would switch magnification as a box crossed its boundary.
    package func tunedShot(_ rect: CGRect, zoom: CGFloat) -> CGRect {
      guard zoom != 1, zoom > 0, !rect.isEmpty else { return rect }
      var factor = 1 / zoom
      func protect(_ r: CGRect) {
        guard rect.contains(r) else { return }
        factor = max(factor, (2 * abs(r.midX-rect.midX)+r.width)/rect.width,
                     (2 * abs(r.midY-rect.midY)+r.height)/rect.height)
      }
      if zoom > 1 {
        panelDetails.forEach(protect)
        reserve.forEach(protect)
        inspection.forEach(protect)
        interactions.forEach { protect($0.frame) }
        for r in targets where role(r) == .face { protect(r) }
      }
      let w = rect.width * factor, h = rect.height * factor
      func origin(_ center: CGFloat, _ length: CGFloat) -> CGFloat {
        length > 1 ? (1-length)/2 : max(0,min(1-length,center-length/2))
      }
      return CGRect(x:origin(rect.midX,w),y:origin(rect.midY,h),width:w,height:h)
    }

    package var handBoxes = [CGRect]()
    package var wrists = [CGPoint]()
    package func isIsolatedHand(_ region: CGRect) -> Bool {
      guard !handBoxes.isEmpty || !wrists.isEmpty else { return false }
      if interactions.contains(where: { $0.frame == region }) || panelDetails.contains(region)
        || reserve.contains(region) || insets.contains(region) { return false }
      if handBoxes.contains(where: { $0.contains(region) || $0 == region }) { return true }
      guard region.width * region.height < 0.075 else { return false }
      return wrists.contains {
        abs($0.x-region.midX) < 0.32*region.width && abs($0.y-region.midY) < 0.32*region.height
      }
    }
    package var paired = [CGRect]()
    package var insets = [CGRect]()
    package var inspection = [CGRect]()

    func inspectionShots(ratio: CGFloat, minimumWidth: CGFloat) -> [(CGRect,CGRect)] {
      guard !inspection.isEmpty, (pixelRoom ?? 0) >= 2,
            let parent = paired.first(where: { pair in inspection.allSatisfy { pair.contains($0) } }) else { return [] }
      // A common scale turns the second move into a pan without lens pumping.
      let w = inspection.reduce(minimumWidth) { max($0,1.65*max($1.width,$1.height*ratio)) }
      let h = w/ratio
      guard w <= max(parent.width,parent.height*ratio)/1.5 else { return [] }
      return inspection.compactMap { r in
        guard min(r.width/w,r.height/h) >= 0.10 else { return nil }
        let shot = CGRect(x:min(1-w,max(0,r.midX-w/2)),y:min(1-h,max(0,r.midY-h/2)),width:w,height:h)
        return (r,shot)
      }
    }
    package var panelDetails = [CGRect]()

    /// A subject which already fills most of the original photo is a strong standalone shot.
    package var dominantCloseUp: CGRect? {
      guard let subject = semantic ?? targets.first,
            subject.width >= 0.65, subject.height >= 0.65 else { return nil }
      return subject
    }

    /// Compare useful magnification with a full-screen fit. The leading
    /// subject is independent of which side the supporting cells occupy.
    package func closeLead(aspect: CGFloat, screen: CGSize) -> CGRect? {
      let q = screen.width / screen.height / aspect
      let fit = max(1,q)
      let room = ceiling(2.35)
      if emphasis == .wide { return semantic ?? body }
      guard room > 1.25 else { return semantic }
      func best(_ regions: [CGRect]) -> CGRect? {
        var chosen: CGRect?
        var bestFill: CGFloat = 0
        for r in regions where !r.isEmpty {
          let required = max(r.width / 0.62,r.height*q)
          let gain = min(room,fit / (required * 1.05))
          guard gain >= 1.28 else { continue }
          let fill = r.width * r.height * q * gain * gain / (0.62 * fit * fit)
          // Prefer a legible subject at source resolution over a tiny
          // detection that would stay tiny even at native size.
          // For a close study prefer the highest useful gain, provided the
          // detection will occupy a legible part of the panel at native size.
          let value = emphasis == .detail ? min(1,fill / 0.16) * gain : fill * min(gain,2.4)
          if value > bestFill { bestFill = value; chosen = r }
        }
        return chosen
      }
      if emphasis == .detail {
        // Only a distinct inset that remains legible after the resolution
        // limit can replace a paired subject in the lead panel.
        let focus = targets.filter { role($0) == .detail || role($0) == .reverse }
        if let detail = best(focus + paired + insets) { return detail }
      }
      if emphasis == .contrast {
        // Alternate a reaction and a spatial counterpoint to the action.
        if variant.isMultiple(of: 2) {
          if let face = best(targets.filter { role($0) == .face }) { return face }
          if let body, body.width * body.height > 0.22 { return body }
        }
        if let center = semantic ?? body {
          let away = targets.filter { $0 != center && best([$0]) != nil }
          func distance(_ box: CGRect) -> CGFloat { hypot((box.midX-center.midX)*aspect,box.midY-center.midY) }
          if let far = away.max(by: { distance($0) < distance($1) }) { return far }
        }
      }
      if let group = interactions.first?.frame { return group }
      if let pair = best(paired) { return pair }
      if let subject = semantic, let portrait = best([subject]),
         role(subject) != .face, panelDetails.contains(where: { subject.contains($0) }) {
        return portrait
      }
      return best(panelDetails) ?? best(targets) ?? semantic
    }
    package var reserve = [CGRect]()
    package var protectedDetails: [CGRect] { panelDetails + reserve }
    package var interactions = [Interaction]()
    package var variant = 0
    package var layout = [CGRect]()
    package var plannedInserts = [CGRect]()
    package var anchor: CGRect?

    package var contextual = false
    package var keepScale = false
    package var semantic: CGRect?
    // The semantic anchor describes the subject. Joint proximity can
    // nudge it, but does not establish that contact actually happened.
    package func contextFrame(_ rect: CGRect, ratio: CGFloat, aspect: CGFloat) -> CGRect {
      guard contextual, let source = semantic else { return rect }
      let anchor = CGPoint(x: source.midX, y: source.midY)
      func average(_ pts: [CGPoint], _ fallback: CGPoint) -> CGPoint {
        guard !pts.isEmpty else { return fallback }
        let n = CGFloat(pts.count)
        return CGPoint(x: pts.reduce(0) { $0 + $1.x } / n, y: pts.reduce(0) { $0 + $1.y } / n)
      }
      func group(_ ids: [Int], _ fallback: CGPoint) -> CGPoint {
        average(skeletons.flatMap { person in ids.compactMap { person[$0] } }, fallback)
      }
      let upper = group([1, 2, 3], anchor)
      let torso = average([upper, group([8, 9, 10], upper)], anchor)
      var matches: [(CGFloat, CGPoint)] = []
      if skeletons.count == 2 {
        for i in 0...10 {
          guard let a = skeletons[0][i] else { continue }
          for j in 0...10 where i >= 6 || j >= 6 {
            guard let b = skeletons[1][j] else { continue }
            let distance = hypot((a.x - b.x) * aspect, a.y - b.y) / hypot(aspect, 1)
            if distance < 0.115 { matches.append((distance, average([a, b], anchor))) }
          }
        }
      }
      let hint = average(matches.sorted { $0.0 < $1.0 }.prefix(3).map { $0.1 }, torso)
      let fraction: CGFloat = matches.isEmpty ? 0.12 : 0.28
      let center = CGPoint(
        x: anchor.x + (hint.x - anchor.x) * fraction, y: anchor.y + (hint.y - anchor.y) * fraction)
      let w = max(rect.width, keepScale || linkNames.isEmpty ? 0 :
        max(source.width,source.height*ratio, max(1, ratio) / ceiling(2.35)))
      let h = w / ratio
      return CGRect(
        x: w > 1 ? (1 - w) / 2 : min(1 - w, max(0, center.x - w / 2)),
        y: h > 1 ? (1 - h) / 2 : min(1 - h, max(0, center.y - h / 2)), width: w, height: h)
    }
    package var skeletons: [[Int: CGPoint]] = []

    /// A gap alone is insufficient. Require two distinct silhouettes with
    /// matching reflected landmarks and an unobstructed line between them.
    package func symmetry() -> (vertical:Bool, axis:CGFloat, keepLow:Bool)? {
      guard skeletons.count == 2 else { return nil }
      let a = skeletons[0], b = skeletons[1]
      let opposite = [0,1,3,2,5,4,7,6,8,10,9,12,11,14,13,16,15]
      let pairs = opposite.indices.compactMap { i -> (CGPoint,CGPoint)? in
        guard let x = a[i], let y = b[opposite[i]] else { return nil }
        return (x,y)
      }
      guard pairs.count >= 5 else { return nil }
      for vertical in [true,false] {
        func along(_ p: CGPoint) -> CGFloat { vertical ? p.x : p.y }
        func across(_ p: CGPoint) -> CGFloat { vertical ? p.y : p.x }
        let axis = pairs.map { (along($0.0)+along($0.1))/2 }.sorted()[pairs.count/2]
        guard (0.22...0.78).contains(axis) else { continue }
        let low = along(pairs[0].0) < axis
        guard a.values.allSatisfy({ low ? along($0) < axis-0.02 : along($0) > axis+0.02 }),
              b.values.allSatisfy({ low ? along($0) > axis+0.02 : along($0) < axis-0.02 }),
              pairs.allSatisfy({ x,y in
                abs(along(x)+along(y)-2*axis) < 0.06 && abs(across(x)-across(y)) < 0.06
              }) else { continue }
        func crosses(_ r: CGRect) -> Bool {
          vertical ? r.minX-0.015 < axis && axis < r.maxX+0.015
                   : r.minY-0.015 < axis && axis < r.maxY+0.015
        }
        guard !marks.contains(where: { crosses($0.rect) }),
              !protectedDetails.contains(where:crosses), !members.contains(where:crosses),
              !interactions.contains(where:{ crosses($0.frame) }) else { continue }
        return (vertical,axis,low)
      }
      return nil
    }
    package var poseCrop: CGRect?
    package var poseOverview: CGRect?
    package var contact: CGRect?
    package struct Mark { let rect: CGRect, label: String, confidence: Double }
    package var marks: [Mark] = []
    package var linkNames = ""
    package var members: [CGRect] = []
    package var body: CGRect?
    package var targets: [CGRect] = []
    package var eventTarget: CGRect?
    package var roles: [Role] = []
    package func role(_ r: CGRect) -> Role {
      guard let i = targets.firstIndex(of: r) else { return .detail }
      return roles.indices.contains(i) ? roles[i] : .detail
    }
    package var portraitOnly: Bool {
      roles.filter { $0 == .face }.count == 1 && !roles.contains(.link)
    }
  }
  package var decision = ""
  package var scene: Scene
  package enum Take: Int, CaseIterable {
    case original, reveal, cascade, accent
    package var title: String { ["Auto", "Pull back", "Cascade", "Accent"][rawValue] }
    package func advanced(_ offset: Int) -> Self {
      let count = Self.allCases.count
      return Self(rawValue: (rawValue + offset % count + count) % count)!
    }
  }
  package enum Kind: String {
    case montage, figure, window, context, fold, bridge, match, orbit, still, relay, assemble,
      duplex, strip, gate, turn, stack, sidebar, establish, pan, punch, pair, trio, land
  }
  package static let splits: Set<Kind> = [
    .montage, .figure, .window, .pair, .relay, .trio, .sidebar, .turn, .context, .fold, .stack,
  ]
  package static func duration(_ kind: Kind, _ seconds: Double, _ a: CGRect, _ b: CGRect) -> Double
  {
    if kind == .still { return seconds }
    let zoom = abs(log2(a.width / b.width))
    let pan = hypot(
      (a.midX - b.midX) / min(a.width, b.width), (a.midY - b.midY) / min(a.height, b.height))
    let floor: Double
    switch kind {
    case .relay: floor = 6.1
    case .figure, .turn, .sidebar, .fold, .stack: floor = 4.35
    case .window, .context, .trio, .bridge: floor = 3.65
    case .pair: floor = 3.2
    default: floor = 1.4
    }
    return max(seconds, floor, 1.05 + max(2.0 * zoom, 2.45 * pan))
  }
  package struct Beat {
    package let kind: Kind, start: Double, duration: Double
    package let from, to: CGRect
    package let vertical, reverse: Bool
    package let extra: CGRect?
    package let subject, outgoing: CGRect
  }
  package let ratio, minimumWidth: CGFloat
  package let photoAspect: CGFloat
  package let portrait: Bool
  package let pace: Int
  // Prepared once per phrase. Normalized windows and source rectangles only.
  package struct AssignedPanel: Sendable {
    package let box, crop: CGRect
    package init(box: CGRect, crop: CGRect) { self.box = box; self.crop = crop }
  }
  package var assignments: [Double: [AssignedPanel]] = [:]
  package var beats = [Beat]()
  package var cuts = [0.0]
  package var title: String {
    String(format: "%.1f s", cuts.last!) + "    "
      + beats.map { $0.kind.rawValue }.joined(separator: " › ")
  }

  package init(
    _ candidates: [CGRect], imageAspect: CGFloat, screen: CGSize, limit: Int, flip: Bool,
    framing: Int = 0, style: Int = 0, layout: Int = 0, profilePace: Double = 1,
    take: Take? = nil, scene: Scene = Scene()
  ) {
    self.scene = scene
    // Explicit variations and fixed layouts take precedence over an inferred opening.
    let take = take ?? (layout == 0 ? scene.openingTake : .original)
    // Keep the chosen ending. Rotate supporting candidates without
    // changing the detector cache or picking a new random seed.
    var candidates = candidates
    if candidates.count > 2 && take != .original {
      let extras = Array(candidates.dropFirst())
      let offset = take.rawValue % extras.count
      candidates = [candidates[0]] + Array(extras.dropFirst(offset)) + Array(extras.prefix(offset))
    }
    let q = screen.width / screen.height / imageAspect
    ratio = q
    photoAspect = imageAspect
    portrait = imageAspect < 1
    // Filling a wide screen from a vertical photo already magnifies it by
    // max(q,1/q) relative to Fit. Spend only the remaining zoom budget.
    let fill = max(q, 1 / q)
    let ceiling = scene.ceiling([2.35, 1.85, 2.95][framing])
    let occupancy: CGFloat = [0.67, 0.55, 0.79][framing]
    minimumWidth = max(1, q) / ceiling
    let base = min(ceiling, fill, 1.12)
    let w = max(1, q) / base
    let h = max(1, 1 / q) / base
    let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
    let preferred = scene.emphasis == .wide || scene.emphasis == .detail ? candidates.first : nil
    let final =
      preferred ?? scene.interactions.max(by: { $0.finish < $1.finish })?.frame ?? candidates.first
      ?? CGRect(x: 0.30, y: 0.30, width: 0.4, height: 0.4)
    func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
      hypot((a.midX - b.midX) / w, (a.midY - b.midY) / h)
    }
    func crop(_ r: CGRect, _ z: CGFloat) -> CGRect {
      let x = w / z
      let y = h / z
      return CGRect(
        x: x > 1 ? (1 - x) / 2 : min(1 - x, max(0, r.midX - x / 2)),
        y: y > 1 ? (1 - y) / 2 : min(1 - y, max(0, r.midY - y / 2)), width: x, height: y)
    }
    func scale(_ r: CGRect) -> CGFloat {
      // Director regions already contain padding. Retain a modest move
      // on broad groups while protecting their full bounding box.
      let room = min(w / r.width, h / r.height)
      let floor = min(fill, [1.55, 1.32, 1.83][framing]) / base
      let tight = scene.isDetail(r) && (scene.pixelRoom ?? 0) > 2.35
      return min(ceiling / base, max(1, max(min(room * 0.96, floor), room * (tight ? 0.92 : occupancy))))
    }
    func focus(_ r: CGRect, _ strength: CGFloat) -> CGRect { crop(r, pow(scale(r), strength)) }
    // Build backwards to preserve the ending. Penalize reversals and
    // exclude subregions whose protected crop is almost identical.
    var path = [final]
    var pool = Array(candidates.filter { $0 != final }.prefix(6))
    while path.count < 4 && !pool.isEmpty {
      let last = path.last!
      var winner: Int?
      var best = -CGFloat.infinity
      for (i, r) in pool.enumerated() {
        let c = focus(r, 1)
        if path.contains(where: { other in
          let d = focus(other, 1)
          return distance(c, d) < 0.105 && abs(log(c.width / d.width)) < 0.25
        }) {
          continue
        }
        let dist = distance(r, last)
        var cost = abs(dist - 0.44) * 0.6 + CGFloat(i) * 0.12
        // Build the approach from viable crops only. Keep the chosen ending and
        // reject near-duplicates before giving a genre any influence.
        if let grammar = scene.action?.grammar {
          let role = scene.role(r)
          switch grammar {
          case .dialogue: if role == .face { cost -= 0.32 }
          case .exchange: if role == .face || role == .link { cost -= 0.21 }
          case .parallel: if role == .link && dist > 0.24 { cost -= 0.34 }
          case .progression: if role == .detail { cost -= 0.16 }
          case .cadence: cost += abs(dist - 0.28) * 0.5
          case .observation: cost += dist * 0.5
          case .accent: if role == .link { cost -= 0.25 }
          }
        }
        if path.count > 1 {
          let prev = path[path.count - 2]
          let dot =
            (last.midX - prev.midX) * (r.midX - last.midX) + (last.midY - prev.midY)
            * (r.midY - last.midY)
          if dot < 0 { cost += 0.31 }
        }
        if -cost > best {
          best = -cost
          winner = i
        }
      }
      guard let winner else { break }
      path.append(pool.remove(at: winner))
    }
    path.reverse()
    // Compare the alignment and extent of the actual regions, independently
    // of how similar two full-width camera crops look.
    var details = [final]
    for r in candidates where r != final {
      if details.count == 3 { break }
      if details.allSatisfy({ a in
        let common = a.intersection(r)
        let area = min(a.width * a.height, r.width * r.height)
        return hypot(a.midX - r.midX, a.midY - r.midY) > 0.17
          && (common.isNull || common.width * common.height < 0.55 * area)
      }) {
        details.append(r)
      }
    }
    let spanX = (details.map(\.midX).max()! - details.map(\.midX).min()!) * imageAspect
    let spanY = details.map(\.midY).max()! - details.map(\.midY).min()!
    let tall = spanY > spanX * 1.22 && spanY > 0.23
    let compact = details.allSatisfy { $0.height < 0.41 && $0.width < 0.62 }
    let chosenPace =
      style != 0
      ? style
      : (details.count > 2 && compact && profilePace < 1.14
        ? 2 : (details.count <= 1 || !compact || profilePace > 1.15 ? 1 : 0))
    let chosenPaceOverride = style == 0 ? [chosenPace, 1, 0, 2][take.rawValue] : chosenPace
    pace = chosenPaceOverride
    var comic: Kind?
    if limit >= 3 && details.count == 3 {
      if layout == 1 {
        comic = .stack
      } else if layout == 2 {
        comic = .sidebar
      } else if layout == 0 {
        if tall && compact {
          comic = .stack
        } else if spanX > 0.27 || !compact || chosenPace == 2 {
          comic = .sidebar
        }
      }
    }
    if comic != nil {
      let others = details.dropFirst().sorted { a, b in
        if comic == .stack { return a.midY < b.midY }
        return a.width * a.height > b.width * b.height
      }
      path = Array(others) + [final]
    } else if details.count >= 2 && limit >= 2
      && (layout == 1 || layout == 2 || (layout == 0 && tall && compact))
    {
      path = [details[1], final]
      comic = .stack
    }
    if layout == 0 && take != .original {
      comic = nil
      switch take {
      case .reveal:
        path = Array(path.dropLast().reversed()) + [final]
      case .cascade where details.count >= 2 && limit >= 2:
        comic = .stack
        path = Array(details.dropFirst().prefix(limit - 1).sorted { $0.midY < $1.midY }) + [final]
      case .accent where details.count == 3 && limit >= 3:
        comic = .sidebar
        path = [details[1], details[2], final]
      case .accent where details.count > 1:
        path = [details[1], final]
      default: break
      }
    }
    if limit < 2 { comic = nil }
    if layout == 0 && comic == .stack { comic = nil }
    if layout == 0 && limit > 3 && take == .original {
      let opening = Self.autoCount(scene, aspect: imageAspect)
      if opening >= 4 || (opening == 3 && imageAspect >= 1 && comic != .trio) {
        denseCount = min(limit, opening)
        comic = .figure
      }
    }
    let first = path.first!
    let group = path.reduce(first) { $0.union($1) }
    let start = scene.widthOpening ?? crop(group, 1)
    var current = start
    func add(
      _ kind: Kind, _ end: CGRect, _ seconds: Double, _ target: CGRect,
      from: CGRect? = nil, vertical: Bool = false, reverse: Bool = false, extra: CGRect? = nil
    ) {
      let time = cuts.last!
      let origin = beats.isEmpty ? (scene.widthOpening ?? from ?? current) : current
      let hold: Double = scene.role(target) == .link ? 1.16 : 1
      let nominal =
        seconds * hold * (style == 0 ? sqrt(profilePace) : 1)
        * (chosenPaceOverride == 1
          ? 1.22 : (chosenPaceOverride == 2 ? (kind == .land ? 0.87 : 0.73) : 1))
      let seconds = Self.duration(kind, nominal, origin, end)
      beats.append(
        Beat(
          kind: kind, start: time, duration: seconds, from: origin, to: end,
          vertical: vertical, reverse: reverse, extra: extra, subject: target,
          outgoing: beats.last?.subject ?? target))
      cuts.append(time + seconds)
      current = end
    }
    if candidates.isEmpty {
      let near = crop(whole, 1.21)
      switch take {
      case .original: add(.establish, crop(whole, 1.13), 5.2, whole)
      case .reveal: add(.establish, start, 4.8, whole, from: near)
      case .cascade:
        let horizontal = w <= h
        let left = CGRect(x: horizontal ? 0.2 : 0.5, y: horizontal ? 0.5 : 0.2, width: 0, height: 0)
        let right = CGRect(x: 1 - left.midX, y: 1 - left.midY, width: 0, height: 0)
        add(.pan, crop(right, 1.16), 5.7, whole, from: crop(left, 1.16))
      case .accent:
        add(.establish, crop(whole, 1.08), 1.7, whole)
        add(.punch, crop(whole, 1.14), 2.5, whole, from: near)
      }
      return
    }
    let intro = focus(first, path.count == 1 ? 0.52 : 0.78)
    let detail = crop(first, min(ceiling / base, max(1.16, scale(first))))
    switch take {
    case .original:
      if intro == start && path.count > 1 { current = crop(group, 1.1) }
      add(
        .establish, intro,
        2.0 + min(1.8, Double(distance(start, intro)) * 2.3)
          + Double(log(start.width / intro.width)), first)
    case .reveal:
      add(.establish, scene.widthOpening == nil ? start : detail, 3.1, first, from: detail)
    case .cascade:
      let sidePoint = CGRect(
        x: first.midX < 0.5 ? 0.86 : 0.14, y: first.midY < 0.5 ? 0.8 : 0.2, width: 0, height: 0)
      add(.pan, focus(first, 0.68), 2.5, first, from: crop(sidePoint, 1.12))
      if path.count == 1 { add(.pan, detail, 1.9, first) }
    case .accent:
      add(.establish, crop(first, 1.08), 1.3, first)
      add(.punch, focus(first, 0.74), 1.18, first, from: detail)
    }
    var lastSplit = -2
    if let comic {
      let extra = path.count == 3 ? path[1] : nil
      let duration = (extra == nil ? 3.2 : 4.5) + min(0.6, Double(spanY) * 0.65)
      add(
        comic, focus(final, 0.76), duration, final, vertical: comic == .stack,
        reverse: comic == .sidebar && ((first.midX > final.midX) != flip), extra: extra)
    }
    for i in 1..<path.count where comic == nil {
      let a = path[i - 1]
      let b = path[i]
      let dest = focus(b, i == path.count - 1 ? 0.73 : 0.86)
      let dx = (b.midX - a.midX) / current.width
      let dy = (b.midY - a.midY) / current.height
      let travel = hypot(dx, dy)
      // Prefer a division that can show the subjects side by side.
      let reverse = (dx < 0) != flip
      let shared = a.intersection(b)
      let overlap =
        shared.isNull
        ? 0 : shared.width * shared.height / min(a.width * a.height, b.width * b.height)
      let separated =
        (travel > 0.43 || hypot(a.midX - b.midX, a.midY - b.midY) > 0.45) && overlap < 0.22
      let room = max(a.width, b.width) / w
      if limit >= 2 && take != .reveal && take != .accent && separated && i - lastSplit > 1
        && room < 0.55
      {
        var extra: CGRect?
        if portrait && limit >= 3 && path.count >= 3 && room < 0.34 {
          let other = path.filter { $0 != a && $0 != b }.max { distance($0, b) < distance($1, b) }
          if let r = other, hypot(r.midX - b.midX, r.midY - b.midY) > 0.22,
            hypot(r.midX - a.midX, r.midY - a.midY) > 0.22,
            r.width / w < 0.37
          {
            extra = r
          }
        }
        add(
          extra == nil ? .pair : .trio, dest,
          2.7 + min(1.1, Double(travel) * 0.6) + (extra == nil ? 0 : 0.6), b,
          vertical: false, reverse: reverse, extra: extra)
        lastSplit = i
      } else if take == .accent || travel > 0.84
        || (overlap > 0.55 && abs(log(current.width / dest.width)) > 0.35)
      {
        add(.punch, dest, 1.18, b, from: focus(b, 0.53))
      } else {
        add(.pan, dest, 1.5 + min(1.9, Double(travel) * 1.8), b)
      }
    }
    if take == .accent {
      for (part,shot) in scene.inspectionShots(ratio:q,minimumWidth:minimumWidth) {
        add(.pan,shot,1.85,part)
        add(.still,shot,0.48,part)
      }
    }
    let zoom = scale(final)
    if take == .original && path.count == 1 && zoom > 2.18 && final.width * final.height < 0.08 {
      add(.punch, focus(final, 0.85), 1.08, final, from: focus(final, 0.74))
    }
    var end = focus(final, 1)
    if let pose = scene.poseCrop, scene.linkNames.isEmpty, pose.contains(final), !scene.isDetail(final) {
      end = crop(pose, max(1 / base, min(ceiling / base, w / pose.width, h / pose.height)))
    }
    if scene.interactions.count < 2 { end = scene.contextFrame(end, ratio: q, aspect: imageAspect) }
    if take == .accent && current == end {
      add(.land, end, 1.9, final, from: crop(final, 1.14))
    } else if current == end && comic != nil && !scene.isDetail(final) {
      // Even a broad target can breathe into a wider, protected ending.
      let wide = crop(final, max(1 / base, 0.92))
      if wide != end { add(.land, wide, 2.4, final) }
    } else if end != current {
      add(.land, end, 2.1 + min(1.6, Double(log(current.width / end.width)) * 3), final)
    }
    if beats.count == 1 && current == start {
      beats.removeAll()
      cuts = [0]
      add(.establish, start, 4.7, final, from: crop(final, 1.12))
    }
  }

  package struct Rhythm {
    package var move = 1.4
    package var pause = 0.3
    package var strength = 0.8
  }
  package enum Phase: String { case explore, build, peak, rest, guide }
  package var phase: Phase = .explore
  package var history: [Beat] = []
  package var denseCount = 0
  package var transitions: [Kind] = []
  package var rhythm = Rhythm()
  package mutating func remember() {
    // A follow-up pan is part of the same phrase.
    if let primary = beats.first(where: { Self.splits.contains($0.kind) }) ?? beats.first {
      transitions.append(primary.kind)
    }
    for beat in beats {
      if beat.kind != .still { history.append(beat) }
    }
    transitions = Array(transitions.suffix(24))
    history = Array(history.suffix(6))
  }
  // A manual shot takes precedence for one phrase, then enters the same history.
  package mutating func guide(_ crop: CGRect, subject: CGRect, widen: Bool = false) {
    remember()
    sequence = nil
    assignments.removeAll()
    inserts.removeAll()
    decision = "Manual focus"
    phase = .guide
    let length = 2.1 + min(1.6, rhythm.pause)
    let w = min(max(1, ratio), max(minimumWidth, crop.width * (widen ? 1.09 : 0.91)))
    let h = w / ratio
    let cx = crop.midX * 0.78 + subject.midX * 0.22
    let cy = crop.midY * 0.78 + subject.midY * 0.22
    let end = CGRect(
      x: w > 1 ? (1 - w) / 2 : max(0, min(1 - w, cx - w / 2)),
      y: h > 1 ? (1 - h) / 2 : max(0, min(1 - h, cy - h / 2)), width: w, height: h)
    beats = [
      Beat(
        kind: .land, start: 0, duration: length, from: crop, to: end, vertical: false,
        reverse: false, extra: nil, subject: subject, outgoing: subject)
    ]
    cuts = [0, length]
  }

  // A continuation starts on the exact resting crop of the preceding edit.
  // Only this phrase and the catalog survive. No frame history or timers.
  package mutating func continueFrom(
    _ previous: Beat, index: Int, regions: [CGRect], limit: Int,
    layout: Int, flip: Bool, profile: Double
  ) {
    let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    let options = regions.isEmpty ? [full] : regions
    remember()
    let energetic = pace == 2 || (rhythm.move < 1.25 && rhythm.strength > 0.68 && pace != 1)
    let cycle: [Phase] =
      energetic
      ? [.explore, .build, .peak, .peak, .rest]
      : [.explore, .build, .build, .peak, .rest, .explore]
    phase = cycle[index % cycle.count]
    if scene.emphasis != .wide, phase == .peak, !scene.inspection.isEmpty,
       !history.suffix(4).contains(where: { scene.inspection.contains($0.subject) }) {
      var shots = scene.inspectionShots(ratio:ratio,minimumWidth:minimumWidth)
      if !shots.isEmpty {
        if (index / cycle.count) % 2 == 1 { shots.reverse() }
        beats = []
        cuts = [0]
        denseCount = 0
        sequence = nil
        decision = "Detail study"
        var prior = previous
        for (part,shot) in shots {
          func append(_ kind: Kind, _ duration: Double) {
            let start = cuts.last!
            prior = Beat(kind:kind,start:start,duration:duration,from:prior.to,to:shot,vertical:false,
                         reverse:false,extra:nil,subject:part,outgoing:prior.subject)
            beats.append(prior)
            cuts.append(start+duration)
          }
          append(.pan,Self.duration(.pan,rhythm.move,prior.to,shot))
          if rhythm.pause > 0 { append(.still,rhythm.pause) }
        }
        return
      }
    }
    // Every other cycle, show the relationship before the accent,
    // leaving the next beat free to resolve on a face.
    let reaction =
      scene.roles.contains(.link) && scene.roles.contains(.face) && (index / cycle.count) % 2 == 1
    let leadIn = phase == .build && cycle[(index + 1) % cycle.count] == .peak
    let other = options.filter { $0 != previous.subject }
    let pool = other.isEmpty ? options : other
    func score(_ r: CGRect) -> CGFloat {
      let recent = history.reversed().firstIndex { b in
        b.subject == r || hypot(b.subject.midX - r.midX, b.subject.midY - r.midY) < 0.08
      }
      let age =
        recent.map { history.reversed().distance(from: history.reversed().startIndex, to: $0) } ?? 7
      let distance = hypot(previous.subject.midX - r.midX, previous.subject.midY - r.midY)
      let affinity: CGFloat = phase == .peak ? distance : -abs(distance - 0.32)
      let anchor: CGFloat = r == options[0] && phase == .peak ? 1.1 : 0
      let role = scene.role(r)
      let prior = scene.role(previous.subject)
      var story: CGFloat = 0
      if role == .link {
        let fresh = !history.suffix(3).contains { scene.role($0.subject) == .link }
        story = fresh ? (phase == .peak ? 3 : 1.2) : -1.0
      }
      if role == .face {
        if prior == .link { story = 3 } else if prior == .face || phase == .explore { story = 1.6 }
      }
      if reaction {
        if leadIn && role == .link { story += 8 }
        if phase == .peak && role == .face { story += 5 }
        if phase == .peak && role == .link { story -= 3 }
      }
      if role == .reverse && !scene.roles.contains(.face) && phase == .peak { story = 2 }
      // Reward a reveal beyond the current crop on exploration beats.
      if phase == .explore && !previous.to.contains(CGPoint(x: r.midX, y: r.midY)) { story += 1.5 }
      if scene.contact == r && phase == .build { story += 2 }
      if scene.poseCrop != nil && r == options.first && phase == .peak { story += 1.5 }
      switch scene.emphasis {
      case .wide: if r == scene.semantic { story += 4 }
      case .detail: if role == .detail || role == .reverse { story += 4 }
      case .contrast: story += min(4, distance * 7) + (prior == role ? 0 : 2)
      case .narrative: break
      }
      return CGFloat(age) + affinity + anchor + story
    }
    let target = pool.max { score($0) < score($1) }!
    let extra = options.filter { $0 != previous.subject && $0 != target }.max {
      score($0) < score($1)
    }
    let dx = target.midX - previous.subject.midX
    let dy = target.midY - previous.subject.midY
    let vertical = abs(dy) * ratio > abs(dx)
    let reverse = ((vertical ? dy : dx) < 0) != flip
    let unit = max(1, ratio)
    let role = scene.role(target)
    let dialogue = role == .face && scene.role(previous.subject) == .face
    let linked = role == .link || scene.role(previous.subject) == .link
    let cadence: Double =
      phase == .rest ? 1 : role == .link ? 1.26 : dialogue ? 0.91 : scene.portraitOnly ? 1.14 : 1
    let pulse: Double =
      phase == .peak ? 0.60 : phase == .rest ? 1.17 : phase == .explore ? 1.03 : 0.86
    let crossing = hypot(dx * photoAspect, dy) / hypot(photoAspect, 1)
    let contactBeat = scene.contact != nil && (scene.contact == target || linked)
    let breathe: Double = contactBeat ? 1.15 : crossing > 0.38 ? 1.12 : 1
    let clock =
      (phase == .peak ? 1 / sqrt(Double(scene.boost)) : 1) * breathe
      * (pace == 1 ? 1.12 : pace == 2 ? 0.85 : 1.0) * sqrt(profile) * cadence * pulse
      * min(1.28, max(0.79, pow(max(0.2, rhythm.move) / 1.4, 0.25)))
    montagePanels = min(3, limit)
    if scene.emphasis != .wide && scene.emphasis != .detail && sequencePlan(previous, index: index, limit: limit, layout: layout, clock: clock, flip: flip)
    {
      return
    }
    let last = previous.to
    func view(_ point: CGRect, _ magnification: CGFloat) -> CGRect {
      let w = max(minimumWidth, unit / magnification)
      let h = w / ratio
      return CGRect(
        x: w > 1 ? (1 - w) / 2 : min(1 - w, max(0, point.midX - w / 2)),
        y: h > 1 ? (1 - h) / 2 : min(1 - h, max(0, point.midY - h / 2)), width: w, height: h)
    }
    let occupancy: CGFloat = scene.emphasis == .detail ? 0.90 : scene.emphasis == .wide ? 0.54 : 0.71
    let fit = min(
      (scene.emphasis == .detail ? 2.95 : 2.25) * scene.boost,
      max(1.09, occupancy * unit / max(target.width, ratio * target.height)))
    let desired = view(target, fit)
    let wide = view(target.union(previous.subject), 1.03)
    let available = options.count
    // Stable choices when revisiting a scene, different timing across photos.
    let seed = Int(target.midX * 821 + target.midY * 329 + ratio * 137) + index * 197
    let recent = Array(transitions.reversed())
    let gap = recent.prefix { !Self.splits.contains($0) }.count
    var layouts: [Kind] = []
    if limit >= 2 && !regions.isEmpty {
      if layout == 0 {
        if scene.body != nil || (limit >= 3 && scene.panelDetails.count >= 2) {
          layouts.append(.figure)
        }
        layouts.append(.context)
        if limit >= 3 && (available == 1 || portrait || target.width < 0.52) {
          layouts.append(.window)
        } else if available == 1 {
          layouts.append(.pair)
        }
      }
      if available > 1 {
        if layout == 1 {
          layouts = [.stack]
        } else {
          layouts.append(.pair)
          if layout == 0 {
            layouts.append(.relay)
            if limit >= 3 { layouts.append(.fold) }
          }
          if limit >= 3, let more = extra, layout != 3 {
            layouts.append(.sidebar)
            if layout == 0 {
              layouts.append(.turn)
              if max(more.width, target.width, previous.subject.width) / unit < 0.38 {
                layouts.append(.trio)
              }
            }
          }
        }
      }
    }
    let spacing: Int
    switch scene.emphasis {
    case .wide: spacing = 4
    case .detail: spacing = 3
    case .contrast: spacing = available > 1 ? 0 : 2
    case .narrative: spacing = available == 1 ? 3 : (energetic || seed % 3 != 0 ? 1 : 2)
    }
    let split = !layouts.isEmpty && phase != .rest && gap >= spacing
    var choices: [Kind]
    switch phase {
    case .explore: choices = [.orbit, .pan, .bridge]
    case .build: choices = [.bridge, .pan, .orbit, .match]
    case .peak: choices = [.match, .orbit, .pan]
    case .rest, .guide: choices = [.land, .pan]
    }
    if split { choices = layouts }
    let bodyAspect = scene.body.map { $0.width * photoAspect / $0.height } ?? 1
    let figureFit = bodyAspect < 0.54 || bodyAspect > 1.45 ? 6 : 1
    let jointCue = scene.contact == target || scene.contact == previous.subject
    func weight(_ k: Kind) -> Int {
      let age = recent.firstIndex(of: k) ?? 25
      let slot = choices.firstIndex(of: k)! + 3
      let jitter = ((seed * slot * 29 + slot * slot * 13) % 107) % 15
      let bonus =
        (portrait && k == .trio) || (vertical && k == .turn) || (phase == .peak && k == .match)
      var fit = k == .figure && !recent.contains(.figure) ? figureFit : 0
      if scene.emphasis == .wide && [.pan,.land].contains(k) { fit += 25 }
      if scene.emphasis == .detail && [.orbit,.window].contains(k) { fit += 20 }
      if scene.emphasis == .contrast && [.fold,.relay,.match,.turn].contains(k) { fit += 20 }
      if contactBeat && k == .bridge { fit += 14 }
      if crossing > 0.38 && k == .match { fit -= 12 }
      if jointCue && k == .context { fit += 11 }
      if linked && [.context, .fold, .sidebar].contains(k) { fit += 13 }
      if dialogue && [.pair, .relay].contains(k) { fit += 16 }
      if scene.portraitOnly && [.window, .orbit].contains(k) { fit += 10 }
      if abs(dx) > 0.38 && k == .pan { fit += 7 }
      if layout == 0, let grammar = scene.action?.grammar {
        let preferred: [Kind] = switch grammar {
        case .dialogue: [.bridge,.pair,.context]
        case .exchange: [.match,.relay,.pan]
        case .parallel: [.pair,.fold,.trio]
        case .progression: [.pan,.figure,.turn]
        case .cadence: [.orbit,.window,.relay]
        case .accent: [.match,.sidebar,.turn]
        case .observation: [.pan,.context,.figure]
        }
        if preferred.contains(k) { fit += 10 }
      }
      return fit + min(age, split ? 15 : 5) * 4 + jitter + (bonus ? 5 : 0)
    }
    let density = Self.interests(scene, aspect: photoAspect).count
    denseCount =
      split && layout == 0 && limit > 3 && density >= 3 && index % 5 == 2
        && !recent.prefix(3).contains(.figure) ? min(limit, density + 1) : 0
    let kind: Kind = denseCount > 0 ? .figure : choices.max { weight($0) < weight($1) }!
    if kind == .figure && denseCount == 0 && limit >= 3 {
      denseCount = min(3, Self.autoCount(scene, aspect: photoAspect))
      if denseCount < 3 { denseCount = 0 }
    }
    let third =
      limit >= 3 && kind != .pair
      ? (kind == .figure ? extra ?? (available > 1 ? previous.subject : nil) : extra) : nil
    let age = recent.firstIndex(of: kind).map { "repeat after " + String($0 + 1) } ?? "new"
    let motive: String
    if denseCount > 0 {
      motive = "Distinct subjects · panels " + String(denseCount)
    } else if kind == .figure {
      motive =
        recent.contains(.figure) ? "figure orientation" : "figure orientation +" + String(figureFit)
    } else if contactBeat && kind == .bridge {
      motive = "wide link +14"
    } else if jointCue && kind == .context {
      motive = "near hands +11"
    } else if linked && [.context, .fold, .sidebar].contains(kind) {
      motive = "link +13"
    } else if dialogue && [.pair, .relay].contains(kind) {
      motive = "two faces +16"
    } else if scene.portraitOnly && [.window, .orbit].contains(kind) {
      motive = "portrait +10"
    } else if abs(dx) > 0.38 && kind == .pan {
      motive = "horizontal spread +7"
    } else {
      motive =
        phase.rawValue + (split ? " · collage turn" : (limit == 1 ? " · single shot" : " · rest"))
    }
    let rank = choices.sorted { weight($0) > weight($1) }.map {
      $0.rawValue + " " + String(weight($0))
    }
    let targetReason =
      role == .link
      ? "joint subject" : role == .face ? "face" : role == .reverse ? "angle" : "detail"
    let targetScore = String(format: "%.1f", Double(score(target)))
    let tempoNote = String(format: "%.2f× time", clock)
    let cue = contactBeat ? " · contact" : crossing > 0.38 ? " · long sweep" : ""
    decision =
      targetReason + " " + targetScore + " · " + motive + " · " + tempoNote + cue + " · " + age
      + " · " + rank.joined(separator: " / ")
    let intensity = CGFloat(rhythm.strength)
    let strength: CGFloat =
      phase == .peak ? 1.31 + 0.86 * intensity : phase == .build ? 1.21 + 0.42 * intensity : 1.16
    var arrival = view(target, min(fit, strength * (phase == .peak ? scene.boost : 1)))
    if available == 1 {
      let axis: CGFloat = (index / 2) % 2 == 0 ? -1 : 1
      let point = CGRect(
        x: target.midX + axis * 0.105, y: target.midY - axis * 0.07, width: 0, height: 0)
      arrival = view(point, regions.isEmpty ? min(1.28, strength) : min(max(1.15, fit), strength))
    }
    if phase == .rest {
      arrival = wide
    } else {
      let alternate = view(target, min(fit, max(1.07, strength * 0.78)))
      // Similar subjects can resolve to indistinguishable crops near an edge.
      func novelty(_ crop: CGRect) -> CGFloat {
        var score = CGFloat.infinity
        for old in history.suffix(4) {
          let r = old.to
          score = min(
            score, hypot(crop.midX - r.midX, crop.midY - r.midY) + abs(log(crop.width / r.width)))
        }
        return score
      }
      if novelty(arrival) < 0.10 && novelty(alternate) > novelty(arrival) + 0.06 {
        arrival = alternate
      }
    }
    let delta =
      abs(log(arrival.width / last.width))
      + hypot(arrival.midX - last.midX, arrival.midY - last.midY)
    if delta < 0.075 {
      arrival = view(target, unit / last.width < 1.25 ? 1.30 : 1.01)
    }
    if scene.poseCrop != nil && target == options.first && scene.linkNames.isEmpty && phase != .rest
    {
      arrival = view(target, min(fit, strength))
    }
    if scene.emphasis == .detail && phase != .rest {
      arrival = view(target, fit)
    } else if scene.emphasis == .contrast && phase == .explore {
      arrival = wide
    } else if scene.isDetail(target) && phase == .peak && (scene.pixelRoom ?? 0) > 2.35 {
      let protected = 0.92 * unit / max(target.width, ratio * target.height)
      arrival = view(target, max(1,min(scene.ceiling(2.35), protected)))
    } else if role == .link && phase != .rest {
      arrival = view(target, min(fit, max(1.12, strength)))
    }
    beats = []
    cuts = [0]
    func append(
      _ type: Kind, _ dest: CGRect, _ seconds: Double, _ source: CGRect, _ outgoing: CGRect
    ) {
      let start = cuts.last!
      let length = Self.duration(type, seconds * clock, source, dest)
      beats.append(
        Beat(
          kind: type, start: start, duration: length, from: source, to: dest,
          vertical: type == .stack,
          reverse: kind == .context ? (index / 2) % 2 == 0 : reverse, extra: third, subject: target,
          outgoing: outgoing))
      cuts.append(start + length)
    }
    let duration: Double
    switch kind {
    case .bridge: duration = 3.85
    case .match: duration = 2.18
    case .orbit: duration = 3.2
    case .strip: duration = third == nil ? 2.15 : 3.15
    case .assemble, .duplex: duration = 2.8
    case .turn, .fold, .sidebar, .trio: duration = 4.9
    case .context: duration = 4.25
    case .relay: duration = 6.8
    case .pan: duration = 2.9
    default: duration = 3.5
    }
    append(kind, arrival, duration, last, previous.subject)
    if phase == .rest {
      append(.still, arrival, min(1.7, 0.38 + rhythm.pause * 0.75) / clock, arrival, target)
    } else if scene.emphasis == .detail && rhythm.pause > 0 && !split {
      append(.still, arrival, rhythm.pause / clock, arrival, target)
    } else if (role == .link || (role == .face && reaction)) && phase == .peak {
      append(.still, arrival, min(1.2, 0.28 + rhythm.pause) / clock, arrival, target)
    } else if phase == .build && available > 1 && !split && role != .link {
      let finish = abs(desired.width - arrival.width) < 0.06 ? wide : desired
      if abs(finish.width - arrival.width) > 0.04
        || hypot(finish.midX - arrival.midX, finish.midY - arrival.midY) > 0.045
      {
        append(
          .pan, finish, 1.45 + min(1.0, Double(abs(log(arrival.width / finish.width)))), arrival,
          target)
      }
    }
  }

  // The same geometry serves a held composition, a photo preview and a moving shot.
  package static func interests(_ s: Scene, aspect: CGFloat) -> [CGRect] {
    var result = [CGRect]()
    let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    var cues = s.interactions.map(\.frame) + [s.contact].compactMap { $0 }
    cues += s.targets.filter { s.role($0) == .link || s.role($0) == .face }
    for i in [0, 13, 14] {
      for pose in s.skeletons {
        guard let point = pose[i] else { continue }
        let radius: CGFloat = i == 0 ? 0.13 : 0.105
        cues.append(
          CGRect(
            x: point.x - radius / aspect, y: point.y - radius, width: 2 * radius / aspect,
            height: 2 * radius
          ).intersection(full))
      }
    }
    for r in cues + s.members + s.targets {
      guard r.width > 0, r.height > 0, !s.isIsolatedHand(r) else { continue }
      guard
        result.allSatisfy({
          hypot(($0.midX - r.midX) * aspect, $0.midY - r.midY) > 0.15 * min(1, aspect)
        })
      else { continue }
      result.append(r)
      if result.count == 4 { break }
    }
    return result
  }
  // Collage-only suggestions never enter the primary or final-shot queues.
  package static func panelTargets(
    _ s: Scene, aspect: CGFloat, lead: CGRect, variant: Int, slots: Int
  ) -> [CGRect] {
    guard slots > 0 else { return [] }
    var result = [CGRect]()
    func similar(_ a: CGRect, _ b: CGRect) -> Bool {
      let common = a.intersection(b)
      let area = common.isNull ? 0 : common.width * common.height
      let larger = max(a.width * a.height, b.width * b.height)
      return area > larger * 0.62
        || (hypot((a.midX - b.midX) * aspect, a.midY - b.midY) < 0.075 * min(1, aspect)
          && min(a.width * a.height, b.width * b.height) > 0.42 * larger)
    }
    func offer(_ choices: [CGRect], rotate: Bool = true) {
      guard !choices.isEmpty, result.count < slots else { return }
      let shift = rotate ? variant % choices.count : 0
      for r in choices.dropFirst(shift) + choices.prefix(shift) where result.count < slots {
        guard r.width > 0, r.height > 0, !similar(r, lead),
          !result.contains(where: { similar(r, $0) })
        else { continue }
        result.append(r)
      }
    }
    let preferred = s.panelDetails
    let remaining = (interests(s, aspect: aspect) + s.targets).filter { r in
      !s.reserve.contains(where: { similar($0, r) })
        && !s.interactions.contains(where: { $0.frame == r })
    }
    let groups = s.interactions.map(\.frame).filter { !similar($0, lead) }
    let distinct = remaining.filter { r in
      !preferred.contains(where: { similar($0, r) }) && !similar(lead, r)
    }
    let context = distinct.filter { s.role($0) == .face || $0 == s.contact }
    // The default rail balances context and a close-up. Later takes
    // can dedicate both inserts to details or favour the wider scene.
    switch variant % 3 {
    case 0:
      offer(Array(groups.prefix(1)), rotate: false)
      if slots == 1 && s.role(lead) == .detail { offer(context) }
      offer(Array(preferred.filter { !similar(lead, $0) }.prefix(1)))
      offer(context)
      offer(groups)
      offer(distinct)
    case 1: offer(preferred)
    default:
      offer(context)
      offer(groups)
      offer(Array(distinct.prefix(1)))
    }
    offer(preferred)
    offer(groups)
    offer(remaining)
    offer(s.reserve)
    return result
  }
  package static func seam(_ amount: CGFloat, _ height: CGFloat, _ base: CGFloat) -> CGFloat {
    let original = min(48, base * height)
    return amount <= 48
      ? min(amount, original) : min(height * 0.105, original + (amount - 48) * 0.65)
  }

  /// The mask samples beyond internal seams, including the curved displacement.
  /// Remove discretionary padding before that region exposes reflected pixels.
  package static func panelCrop(_ subject: CGRect, width requested: CGFloat, minimum: CGFloat = 0,
                                panel: CGRect, viewport: CGSize, aspect: CGFloat, feather: CGFloat) -> CGRect {
    let q = panel.width/panel.height/aspect
    let edge = min(abs(feather),min(viewport.width,viewport.height)*0.12) * (feather < 0 ? 1.64 : 1)
    let left = panel.minX > 0.01 ? edge/panel.width : 0
    let right = panel.maxX < viewport.width-0.01 ? edge/panel.width : 0
    let top = panel.minY > 0.01 ? edge/panel.height : 0
    let bottom = panel.maxY < viewport.height-0.01 ? edge/panel.height : 0
    let cover = min(1/(1+left+right),q/(1+top+bottom))
    let fit = max(subject.width,subject.height*q)
    let w = max(minimum,min(requested,max(cover,fit))), h = w/q
    func origin(_ center: CGFloat, _ length: CGFloat, _ subjectMin: CGFloat, _ subjectMax: CGFloat,
                _ near: CGFloat, _ far: CGFloat) -> CGFloat {
      guard length < 1 else { return (1-length)/2 }
      let lo = max(near*length, min(subjectMax-length, subjectMin))
      let hi = min(1-length-far*length, max(subjectMax-length, subjectMin))
      if lo <= hi { return min(hi,max(lo,center-length/2)) }
      return min(1-length,max(0,center-length/2))
    }
    return CGRect(x:origin(subject.midX,w,subject.minX,subject.maxX,left,right),
                  y:origin(subject.midY,h,subject.minY,subject.maxY,top,bottom),width:w,height:h)
  }
  package static func autoCount(_ s: Scene, aspect: CGFloat) -> Int {
    let lead =
      s.anchor ?? s.interactions.first?.frame ?? s.body
      ?? s.targets.reduce(CGRect.null) { $0.union($1) }
    let pts = panelTargets(
      s, aspect: aspect, lead: lead.isNull ? .zero : lead,
      variant: s.variant, slots: 4)
    if s.emphasis == .wide { return pts.count >= 2 ? 2 : 1 }
    if s.emphasis == .detail { return pts.isEmpty && s.body == nil ? 1 : 2 }
    // Extra windows need spatially distinct evidence and enough source pixels.
    if pts.count >= 3, (s.pixelRoom ?? 2) >= 1.5 {
      var spread = [CGRect]()
      for p in pts where spread.allSatisfy({ hypot(($0.midX-p.midX)*aspect, $0.midY-p.midY) > 0.22 }) {
        spread.append(p)
      }
      if spread.count >= 3 { return min(5, spread.count + 1) }
    }
    if pts.count >= 2 { return 3 }
    if !s.insets.isEmpty && (s.pixelRoom ?? 1) >= 2 {
      return s.body == nil && pts.isEmpty ? 2 : 3
    }
    if let body = s.body, !lead.isNull, body.contains(lead),
       lead.width * lead.height < 0.55 * body.width * body.height {
      return pts.isEmpty ? 2 : 3
    }
    return pts.isEmpty ? 1 : 2
  }

  // Compare the aspect of each source subject with its proposed cell. A taller pair
  // generally wants a side rail. A wide group may fit better above two details.
  private static func division(
    lead: CGRect, details: [CGRect], aspect: CGFloat,
    size: CGSize, count: Int, variant: Int
  ) -> (band: Bool, share: CGFloat) {
    let screen = size.width / size.height
    func shape(_ r: CGRect) -> CGFloat {
      min(4, max(0.25, aspect * r.width / max(0.001, r.height)))
    }
    let hero = shape(lead)
    let a = details.first.map(shape) ?? 1
    let b = details.count > 1 ? shape(details[1]) : a
    let shift: CGFloat = [0, 0.055, -0.045, 0.025, -0.025, 0.075][variant % 6]
    func candidate(_ band: Bool) -> (CGFloat, CGFloat) {
      let screenRatio = band ? 1 / screen : screen
      let subjectRatio = band ? 1 / hero : hero
      let railRatio = (band ? 1 / a + 1 / b : a + b) / (count == 2 ? 2 : 4)
      let natural = railRatio / (subjectRatio + railRatio)
      let share = min(0.46, max(0.26, 0.20 + 0.38 * natural + shift))
      let loss =
        abs(log(screenRatio * (1 - share) / subjectRatio)) + 0.65
        * abs(log(screenRatio * share / railRatio))
      return (share, loss)
    }
    let side = candidate(false)
    if count <= 3 && hero > 1.28 {
      let band = candidate(true)
      if band.1 < side.1 + (variant % 3 == 2 ? 0.48 : -0.12) { return (true, band.0) }
    }
    return (false, count > 3 ? max(0.38, side.0) : side.0)
  }

  // The lead panel yields space to a rail. In a dense layout the rail
  // forks into two columns. All cells borrow their pixels from one texture.
  package static func mosaic(
    _ s: Scene, _ aspect: CGFloat, _ size: CGSize, _ count: Int, _ flip: Bool,
    _ amount: CGFloat, _ main: CGRect?, _ second: CGRect?, _ feather: CGFloat
  ) -> [SIMD4<Float>] {
    typealias V = SIMD4<Float>
    var u = Array(repeating: V.zero, count: 11)
    var n = 0
    let q = size.width / size.height / aspect
    let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    let body = s.body ?? s.targets.reduce(CGRect.null) { $0.union($1) }
    let choice = s.variant
    let lead = s.anchor ?? (body.isNull ? full : body)
    var pts = panelTargets(s, aspect: aspect, lead: lead, variant: choice, slots: count - 1)
    // Give the largest cell the subject, and reserve a smaller cell for orientation.
    let overview = main == nil && s.anchor != nil && !body.isNull && body.contains(lead)
      && body.width * body.height > lead.width * lead.height * 1.4
    if overview {
      pts.removeAll { $0 == body || $0 == lead }
      pts.insert(body, at: 0)
      pts = Array(pts.prefix(count - 1))
    }
    if let second, pts.count < count - 1 && second != lead && !pts.contains(second) {
      pts.append(second)
    }
    let closeUp =
      lead.width * lead.height > 0.44
      || (s.targets.first.map { $0.width > 0.67 || $0.height > 0.72 } ?? false)
    let fine = closeUp && count >= 3
    let frozen = s.layout.count == count ? s.layout.first : nil
    let division: (band: Bool, share: CGFloat)
    if let frozen {
      let band = frozen.width > 0.999
      division = (band, 1 - (band ? frozen.height : frozen.width))
    } else {
      division = Self.division(
        lead: lead, details: pts, aspect: aspect, size: size, count: count, variant: choice)
    }
    let band = division.band
    let rail = amount * division.share
    let left = frozen.map { (band ? $0.minY : $0.minX) > 0.001 }
      ?? ((flip != (lead.midX > 0.55)) != (choice % 2 == 1))
    func cell(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGRect, _ hero: Bool) {
      let a = left ? 1 - x - w : x
      let b =
        band ? CGRect(x: y, y: a, width: h, height: w) : CGRect(x: a, y: y, width: w, height: h)
      guard b.width * size.width > 0.001, b.height * size.height > 0.001 else { return }
      let fill = min(1 / b.width, q / b.height)
      let fit = max(r.width / b.width, r.height * q / b.height)
      let detail = s.isDetail(r) && (s.pixelRoom ?? 0) > 2.35
      var scale = min(fill, max(max(1, q) / s.ceiling(2.35), fit * (detail ? 1.035 : hero ? 1.05 : 1.18)))
      let protected =
        s.protectedDetails.contains(r) || s.interactions.contains(where: { $0.frame == r })
        || s.role(r) == .face
      if !hero && fine && !detail {
        scale = min(fill, max(max(1, q) / s.ceiling(3.6), fit * 1.10))
      }
      if !hero && overview && r == body {
        scale = max(scale, min(fit, fill * 1.15))
      } else if !hero && protected {
        scale = max(scale, fit)
      } else if !hero && count > 2 {
        scale = min(scale, fill * 0.79)
      }
      var c = r
      if hero, let main {
        c = main
        scale = main.width + (min(fill, main.width) - main.width) * amount
      }
      if main == nil && s.anchor != nil
        && (hero || s.interactions.contains(where: { $0.frame == r }))
      {
        scale = max(scale, s.paired.contains(r) ? fit : min(fit, max(1, q)))
      }
      let cw = scale * b.width
      let ch = scale * b.height / q
      func origin(_ v: CGFloat, _ width: CGFloat) -> CGFloat {
        width >= 1 ? (1 - width) / 2 : min(1 - width, max(0, v - width / 2))
      }
      n += 1
      u[n] = V(
        Float(b.minX * size.width), Float(b.minY * size.height), Float(b.width * size.width),
        Float(b.height * size.height))
      if main == nil && count > 1 {
        let pixels = CGRect(x:b.minX*size.width,y:b.minY*size.height,width:b.width*size.width,height:b.height*size.height)
        let crop = panelCrop(c,width:cw,panel:pixels,viewport:size,aspect:aspect,feather:feather)
        u[n+5] = V(Float(crop.minX),Float(crop.minY),Float(crop.width),Float(crop.height))
      } else {
        u[n + 5] = V(Float(origin(c.midX, cw)), Float(origin(c.midY, ch)), Float(cw), Float(ch))
      }
    }
    cell(0, 0, 1 - rail, 1, lead, true)
    if fine && pts.count < count - 1 {
      let patches: [(CGFloat, CGFloat)] = [(0.32, 0.3), (0.68, 0.7), (0.68, 0.3), (0.32, 0.7)]
      for i in patches.indices where pts.count < count - 1 {
        let (x, y) = patches[(i + choice) % patches.count]
        let c = CGPoint(x: lead.minX + x * lead.width, y: lead.minY + y * lead.height)
        let patch = CGRect(x: c.x - 0.10, y: c.y - 0.10, width: 0.20, height: 0.20).intersection(
          full)
        if !patch.isEmpty && !pts.contains(where: { hypot($0.midX - c.x, $0.midY - c.y) < 0.13 }) {
          pts.append(patch)
        }
      }
    }
    for (x, y) in [(0.25, 0.32), (0.75, 0.67), (0.74, 0.26), (0.25, 0.74), (0.5, 0.5)]
    where pts.count < count - 1 {
      if pts.allSatisfy({ hypot($0.midX - x, $0.midY - y) > 0.16 }) {
        pts.append(CGRect(x: x - 0.15, y: y - 0.15, width: 0.3, height: 0.3))
      }
    }
    while pts.count < count - 1 { pts.append(lead) }
    let x = 1 - rail
    if count == 2 {
      cell(x, 0, rail, 1, pts[0], false)
    } else if count == 3 {
      let pair = pts.prefix(2).sorted { band ? $0.midX < $1.midX : $0.midY < $1.midY }
      func span(_ r: CGRect) -> CGFloat {
        band ? r.width / max(0.001, r.height) : r.height / max(0.001, r.width)
      }
      let cut = frozen == nil ? max(0.32, min(0.68, span(pair[0]) / (span(pair[0]) + span(pair[1]))))
        : (band ? s.layout[1].width : s.layout[1].height)
      cell(x, 0, rail, cut, pair[0], false)
      cell(x, cut, rail, 1 - cut, pair[1], false)
    } else {
      let cut: CGFloat = count == 4 ? 0.56 : 0.48
      func row(_ y: CGFloat, _ height: CGFloat, _ l: CGRect, _ r: CGRect, _ preferred: CGFloat) {
        // Protect both subjects by moving the seam before using reflected overscan.
        let lo = l.width * height / q
        let hi = rail - r.width * height / q
        let split = frozen == nil ? (lo <= hi ? min(hi, max(lo, rail * preferred)) : rail * preferred)
          : s.layout[y == 0 ? 1 : count - 2].width * amount
        cell(x, y, split, height, l, false)
        cell(x + split, y, rail - split, height, r, false)
      }
      if count == 4 {
        cell(x, 0, rail, cut, pts[0], false)
      } else {
        row(0, cut, pts[0], pts[1], 0.56)
      }
      row(cut, 1 - cut, pts[count - 3], pts[count - 2], 0.44)
    }
    // Reuse the allocation for the fully open figure. During entry the
    // insert reveals its centre without changing the scale at the seam.
    if n == count && s.plannedInserts.count == count - 1 && count > 1 {
      for i in 2...count {
        let r = s.plannedInserts[i-2]
        let w = band ? r.width : r.width * amount
        let h = band ? r.height * amount : r.height
        u[i+5] = V(Float(r.midX-w/2),Float(r.midY-h/2),Float(w),Float(h))
      }
    }
    u[0] = V(Float(size.width), Float(size.height), Float(feather), Float(n))
    return u
  }
  package static func grid(
    _ scene: Scene, aspect: CGFloat, size: CGSize, count: Int, smart: Bool, flip: Bool,
    amount: CGFloat = 1, main: CGRect? = nil, second: CGRect? = nil, feather: CGFloat
  ) -> [SIMD4<Float>] {
    var scene = scene
    if smart && count > 1 && main == nil && scene.anchor == nil && scene.pixelRoom != nil {
      scene.anchor = scene.closeLead(aspect:aspect,screen:size)
    }
    if smart && main == nil && scene.anchor == nil && !scene.interactions.isEmpty {
      scene.anchor = scene.interactions.first?.frame
    }
    if main == nil, count > 1, scene.anchor == nil, let body = scene.body,
       let subject = scene.semantic, body.contains(subject),
       subject.width * subject.height < body.width * body.height * 0.7 {
      scene.anchor = subject
    }
    if count > 3
      || (count > 1
        && (scene.pixelRoom != nil || !scene.protectedDetails.isEmpty || aspect >= 1 || scene.anchor != nil
          || scene.variant != 0))
    {
      return mosaic(scene, aspect, size, count, flip, amount, main, second, feather)
    }
    typealias V = SIMD4<Float>
    let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    let body = smart ? scene.body ?? full : full
    let horizontal = body.width * aspect > body.height * 1.16
    let screen = size.width / size.height
    let share = min(
      0.61,
      max(
        0.30,
        horizontal
          ? screen * body.height / (body.width * aspect)
          : body.width * aspect / body.height / screen))
    let fraction = count == 1 ? 0 : amount * share
    let split = count == 3 ? 0.50 * amount : 0
    var u = Array(repeating: V.zero, count: 11)
    var n = 0
    func tile(
      _ a: CGFloat, _ b: CGFloat, _ w: CGFloat, _ h: CGFloat, _ subject: CGRect,
      _ fixed: CGRect? = nil
    ) {
      let x = flip ? 1 - a - w : a
      let box =
        horizontal
        ? CGRect(x: b, y: x, width: h, height: w) : CGRect(x: x, y: b, width: w, height: h)
      guard box.width * size.width > 0.01, box.height * size.height > 0.01 else { return }
      let ratio = screen / aspect
      let fit = max(subject.width / box.width, subject.height * ratio / box.height)
      let scale = fixed?.width ?? max(max(1, ratio) / scene.ceiling(2.35), fit)
      let cw = scale * box.width
      let ch = scale * box.height / ratio
      let center = fixed ?? subject
      let cx = cw > 1 ? (1 - cw) / 2 : min(1 - cw, max(0, center.midX - cw / 2))
      let cy = ch > 1 ? (1 - ch) / 2 : min(1 - ch, max(0, center.midY - ch / 2))
      n += 1
      u[n] = V(
        Float(box.minX * size.width), Float(box.minY * size.height), Float(box.width * size.width),
        Float(box.height * size.height))
      u[n + 5] = V(Float(cx), Float(cy), Float(cw), Float(ch))
    }
    // Keep the reference camera fixed while the seam opens.
    let refScale =
      horizontal
      ? max(body.width, body.height * screen / aspect / share)
      : max(body.width / share, body.height * screen / aspect)
    let ref = CGRect(x: body.midX - refScale / 2, y: body.midY - 0.5, width: refScale, height: 1)
    var primary =
      smart
      ? scene.targets.first ?? body
      : count == 1 ? full : CGRect(x: 0.14, y: 0.17, width: 0.5, height: 0.5)
    if smart && count == 1 && scene.linkNames.isEmpty, let figure = scene.body {
      // Keep a margin for a partner in a wide solo view. When bodies
      // merge and no face is reliable, favour the shared silhouette.
      if !scene.isDetail(primary) && !scene.roles.contains(.face) && figure.height > 0.60
        && primary.height < 0.38 * figure.height
      {
        primary = CGRect(x: figure.minX, y: figure.minY, width: figure.width, height: figure.height)
      } else if scene.role(primary) == .face {
        let pad = max(0.055, primary.height * 0.28)
        primary = primary.insetBy(dx: -pad, dy: -pad).intersection(full)
      }
    }
    if smart && count == 1 && scene.linkNames.isEmpty, let pose = scene.poseOverview,
      pose.contains(primary), !scene.isDetail(primary)
    {
      primary = pose
    }
    if let anchor = scene.anchor { primary = anchor }
    let fallback =
      smart
      ? CGRect(
        x: body.minX + body.width * 0.21,
        y: body.minY + body.height * (primary.midY < body.midY ? 0.60 : 0.13),
        width: body.width * 0.58, height: body.height * 0.29)
      : CGRect(x: 0.42, y: 0.38, width: 0.48, height: 0.52)
    let detail = second ?? (smart ? scene.targets.dropFirst().first : nil) ?? fallback
    tile(0, 0, fraction, 1, body, ref)
    var framed = main
    if count == 1 && smart && scene.contextual && main == nil && scene.variant == 0 {
      let ratio = screen / aspect
      let base = max(max(1, ratio) / scene.ceiling(2.35), primary.width, primary.height * ratio)
      framed = scene.contextFrame(
        CGRect(
          x: primary.midX - base / 2, y: primary.midY - base / ratio / 2, width: base,
          height: base / ratio), ratio: ratio, aspect: aspect)
    }
    tile(fraction, 0, 1 - fraction, 1 - split, primary, framed)
    let q = screen / aspect
    let dw = max(
      max(1, q) / scene.ceiling(2.35),
      horizontal
        ? max(detail.width * 2, detail.height * q / (1 - share))
        : max(detail.width / (1 - share), detail.height * q * 2))
    tile(
      fraction, 1 - split, 1 - fraction, split, detail,
      CGRect(x: detail.midX - dw / 2, y: detail.midY - 0.5, width: dw, height: 1))
    u[0] = V(Float(size.width), Float(size.height), Float(feather), Float(n))
    return u
  }
  package func frame(_ time: Double, size: CGSize, softness: CGFloat, curved: Bool, zoom: CGFloat = 1) -> [SIMD4<
    Float
  >] {
    let source = beats.last(where: { time >= $0.start }) ?? beats[0]
    let beat = zoom == 1 ? source : Beat(
      kind:source.kind, start:source.start, duration:source.duration,
      from:scene.tunedShot(source.from,zoom:zoom), to:scene.tunedShot(source.to,zoom:zoom),
      vertical:source.vertical, reverse:source.reverse, extra:source.extra,
      subject:source.subject, outgoing:source.outgoing)
    let t = CGFloat(max(0, min(1, (time - beat.start) / beat.duration)))
    func ease(_ x: CGFloat) -> CGFloat {
      let p = max(0, min(1, x))
      return p * p * (3 - 2 * p)
    }
    func interpolate(_ a: CGRect, _ b: CGRect, _ s: CGFloat) -> CGRect {
      let w = a.width * pow(b.width / a.width, s)
      let h = w / ratio
      return CGRect(
        x: w > 1 ? (1 - w) / 2 : max(0, min(1 - w, a.midX + (b.midX - a.midX) * s - w / 2)),
        y: h > 1 ? (1 - h) / 2 : max(0, min(1 - h, a.midY + (b.midY - a.midY) * s - h / 2)),
        width: w, height: h)
    }
    var data = Array(repeating: SIMD4<Float>.zero, count: 11)
    var n = 0
    if let assigned = assignments[beat.start], t > 0, t < 1 {
      if assigned.count == 1 {
        let r = interpolate(beat.from, beat.to, ease(t))
        data[0] = SIMD4(Float(size.width), Float(size.height), 0, 1)
        data[1] = SIMD4(0, 0, Float(size.width), Float(size.height))
        data[6] = SIMD4(Float(r.minX),Float(r.minY),Float(r.width),Float(r.height))
        return data
      }
      // Reveal the validated crops from a registered subdivision of the
      // outgoing shot. Reassemble the destination before the next cut.
      let edge = Self.seam(softness, size.height, 0.03) * ease(t/0.2) * ease((1-t)/0.2)
      data[0] = SIMD4(Float(size.width), Float(size.height), Float(curved ? -edge : edge), Float(assigned.count))
      for (i, panel) in assigned.enumerated() {
        let b = panel.box
        let shot = t < 0.5 ? beat.from : beat.to
        let registered = CGRect(x: shot.minX + b.minX * shot.width, y: shot.minY + b.minY * shot.height,
                                width: b.width * shot.width, height: b.height * shot.height)
        let delay = CGFloat(i) * 0.035
        let f = ease((min(t,1-t) - delay) / 0.28)
        let w = registered.width * pow(panel.crop.width / registered.width, f)
        let h = registered.height * pow(panel.crop.height / registered.height, f)
        let x = registered.midX + (panel.crop.midX - registered.midX) * f
        let y = registered.midY + (panel.crop.midY - registered.midY) * f
        data[i+1] = SIMD4(Float(b.minX * size.width), Float(b.minY * size.height),
                          Float(b.width * size.width), Float(b.height * size.height))
        data[i+6] = SIMD4(Float(x-w/2), Float(y-h/2), Float(w), Float(h))
      }
      return data
    }
    // Each moving edge translates its neighbour's optical centre.
    // Keep the same image aspect and widen just enough for the subject.
    func panel(_ lo: CGFloat, _ hi: CGFloat, _ shot: CGRect, _ subject: CGRect? = nil) {
      let v = beat.vertical
      let l = beat.reverse ? 1 - hi : lo
      let r = beat.reverse ? 1 - lo : hi
      let span = r - l
      guard span * (v ? size.height : size.width) > 0.01 else { return }
      let rect =
        v ? CGRect(x: 0, y: l, width: 1, height: span) : CGRect(x: l, y: 0, width: span, height: 1)
      tile(rect, shot, subject)
    }
    func tile(_ rect: CGRect, _ shot: CGRect, _ subject: CGRect?) {
      guard rect.width * size.width > 0.01, rect.height * size.height > 0.01 else { return }
      let span = min(rect.width, rect.height)
      var width = shot.width
      var cx = shot.midX
      var cy = shot.midY
      if let target = subject {
        // Frame against resting dimensions. A moving seam must not
        // drive the lens towards infinity as a panel closes.
        let narrow: CGFloat = beat.kind == .trio ? 0.31 : 0.43
        let height: CGFloat =
          beat.kind == .stack
          ? 0.34 : ([Kind.turn, .sidebar, .fold].contains(beat.kind) ? 0.49 : 1)
        let needed = max(target.width / narrow, ratio * target.height / height) / 0.88
        let desired = beat.kind != .relay && scene.isDetail(target) && (scene.pixelRoom ?? 0) > 2.35
          ? max(minimumWidth, needed) : min(shot.width * 1.38, max(shot.width, needed))
        let push = ease((1 - span) / 0.68)
        width *= pow(desired / shot.width, push)
        cx += (target.midX - cx) * push
        cy += (target.midY - cy) * push
      }
      let w = rect.width * width
      let h = rect.height * width / ratio
      let x = w > 1 ? (1 - w) / 2 : max(0, min(1 - w, cx - w / 2))
      let y = h > 1 ? (1 - h) / 2 : max(0, min(1 - h, cy - h / 2))
      data[n + 1] = SIMD4(
        Float(rect.minX * size.width), Float(rect.minY * size.height),
        Float(rect.width * size.width), Float(rect.height * size.height))
      data[n + 6] = SIMD4(Float(x), Float(y), Float(w), Float(h))
      n += 1
    }
    // A ribbon carries a true slice of a shot. At both endpoints
    // every slice has exactly the same mapping as the full frame.
    func ribbon(_ lo: CGFloat, _ hi: CGFloat, _ source: CGFloat, _ shot: CGRect) {
      guard hi > lo else { return }
      let v = beat.vertical
      let span = hi - lo
      let l = beat.reverse ? 1 - hi : lo
      let start = beat.reverse ? 1 - source - span : source
      let r =
        v ? CGRect(x: 0, y: l, width: 1, height: span) : CGRect(x: l, y: 0, width: span, height: 1)
      guard r.width * size.width > 0.01 && r.height * size.height > 0.01 else { return }
      data[n + 1] = SIMD4(
        Float(r.minX * size.width), Float(r.minY * size.height), Float(r.width * size.width),
        Float(r.height * size.height))
      data[n + 6] = SIMD4(
        Float(shot.minX + (v ? 0 : start * shot.width)),
        Float(shot.minY + (v ? start * shot.height : 0)), Float(r.width * shot.width),
        Float(r.height * shot.height))
      n += 1
    }
    func insert(_ region: CGRect) -> CGRect {
      let w = max(minimumWidth, min(max(1, ratio), max(region.width, region.height * ratio) * 1.3))
      let h = w / ratio
      return CGRect(
        x: w > 1 ? (1 - w) / 2 : min(1 - w, max(0, region.midX - w / 2)),
        y: h > 1 ? (1 - h) / 2 : min(1 - h, max(0, region.midY - h / 2)), width: w, height: h)
    }
    if beat.kind == .montage {
      // Registered subrectangles at both ends. Animate only one insert at a time.
      let two = montagePanels == 2
      let width: CGFloat = two ? 0.37 : 0.39
      let x: CGFloat = beat.reverse ? 0 : 1 - width
      let main = CGRect(x: beat.reverse ? width : 0, y: 0, width: 1 - width, height: 1)
      let top = CGRect(x: x, y: 0, width: width, height: two ? 1 : 0.54)
      let bottom = CGRect(x: x, y: 0.54, width: width, height: 0.46)
      func registered(_ r: CGRect) -> CGRect {
        CGRect(
          x: beat.from.minX + r.minX * beat.from.width,
          y: beat.from.minY + r.minY * beat.from.height, width: r.width * beat.from.width,
          height: r.height * beat.from.height)
      }
      func show(_ box: CGRect, _ uv: CGRect) {
        n += 1
        data[n] = SIMD4(
          Float(box.minX * size.width), Float(box.minY * size.height),
          Float(box.width * size.width), Float(box.height * size.height))
        data[n + 5] = SIMD4(Float(uv.minX), Float(uv.minY), Float(uv.width), Float(uv.height))
      }
      func blend(_ a: CGRect, _ b: CGRect, _ f: CGFloat) -> CGRect {
        let s = ease(f)
        return CGRect(
          x: a.minX + (b.minX - a.minX) * s, y: a.minY + (b.minY - a.minY) * s,
          width: a.width + (b.width - a.width) * s, height: a.height + (b.height - a.height) * s)
      }
      func detail(_ box: CGRect, _ target: CGRect) -> CGRect {
        let q = ratio * box.width / box.height
        let fit = max(target.width, target.height * q)
        let protected =
          scene.protectedDetails.contains(target)
          || scene.interactions.contains(where: { $0.frame == target })
        let w = max(protected ? fit : 0, min(min(1, q), max(minimumWidth * box.width, fit * 1.18)))
        let h = w / q
        return CGRect(
          x: min(1 - w, max(0, target.midX - w / 2)), y: min(1 - h, max(0, target.midY - h / 2)),
          width: w, height: h)
      }
      let slide = sequence == .parallel
      let a = registered(top)
      let b = registered(bottom)
      let c = registered(main)
      let first = detail(top, inserts[0])
      let next = detail(top, inserts[1])
      let second = detail(bottom, inserts[1])
      let end: CGFloat = two ? 0.69 : 0.80
      var upper = blend(a, first, t / 0.21)
      if !slide && two { upper = blend(upper, next, (t - 0.32) / 0.25) }
      upper = blend(upper, a, (t - end) / (1 - end))
      let lower =
        slide
        ? blend(blend(b, second, (t - 0.32) / 0.16), b, (t - 0.62) / 0.11)
        : blend(blend(b, second, (t - 0.21) / 0.21), b, (t - 0.63) / 0.17)
      let center = detail(main, beat.subject)
      let stay = ease(t / 0.16) * (1 - ease((t - 0.84) / 0.16))
      let middle = blend(
        c, center, slide ? stay : ease((t - 0.42) / 0.10) * (1 - ease((t - 0.52) / 0.11)))
      if slide {
        upper = blend(a, first, (t - 0.16) / 0.16)
        upper = blend(
          upper, detail(top, inserts.count > 2 ? inserts[2] : beat.subject), (t - 0.48) / 0.14)
        upper = blend(upper, a, (t - 0.73) / 0.11)
      }
      if t <= 0 || t >= 1 {
        panel(0, 1, beat.from)
      } else {
        show(main, middle)
        show(top, upper)
        if !two { show(bottom, lower) }
      }
      let edge = Self.seam(softness, size.height, 0.024) * ease(t / 0.17) * ease((1 - t) / 0.17)
      data[0] = SIMD4(Float(size.width), Float(size.height), Float(curved ? -edge : edge), Float(n))
      return data
    }
    if beat.kind == .figure {
      let open = ease(t / 0.30) * (1 - ease((t - 0.70) / 0.30))
      return Self.grid(
        scene, aspect: size.width / size.height / ratio, size: size,
        count: denseCount > 0 ? denseCount : (beat.extra == nil ? 2 : 3),
        smart: true, flip: beat.reverse, amount: open,
        main: interpolate(beat.from, beat.to, ease((t - 0.13) / 0.74)),
        second: beat.extra, feather: (curved ? -1 : 1) * Self.seam(softness, size.height, 0.03))
    }
    if beat.kind == .bridge {
      let box = beat.outgoing.union(beat.subject)
      let w = min(max(1, ratio), max(beat.from.width, beat.to.width) * 1.24)
      let h = w / ratio
      let wide = CGRect(
        x: w > 1 ? (1 - w) / 2 : max(0, min(1 - w, box.midX - w / 2)),
        y: h > 1 ? (1 - h) / 2 : max(0, min(1 - h, box.midY - h / 2)), width: w, height: h)
      let shot =
        t < 0.46
        ? interpolate(beat.from, wide, ease(t / 0.46))
        : interpolate(wide, beat.to, ease((t - 0.46) / 0.54))
      panel(0, 1, shot)
    } else if beat.kind == .match {
      let p = 0.4 * ease(t) + 0.6 * ease((t - 0.15) / 0.70)
      panel(0, 1, interpolate(beat.from, beat.to, p))
    } else if beat.kind == .orbit {
      let p = ease(t)
      var r = interpolate(beat.from, beat.to, p)
      let arc = sin(CGFloat.pi * p) * (beat.reverse ? -0.075 : 0.075)
      if r.width < 1 { r.origin.x = max(0, min(1 - r.width, r.minX + arc * r.width)) }
      if r.height < 1 { r.origin.y = max(0, min(1 - r.height, r.minY - arc * r.height)) }
      panel(0, 1, r)
    } else if beat.kind == .window {
      // Both margins stay registered to the same stationary shot.
      // Reveal the destination around the subject, then open to full screen.
      let center = max(0.34, min(0.66, (beat.subject.midX - beat.from.minX) / beat.from.width))
      let opening = ease(t / 0.38)
      let expand = ease((t - 0.56) / 0.44)
      let l = (center - 0.29 * opening) * (1 - expand)
      let r = (center + 0.29 * opening) * (1 - expand) + expand
      if opening == 0 {
        panel(0, 1, beat.from)
      } else {
        ribbon(0, l, 0, beat.from)
        ribbon(r, 1, r, beat.from)
        panel(l, r, beat.to, beat.subject)
      }
    } else if beat.kind == .context || beat.kind == .fold {
      // A stationary reference enters beside the travelling camera.
      // In the corner variant the destination rises under the old shot.
      let corner = beat.kind == .fold
      let span: CGFloat = portrait ? 0.38 : 0.44
      let side = span * ease(t / 0.28) * (1 - ease((t - 0.70) / 0.30))
      let ref = beat.outgoing.union(beat.subject)
      let w = max(
        minimumWidth, min(max(1, ratio / span), max(ref.width / span, ref.height * ratio) * 1.08))
      let overview = CGRect(
        x: ref.midX - w / 2, y: ref.midY - w / ratio / 2, width: w, height: w / ratio)
      panel(1 - side, 1, overview)
      if corner {
        let x = beat.reverse ? side : 0
        let h = 0.54 * ease((t - 0.24) / 0.22) + 0.46 * ease((t - 0.56) / 0.28)
        tile(CGRect(x: x, y: 0, width: 1 - side, height: 1 - h), beat.from, beat.outgoing)
        tile(CGRect(x: x, y: 1 - h, width: 1 - side, height: h), beat.to, beat.subject)
      } else {
        panel(0, 1 - side, interpolate(beat.from, beat.to, ease((t - 0.20) / 0.60)))
      }
    } else if beat.kind == .relay {
      // Keep the split alive while the inactive side holds a still.
      // First right follows the new subject, then left answers with
      // another detail. The seam moves only between camera moves.
      let enter = ease(t / 0.17)
      let handoff = ease((t - 0.32) / 0.10)
      let answer = ease((t - 0.61) / 0.12)
      let close = ease((t - 0.78) / 0.22)
      let seam = (1 - 0.58 * enter + 0.21 * handoff - 0.30 * answer) * (1 - close)
      let response = beat.extra ?? beat.outgoing.union(beat.subject)
      let shift = ease((t - 0.425) / 0.18)
      let left = interpolate(beat.from, interpolate(beat.from, insert(response), 0.46), shift)
      // Reserve both subjects' space up front so that transferring
      // attention across differently sized boxes only pans the camera.
      let cw = max(beat.outgoing.width, response.width)
      let ch = max(beat.outgoing.height, response.height)
      let cue = CGRect(
        x: beat.outgoing.midX + (response.midX - beat.outgoing.midX) * shift - cw / 2,
        y: beat.outgoing.midY + (response.midY - beat.outgoing.midY) * shift - ch / 2,
        width: cw, height: ch)
      let right = interpolate(beat.to, insert(beat.subject), 0.42 * (1 - ease((t - 0.17) / 0.15)))
      panel(0, seam, left, cue)
      panel(seam, 1, right, beat.subject)
    } else if beat.kind == .assemble || beat.kind == .duplex {
      // Successive strips travel while the others freeze. Reunite
      // into a seamless photograph before the camera moves again.
      let count = beat.kind == .duplex ? 2 : 3
      for i in 0..<count {
        let lo = CGFloat(i) / CGFloat(count)
        let hi = CGFloat(i + 1) / CGFloat(count)
        let order = count == 3 ? [0, 2, 1][i] : i
        let p = ease(t * CGFloat(count) - CGFloat(order))
        let arc = 16 * p * p * (1 - p) * (1 - p)
        var shot = interpolate(beat.from, beat.to, p)
        let direction: CGFloat = i == 1 ? -1 : 1
        if beat.vertical && shot.width < 1 {
          shot.origin.x = max(0, min(1 - shot.width, shot.minX + 0.105 * arc * direction))
        } else if shot.height < 1 {
          shot.origin.y = max(0, min(1 - shot.height, shot.minY + 0.105 * arc * direction))
        }
        ribbon(lo, hi, lo, shot)
      }
    } else if beat.kind == .strip {
      let mid = beat.extra.map(insert)
      let p = mid == nil ? ease(t) : ease(t / 0.48) + ease((t - 0.53) / 0.47)
      let shots = [beat.from] + (mid.map { [$0] } ?? []) + [beat.to]
      for i in shots.indices {
        let l = CGFloat(i) - p
        ribbon(max(0, l), min(1, l + 1), max(0, -l), shots[i])
      }
    } else if beat.kind == .gate {
      let open =
        ease(t / 0.24) * 0.36 + 0.12 * ease((t - 0.24) / 0.4) + 0.52 * ease((t - 0.64) / 0.36)
      let border = (1 - open) / 2
      ribbon(0, border, 0.5 - border, beat.from)
      ribbon(1 - border, 1, 0.5, beat.from)
      panel(border, 1 - border, beat.to, beat.subject)
    } else if beat.kind == .turn, let extra = beat.extra {
      // Pivot the T junction. First push across, then push upwards.
      let x = (1 - 0.43 * ease(t / 0.25)) * (1 - ease((t - 0.50) / 0.23))
      let y = (1 - 0.48 * ease((t - 0.25) / 0.22)) * (1 - ease((t - 0.72) / 0.28))
      func place(
        _ a: CGFloat, _ b: CGFloat, _ w: CGFloat, _ h: CGFloat, _ shot: CGRect, _ region: CGRect
      ) {
        let u = beat.reverse ? 1 - a - w : a
        let rect =
          beat.vertical
          ? CGRect(x: b, y: u, width: h, height: w) : CGRect(x: u, y: b, width: w, height: h)
        tile(rect, shot, region)
      }
      place(0, 0, x, 1, beat.from, beat.outgoing)
      place(x, 0, 1 - x, y, insert(extra), extra)
      place(x, y, 1 - x, 1 - y, beat.to, beat.subject)
    } else if beat.kind == .stack || beat.kind == .sidebar {
      // One reveal at a time. The two inserts borrow space from the
      // hero and from each other before the last insert takes over.
      let width: CGFloat = pace == 1 ? 0.235 : 0.21
      let first = ease((t - 0.025) / width)
      let second = beat.extra == nil ? first : ease((t - 0.29) / width)
      let release = ease((t - 0.638) / 0.34)
      let landing = beat.to
      if beat.kind == .stack {
        let row = beat.extra == nil ? 0 : (0.51 - 0.19 * second) * first * (1 - release)
        let head = (1 - 0.51 * first - (beat.extra == nil ? 0 : 0.165) * second) * (1 - release)
        panel(0, head, beat.from, beat.outgoing)
        if let extra = beat.extra { panel(head, head + row, beat.from, extra) }
        panel(head + row, 1, landing, beat.subject)
      } else if let extra = beat.extra {
        let split = Self.division(
          lead: beat.outgoing, details: [extra, beat.subject], aspect: photoAspect,
          size: size, count: 3, variant: scene.variant)
        let main = (1 - split.share * (0.86 * first + 0.14 * second)) * (1 - release)
        let upper = extra.height / max(0.001, extra.width)
        let lower = beat.subject.height / max(0.001, beat.subject.width)
        let bottom = max(0.32, min(0.68, lower / max(0.001, upper + lower)))
        let top = (1 - bottom * second) * (1 - ease((t - 0.62) / 0.29))
        let x = beat.reverse ? 1 - main : 0
        let y = beat.reverse ? 0 : main
        tile(CGRect(x: x, y: 0, width: main, height: 1), beat.from, beat.outgoing)
        tile(CGRect(x: y, y: 0, width: 1 - main, height: top), beat.from, extra)
        tile(CGRect(x: y, y: top, width: 1 - main, height: 1 - top), landing, beat.subject)
      }
    } else if beat.kind == .pair || beat.kind == .trio {
      let close = ease((t - 0.63) / 0.30)
      let open = ease(t / 0.29)
      let third = beat.extra == nil ? 0 : ease((t - 0.29) / 0.23)
      let handoff = (beat.extra == nil ? 0.09 : 0.045) * ease((t - 0.33) / 0.29)
      // Reserve more of the moving split for subjects spanning the direction of travel.
      func span(_ r: CGRect) -> CGFloat {
        let shape = photoAspect * r.width / max(0.001, r.height)
        return sqrt(max(0.3, min(3, beat.vertical ? 1 / max(0.001, shape) : shape)))
      }
      let outgoing = span(beat.outgoing)
      let incoming = span(beat.subject)
      let pair = max(0.36, min(0.60, outgoing / (outgoing + incoming)))
      let extra = beat.extra.map(span) ?? 0
      let total = outgoing + incoming + extra
      let firstShare = max(0.24, min(0.40, outgoing / total))
      let lastShare = max(0.24, min(0.40, extra / total))
      let left = (1 - open * (1 - pair + (pair - firstShare) * third) - handoff) * (1 - close)
      let right: CGFloat = (lastShare - handoff) * third * (1 - close)
      panel(0, left, beat.from, beat.outgoing)
      if let extra = beat.extra { panel(1 - right, 1, beat.from, extra) }
      let z = max(1, min(1.18, min(1, ratio) / beat.to.width))
      let start = CGRect(
        x: beat.to.midX - beat.to.width * z / 2, y: beat.to.midY - beat.to.height * z / 2,
        width: beat.to.width * z, height: beat.to.height * z)
      let shot = interpolate(start, beat.to, 0.55 * t + 0.45 * close)
      panel(left, 1 - right, shot, beat.subject)
    } else {
      let p = ease(t)
      panel(0, 1, interpolate(beat.from, beat.to, p))
    }
    let feather =
      Self.seam(softness, min(size.width, size.height), 0.045)
      * (beat.kind == .stack || beat.kind == .sidebar ? 0.48 : 1)
    data[0] = SIMD4(
      Float(size.width), Float(size.height), Float(curved ? -feather : feather), Float(n))
    return data
  }
}
