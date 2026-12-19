import Testing
@testable import Loupe

struct PhotoTransitionCaptureTests {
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
