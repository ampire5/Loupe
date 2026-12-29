import CoreGraphics
import Foundation
import Testing

@testable import LoupeCore

struct MontageEditTests {
  @Test func softPanelSeamsDoNotRequireUnnecessaryReflectedPadding() {
    let view = CGSize(width:1200,height:800)
    let panel = CGRect(x:0,y:0,width:600,height:800)
    let subject = CGRect(x:0.10,y:0.10,width:0.70,height:0.72)
    let crop = MontageEdit.panelCrop(subject,width:1.15,panel:panel,viewport:view,aspect:0.75,feather:-48)
    #expect(crop.contains(subject))
    #expect(crop.width < 1)
    #expect(crop.maxX + 48*1.64*crop.width/panel.width <= 1.000001)
    let needed = CGRect(x:0.02,y:0.1,width:0.96,height:0.80)
    let protected = MontageEdit.panelCrop(needed,width:1.15,panel:panel,viewport:view,aspect:0.75,feather:-48)
    #expect(protected.insetBy(dx:-0.000001,dy:-0.000001).contains(needed))
    #expect(abs(protected.width-0.96) < 0.000001)
    let limited = MontageEdit.panelCrop(subject,width:1.15,minimum:1.1,panel:panel,viewport:view,aspect:0.75,feather:-48)
    #expect(abs(limited.width-1.1) < 0.000001)
  }

  @Test func emphasisTravelsWithProfileAndChangesLeadWithoutRenamingIt() throws {
    var options = CompositionOptions()
    #expect(options.emphasis == .narrative)
    #expect(options.set("montage-emphasis", "detail") == true)
    #expect(options.layoutOptions.values["montage-emphasis"] == "detail")
    #expect(options.set("montage-emphasis", "unknown") == false)
    #expect(options.emphasis == .detail)
    let body = CGRect(x:0.1,y:0.05,width:0.8,height:0.9)
    let pair = CGRect(x:0.3,y:0.4,width:0.35,height:0.22)
    let detail = CGRect(x:0.28,y:0.6,width:0.16,height:0.14)
    let face = CGRect(x:0.42,y:0.1,width:0.18,height:0.17)
    var scene = MontageEdit.Scene()
    scene.body = body
    scene.targets = [pair,detail,face]
    scene.roles = [.link,.detail,.face]
    scene.interactions = [.init(name:"pair",frame:pair,members:[],rank:1,finish:1,hold:1)]
    scene.pixelRoom = 4
    let size = CGSize(width:1600,height:900)
    #expect(scene.closeLead(aspect:1.5,screen:size) == pair)
    scene.emphasis = .detail
    #expect(scene.closeLead(aspect:1.5,screen:size) == detail)
    scene.emphasis = .contrast
    #expect(scene.closeLead(aspect:1.5,screen:size) == face)
    scene.emphasis = .wide
    scene.semantic = body
    #expect(scene.closeLead(aspect:1.5,screen:size) == body)
    #expect(MontageEdit.autoCount(scene,aspect:1.5) <= 2)
    #expect(scene.ceiling(3) < 1.5)
  }

