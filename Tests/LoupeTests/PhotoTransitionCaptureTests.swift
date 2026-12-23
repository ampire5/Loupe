import Testing
import Foundation
import CoreGraphics
import Metal
@testable import Loupe

struct PhotoTransitionCaptureTests {
    @Test func flowDoesNotSpendItsAnimationTimePreparingTheFirstFrame() throws {
        let preparation = PhotoTransitionFlowPreparation()
        #expect(preparation.registerFrame() == false)
        #expect(preparation.fraction(at:10.25,started:10,durationMS:500) == 0)
        preparation.proof.completed(.skipped)
        #expect(preparation.registerFrame() == true)
        preparation.proof.completed(.presented(10.40),duplicate:true)
        #expect(preparation.fraction(at:10.40,started:10,durationMS:500) == 0)
        #expect(abs((preparation.fraction(at:10.45,started:10,durationMS:500) ?? -1) - 0.1) < 0.0001)
        #expect(preparation.registerFrame() == true)
        preparation.proof.completed(.presented(10.45),duplicate:true)
        #expect(abs((preparation.fraction(at:10.45,started:10,durationMS:500) ?? -1) - 0.1) < 0.0001)
        let missing = PhotoTransitionFlowPreparation()
        #expect(missing.fraction(at:11.1,started:10,durationMS:500) == nil)
    }
    @Test func unseenRefinementKeepsTheLastPresentedCapture() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm_srgb,width:4,height:4,mipmapped:false)
        let old = try #require(device.makeTexture(descriptor:description))
        let new = try #require(device.makeTexture(descriptor:description))
        let source = URL(fileURLWithPath:"/source.png")
        let output = PhotoTransitionRenderer.Output(epoch:1,width:4,height:4,space:CGColorSpace(name:CGColorSpace.sRGB)!)
        let renderer = PhotoTransitionRenderer(device:device)
        let first = PhotoTransitionCaptureProof()
        renderer.acceptCapture(.init(owner:source,output:output,texture:old,presentation:first,stable:true))
        first.completed(.presented(1))
        let pending = PhotoTransitionCaptureProof()
        renderer.acceptCapture(.init(owner:source,output:output,texture:new,presentation:pending,stable:true))
        #expect(renderer.presentedCapture(owner:source,output:output)?.texture === old)
        #expect(renderer.deferPendingCapture(owner:source,output:output))
        var different = output
        different.space = CGColorSpace(name:CGColorSpace.displayP3)!
        #expect(renderer.presentedCapture(owner:source,output:different) == nil)
        #expect(renderer.presentedCapture(owner:source,output:different,allowConversion:true)?.texture === old)
        let resized = PhotoTransitionRenderer.Output(epoch:1,width:8,height:4,space:different.space)
        #expect(renderer.presentedCapture(owner:source,output:resized,allowConversion:true) == nil)
        pending.completed(.skipped)
        #expect(renderer.requestCaptureRetry(generation:2))
        #expect(renderer.presentedCapture(owner:source,output:output)?.texture === old)
        let next = PhotoTransitionCaptureProof()
        renderer.acceptCapture(.init(owner:source,output:output,texture:new,presentation:next,stable:true))
        next.completed(.presented(2))
        #expect(renderer.presentedCapture(owner:source,output:output)?.texture === new)
        #expect(renderer.presentedCapture(owner:URL(fileURLWithPath:"/other.png"),output:output) == nil)
    }
    @Test func identicalRetryConfirmsVisibilityOnlyAfterSuccessfulCopy() {
        let proof = PhotoTransitionCaptureProof()
        proof.submittedDuplicate()
        proof.completed(.presented(1), duplicate: true)
        #expect(proof.outcome == nil)
        proof.completed(.skipped)
        #expect(proof.outcome == .presented(1))

        let failed = PhotoTransitionCaptureProof()
        failed.submittedDuplicate()
        failed.completed(.failed)
        failed.completed(.presented(2), duplicate: true)
        #expect(failed.outcome == .failed)
    }

    @Test func pendingDuplicatesDoNotHideSuccessOrInventVisibility() {
        let proof = PhotoTransitionCaptureProof()
        proof.submittedDuplicate()
        proof.submittedDuplicate()
        proof.completed(.skipped)
        proof.completed(.skipped, duplicate: true)
        #expect(proof.outcome == nil)
        proof.completed(.failed, duplicate: true)
        #expect(proof.outcome == .skipped)
    }
}
