import CoreGraphics
import LoupeCore
import Testing

@Test func lightTapsAndPhysicalClicksDoNotShareADoubleClickPair() {
    var gestures = PrimaryClickGestures()
    let point = CGPoint(x: 0.5, y: 0.5)
    for time in [1.0, 1.2] {
        #expect(gestures.touches([point], at: time, interval: 0.4) == false)
        #expect(gestures.touches([], at: time + 0.05, interval: 0.4) == (time == 1.2))
        gestures.mouseDown(at: point, time: time + 0.06, touching: false)
        #expect(gestures.mouseUp(at: point, interval: 0.4) == false)
    }
    for time in [2.0, 2.2] {
        #expect(gestures.touches([point], at: time, interval: 0.4) == false)
        gestures.mouseDown(at: point, time: time, touching: true)
        #expect(gestures.pressure(stage: 1) == false)
        #expect(gestures.pressure(stage: 0) == false)
        #expect(gestures.mouseUp(at: point, interval: 0.4) == (time == 2.2))
        #expect(gestures.touches([], at: time + 0.05, interval: 0.4) == false)
    }
}

@Test func twoFastForceClicksNeverOpenTheFolderBrowser() {
    var gestures = PrimaryClickGestures()
    let point = CGPoint(x: 20, y: 10)
    for time in [1.0, 1.2] {
        // Exercise either order of the pressure and mouse streams.
        if time == 1 { gestures.mouseDown(at: point, time: time, touching: true) }
        #expect(gestures.pressure(stage: 1) == false)
        #expect(gestures.pressure(stage: 2) == true)
        if time != 1 { gestures.mouseDown(at: point, time: time, touching: true) }
        #expect(gestures.pressure(stage: 1) == false)
        #expect(gestures.pressure(stage: 2) == false)
        #expect(gestures.pressure(stage: 0) == false)
        #expect(gestures.mouseUp(at: point, interval: 0.4) == false)
    }
    gestures.mouseDown(at: point, time: 1.4, touching: false)
    #expect(gestures.mouseUp(at: point, interval: 0.4) == false)
    gestures.mouseDown(at: point, time: 1.6, touching: false)
    #expect(gestures.mouseUp(at: point, interval: 0.4) == true)
}

@Test func aSystemPairNeedsTwoValidCompletedPresses() {
    var input = PrimaryClickGestures()
    let a = CGPoint(x: 20, y: 20), b = CGPoint(x: 25, y: 20)
    input.mouseDown(at: a, time: 1, touching: false)
    #expect(input.mouseUp(at: a, interval: 0.5, systemPair: true) == false)
    input.mouseDown(at: b, time: 1.2, touching: false)
    #expect(input.mouseUp(at: b, interval: 0.5, systemPair: true) == true)
    input.mouseDown(at: a, time: 2, touching: false)
    #expect(input.mouseUp(at: a, interval: 0.5) == false)
    input.mouseDown(at: b, time: 2.2, touching: false)
    input.mouseDragged(to: a)
    #expect(input.mouseUp(at: b, interval: 0.5, systemPair: true) == false)
    input.mouseDown(at: b, time: 3, touching: false)
    #expect(input.mouseUp(at: b, interval: 0.5) == false)
    input.mouseDown(at: b, time: 3.2, touching: false)
    _ = input.pressure(stage: 2)
    #expect(input.mouseUp(at: b, interval: 0.5, systemPair: true) == false)
}

@Test func repeatedPhysicalClicksFormIndependentPairsAfterNavigation() {
    let a = CGPoint(x: 20, y: 20), b = CGPoint(x: 25, y: 20)
    var viewer = PrimaryClickGestures()
    // The grid received clicks 1 and 2. Only clicks 3 through 6 reach the viewer.
    for count in 3...6 {
        let point = count.isMultiple(of: 2) ? b : a
        viewer.mouseDown(at: point, time: Double(count) * 0.1, touching: false)
        #expect(viewer.mouseUp(at: point, interval: 0.5, systemPair: count.isMultiple(of: 2)) == count.isMultiple(of: 2))
    }
}

@Test func systemMultipleClickCannotCompleteAnUnpairedOrDraggedPress() {
    let a = CGPoint(x: 20, y: 20), b = CGPoint(x: 25, y: 20)
    var viewer = PrimaryClickGestures()
    // The viewer must not browse from click 4 alone, even with the system's pairing tolerance.
    viewer.mouseDown(at: a, time: 1, touching: false)
    #expect(viewer.mouseUp(at: a, interval: 0.5, systemPair: true) == false)
    viewer.mouseDown(at: a, time: 1.1, touching: false)
    viewer.mouseDragged(to: b)
    #expect(viewer.mouseUp(at: a, interval: 0.5, systemPair: true) == false)
    viewer.mouseDown(at: a, time: 1.2, touching: false)
    #expect(viewer.mouseUp(at: a, interval: 0.5, systemPair: true) == false)
    viewer.mouseDown(at: b, time: 1.3, touching: false)
    #expect(viewer.mouseUp(at: b, interval: 0.5, systemPair: true) == true)
}