  func check(_ ok: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
    if !ok { Issue.record("Montage invariant failed", sourceLocation: sourceLocation) }
  }
  @Test func flow() {
    var checked = 0
    let size = CGSize(width: 1600, height: 930)
    let points = [
      CGRect(x: 0.44, y: 0.29, width: 0.28, height: 0.3),
      CGRect(x: 0.08, y: 0.12, width: 0.2, height: 0.23),
      CGRect(x: 0.67, y: 0.70, width: 0.25, height: 0.23),
    ]
    for n in 0...3 {
      let targets = Array(points.prefix(n))
      for aspect in [0.54, 1.0, 1.7, 2.3] {
        for layout in 0...3 {
          for limit in [2, 3] {
            var e = MontageEdit(
              targets, imageAspect: aspect, screen: size, limit: limit, flip: false, layout: layout)
            var repertoire = Set<MontageEdit.Kind>()
            for i in 0..<27 {
              let before = e.beats.last!
              e.continueFrom(
                before, index: i, regions: targets, limit: limit, layout: layout, flip: i % 2 == 0,
                profile: 1)
              if layout == 0 {
                let primary = e.beats[0]
                check(primary.kind != .stack)
                if e.frame(primary.duration * 0.45, size: size, softness: 42, curved: true)[0].w > 1
                {
                  repertoire.insert(primary.kind)
                }
                var last: Float?
                for f in 0...Int(e.cuts.last! * 60) {
                  let frame = e.frame(Double(f) / 60, size: size, softness: 42, curved: true)
                  let zoom = frame[1].z / frame[6].z
                  if frame[0].w == 1 {
                    if let last { check(abs(log2(zoom / last)) < 0.04) }
                    last = zoom
                  } else {
                    last = nil
                  }
                }
              }
              for sample in 0...40 {
                let u = e.frame(
                  e.cuts.last! * Double(sample) / 40, size: size, softness: 42, curved: true)
                let k = Int(u[0].w)
                check(k >= 1 && k <= limit)
                var area: Float = 0
                for j in 1...k {
                  let r = u[j]
                  let c = u[j + 5]
                  area += r.z * r.w
                  let z = max(1, e.ratio) * CGFloat(r.z / u[0].x) / CGFloat(c.z)
                  check(z.isFinite && z <= 2.351 && c.z > 0 && c.w > 0)
                  if sample == 0 || sample == 40 {
                    let crop = sample == 0 ? before.to : e.beats.last!.to
                    let dx = Float(crop.minX) + Float(crop.width) * r.x / u[0].x
                    let dy = Float(crop.minY) + Float(crop.height) * r.y / u[0].y
                    check(abs(dx - c.x) + abs(dy - c.y) < 0.0001)
                  }
                }
                check(abs(area / (u[0].x * u[0].y) - 1) < 0.0001)
                checked += 1
              }
            }
            if layout == 0 && n > 0 {
              let expected = n == 1 ? 2 : limit == 2 ? 3 : n == 2 ? 4 : 6
              check(repertoire.count >= expected)
            }
          }
        }
      }
    }
    var rich = MontageEdit.Scene()
    rich.targets = points + [CGRect(x: 0.1, y: 0.7, width: 0.15, height: 0.15)]
    rich.roles = [.link, .face, .face, .detail]
    rich.contact = points[0]
    rich.body = CGRect(x: 0.04, y: 0.11, width: 0.92, height: 0.75)
    for aspect: CGFloat in [0.55, 1, 1.5, 2.7] {
      for limit in 2...5 {
        for flip in [true, false] {
          let u = MontageEdit.grid(
            rich, aspect: aspect, size: size, count: limit, smart: true, flip: flip, feather: 22)
          check(Int(u[0].w) == limit)
          if aspect >= 1 {
            for i in 1...limit {
              let r = u[i + 5]
              check(
                r.x >= -0.00001 && r.y >= -0.00001 && r.x + r.z <= 1.00001 && r.y + r.w <= 1.00001)
            }
          }
        }
        var e = MontageEdit(
          rich.targets, imageAspect: aspect, screen: size, limit: limit, flip: false, scene: rich)
        var largest = 0
        for j in 0..<90 {
          let last = e.beats.last!
          e.continueFrom(
            last, index: j, regions: rich.targets, limit: limit, layout: 0, flip: false, profile: 1)
          for f in 0...60 {
            let u = e.frame(e.cuts.last! * Double(f) / 60, size: size, softness: 20, curved: true)
            let n = Int(u[0].w)
            check(n >= 1 && n <= limit)
            largest = max(largest, n)
            var area: Float = 0
            for i in 1...n {
              let r = u[i]
              let v = u[i + 5]
              area += r.z * r.w
              check(v.z.isFinite && v.z > 0 && v.w > 0)
            }
            check(abs(area / (u[0].x * u[0].y) - 1) < 0.0001)
            checked += 1
          }
        }
        check(largest == limit)
      }
    }
    var multi = rich
    let groupA = MontageEdit.Interaction(
      name: "A", frame: points[0], members: [points[0], points[1]], rank: 2, finish: 1, hold: 1.2)
    let groupB = MontageEdit.Interaction(
      name: "B", frame: points[2], members: [points[1], points[2]], rank: 1, finish: 2, hold: 0.8)
    multi.interactions = MontageEdit.Interaction.ranked([groupB, groupA, groupA])
    multi.roles = [.link, .face, .link, .detail]
    multi.linkNames = "A"
    multi.skeletons = [[4: CGPoint(x: 0.23, y: 0.31), 6: CGPoint(x: 0.4, y: 0.41)]]
    check(multi.interactions.map(\.name) == ["A", "B"])
    for limit in 1...5 {
      var edit = MontageEdit(
        multi.targets, imageAspect: 1.6, screen: size, limit: limit, flip: false, scene: multi)
      var seen = Set<MontageEdit.SequenceStyle>()
      var lastStyle: MontageEdit.SequenceStyle?
      for j in 0..<70 {
        let last = edit.beats.last!
        edit.continueFrom(
          last, index: j, regions: multi.targets, limit: limit, layout: 0, flip: false, profile: 1)
        guard let style = edit.sequence else { continue }
        check(style != lastStyle && edit.sequenceHistory.count <= 6)
        lastStyle = style
        seen.insert(style)
        var prior = last.to
        for b in edit.beats {
          check(b.from == prior && b.duration > 0)
          prior = b.to
          for k in 0...24 {
            let f = edit.frame(
              b.start + b.duration * Double(k) / 24, size: size, softness: 28, curved: true)
            check(f[0].w >= 1 && f[0].w <= Float(limit))
            checked += 1
          }
        }
      }
      check(seen.count == (limit == 1 ? 4 : 6))
    }
    let display = CGSize(width: 1600, height: 900)
    let high = CGSize(width: 7680, height: 4320)
    let low = CGSize(width: 800, height: 450)
    var test = MontageEdit.Scene()
    let tiny = CGRect(x: 0.4, y: 0.4, width: 0.04, height: 0.05)
    test.targets = [tiny]
    test.roles = [.detail]
    test.pixelRoom = MontageEdit.headroom(high, display)
    let first = MontageEdit.grid(
      test, aspect: 16 / 9, size: display, count: 1, smart: true, flip: false, feather: 0)
    check(1 / first[6].z > 2.35)
    let protected = CGRect(x: 0.12, y: 0.35, width: 0.12, height: 0.13)
    let spare = CGRect(x: 0.73, y: 0.28, width: 0.12, height: 0.14)
    test.panelDetails = [protected]
    test.reserve = [spare]
    check(
      MontageEdit.panelTargets(test, aspect: 1, lead: tiny, variant: 0, slots: 1) == [protected])
    check(
      MontageEdit.panelTargets(test, aspect: 1, lead: tiny, variant: 0, slots: 2) == [
        protected, spare,
      ])
    check(
      MontageEdit.grid(
        test, aspect: 16 / 9, size: display, count: 1, smart: true, flip: false, feather: 0)
        == first)
    test.body = CGRect(x: 0, y: 0, width: 1, height: 1)
    test.targets = [protected]
    let triptych = MontageEdit.grid(
      test, aspect: 16 / 9, size: display, count: 3, smart: true, flip: false, feather: 0)
    test.body = nil
    test.targets = [tiny]
    for region in [protected, spare] {
      check(
        (2...3).contains { i in
          let u = triptych[i + 5]
          return CGRect(x: CGFloat(u.x), y: CGFloat(u.y), width: CGFloat(u.z), height: CGFloat(u.w))
            .insetBy(dx: -0.0001, dy: -0.0001).contains(region)
        })
    }
    for pixels in [low, display, CGSize(width: 2000, height: 1125), high] {
      let room = MontageEdit.headroom(pixels, display)
      test.pixelRoom = room
      for n in 1...5 {
        let grid = MontageEdit.grid(
          test, aspect: 16 / 9, size: display, count: n, smart: true, flip: false, feather: 48)
        let limited = MontageEdit.limitPixels(grid, source: pixels, pixels: display)
        for i in 1...n {
          let actual = CGFloat(limited[i].z / limited[i + 5].z) / pixels.width
          check(actual <= (room <= 1 ? 1.55 / room : 1) + 0.0001)
        }
      }
    }
    check(MontageEdit.seam(48, 900, 0.04) == 36 && MontageEdit.seam(128, 900, 0.04) > 36)
  }
}

