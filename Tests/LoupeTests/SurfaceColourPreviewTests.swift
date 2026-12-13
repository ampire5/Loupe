import Foundation
import Testing
@testable import Loupe

@MainActor
struct SurfaceColourPreviewTests {
    let photo = URL(fileURLWithPath: "/sample.png")

    @Test func releaseAndSwitchRejectOldRequests() {
        var renders: [Bool] = []
        let preview = SurfaceColourPreview { renders.append($0) }
        preview.receive("state", current: photo)
        let first = preview.token
        #expect(!first.isEmpty)
        preview.receive("colourBefore:" + first, current: photo)
        preview.receive("colourBefore:" + first, current: photo)
        #expect(renders == [true])
        preview.receive("colourAfter:" + first, current: photo)
        preview.receive("colourBefore:" + first, current: photo)
        #expect(renders == [true, false])
        let second = preview.token
        preview.receive("colourBefore:" + second, current: photo)
        preview.receive("colourAfter:" + first, current: photo)
        #expect(preview.active)
        preview.invalidateIfChanged(URL(fileURLWithPath: "/next.png"))
        preview.receive("colourBefore:" + second, current: photo)
        #expect(!preview.active)
        #expect(renders == [true, false, true, false])
        preview.cancel()
        #expect(preview.token.isEmpty)
    }

    @Test func expiredTokenCannotRenewBeforeTimerRuns() {
        var renders: [Bool] = []
        let preview = SurfaceColourPreview(lifetime: .zero) { renders.append($0) }
        preview.receive("state", current: photo)
        let request = "colourBefore:" + preview.token
        preview.receive(request, current: photo)
        preview.receive(request, current: photo)
        #expect(!preview.active)
        #expect(renders == [true, false])
    }

    @Test func lostReleaseExpiresAndCannotBeRenewed() async throws {
        var renders: [Bool] = []
        let preview = SurfaceColourPreview(lifetime: .milliseconds(10)) { renders.append($0) }
        preview.receive("state", current: photo)
        let token = preview.token
        preview.receive("colourBefore:" + token, current: photo)
        try await Task.sleep(for: .milliseconds(100))
        preview.receive("colourBefore:" + token, current: photo)
        #expect(!preview.active)
        #expect(renders == [true, false])
    }
}