extension MontageEditTests {
  @Test func landscapeUsesDistinctDetailsAndSubjectGeometry() {
    let size = CGSize(width: 1800, height: 1000)
    var scene = MontageEdit.Scene()
    scene.body = CGRect(x: 0.3, y: 0.05, width: 0.24, height: 0.9)
    scene.panelDetails = [
      CGRect(x: 0.21, y: 0.32, width: 0.12, height: 0.16),
      CGRect(x: 0.66, y: 0.32, width: 0.24, height: 0.12),
    ]
    #expect(MontageEdit.autoCount(scene, aspect: 1.8) == 3)
    func frame() -> [SIMD4<Float>] {
      MontageEdit.grid(
        scene, aspect: 1.8, size: size, count: 3, smart: true, flip: false, feather: 0)
    }
    let vertical = frame()
    #expect(vertical[1].w == 1000)
    scene.body = CGRect(x: 0.1, y: 0.32, width: 0.8, height: 0.28)
    let horizontal = frame()
    #expect(horizontal[1].z == 1800)
    scene.variant = 1
    #expect(frame()[1] != horizontal[1])
  }
}

extension MontageEditTests {
  @Test func largePhotoDetailSurvivesFullBodyPoseAndInteractionContext() {
    let screen = CGSize(width: 1200, height: 800)
    let source = CGSize(width: 9600, height: 6400)
    let target = CGRect(x: 0.55, y: 0.4, width: 0.08, height: 0.10)
    for grouped in [false,true] {
      var scene = MontageEdit.Scene()
      scene.pixelRoom = MontageEdit.headroom(source,screen)
      scene.targets = [target]
      scene.semantic = target
      scene.panelDetails = [target]
      scene.contextual = true
      scene.poseCrop = CGRect(x:0.1,y:0.07,width:0.8,height:0.8)
      scene.roles = [grouped ? .link : .detail]
      if grouped {
        scene.interactions = [.init(name:"pair",frame:target,members:[target],rank:1,finish:1,hold:1)]
        scene.linkNames = "pair"
      }
      let edit = MontageEdit(scene.targets,imageAspect:1.5,screen:screen,limit:3,flip:false,scene:scene)
      let final = edit.beats.last!.to
      #expect(final.contains(target))
      #expect(final.width < 0.20)
      #expect(final.width >= 0.125)
    }
  }
}

extension MontageEditTests {
  @Test func highZoomDoesNotSnapWhenAProtectedObjectCrossesTheMovingEdge() {
    let size = CGSize(width:1200,height:800)
    var scene = MontageEdit.Scene()
    scene.pixelRoom = 8
    let detail = CGRect(x:0.18,y:0.37,width:0.08,height:0.09)
    scene.panelDetails = [detail]
    let start = CGRect(x:0.10,y:0.2,width:0.5,height:0.5)
    let end = CGRect(x:0.25,y:0.2,width:0.5,height:0.5)
    let other = CGRect(x:0.44,y:0.4,width:0.1,height:0.08)
    for kind in [MontageEdit.Kind.pan,.context] {
      var edit = MontageEdit([detail,other],imageAspect:1.5,screen:size,limit:2,flip:false,scene:scene)
      edit.beats = [.init(kind:kind,start:0,duration:2,from:start,to:end,vertical:false,
                          reverse:false,extra:nil,subject:other,outgoing:detail)]
      func magnification(_ i: Int, legacy: Bool) -> Double {
        let frame = edit.frame(Double(i)/120,size:size,softness:24,curved:true,zoom:legacy ? 1 : 2)
        let n = Int(frame[0].w)
        let uv = frame[n+5]
        let crop = CGRect(x:CGFloat(uv.x),y:CGFloat(uv.y),width:CGFloat(uv.z),height:CGFloat(uv.w))
        let width = legacy ? scene.tunedShot(crop,zoom:2).width : crop.width
        return Double(frame[n].z)/width
      }
      let prior = (0...240).map { magnification($0,legacy:true) }
      let now = (0...240).map { magnification($0,legacy:false) }
      func maximumChange(_ values: [Double]) -> Double {
        zip(values,values.dropFirst()).map { abs($1/$0-1) }.max() ?? 0
      }
      print("LENS",kind.rawValue,maximumChange(prior),maximumChange(now))
      #expect(maximumChange(now) < 0.015)
      #expect((0...240).reversed().map { magnification($0,legacy:false) } == Array(now.reversed()))
    }
  }
}
