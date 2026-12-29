import Foundation
import Testing
@testable import Loupe
import LoupeCore

struct ViewingProfileTests {
    @Test func switchingAndRestartKeepDraftAndSavedVersionSeparate() throws {
        let domain = "Loupe.ViewingProfileTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var profile = ViewingProfile(values: ZoomKeys.profileSelection("first"),
            camera: ["first": ["cinematic-motion": "yes"]], priorities: [:], scenes: [:])
        profile.context.mode = 2
        profile.context.width = 11
        profile.context.detail = .study
        profile.montage.panels = 0
        profile.montage.flow = true
        profile.store(in: defaults, save: true)
        var draft = profile
        draft.context.stages = ["local"]
        draft.context.width = 3
        draft.context.referenceDirector = true
        draft.context.save(to:defaults)
        #expect(ContextSettings.load(from:defaults).referenceDirector == true)
        profile.context.save(to:defaults)
        #expect(ContextSettings.load(from:defaults).referenceDirector == nil)
        draft.montage.tuning.speed = 1.3
        draft.values["photo-transition"] = "slide"
        draft.store(in: defaults)
        let other = ViewingProfile(values: ZoomKeys.profileSelection(nil), camera: [:], priorities: [:], scenes: [:])
        other.store(in: defaults, save: true)
        let reopened = try #require(UserDefaults(suiteName: domain))
        #expect(reopened.string(forKey: ViewingProfile.activeKey) == "Vision")
        #expect(ViewingProfile.load("Vision", from: reopened) == other)
        draft.context.stages = []
        #expect(ViewingProfile.load("first", from: reopened) == draft)
        #expect(ViewingProfile.load("first", from: reopened, saved: true) == profile)
        draft.store(in: reopened, save: true)
        #expect(ViewingProfile.load("first", from: reopened, saved: true) == draft)
    }

    @Test func profileChangeReplacesOnlyViewingOptions() {
        let vision = ViewingProfile(values: ZoomKeys.profileSelection(nil), camera: [:], priorities: [:], scenes: [:])
        let tab = vision.replacingSetup(in: ["detector-mode": "previous", "smart-zoom-options": "old",
                                           "keep-zoom-position": "yes", "photo-transition": "off"])
        #expect(tab == ["detector": "no", "keep-zoom-position": "yes"])
    }

    @Test func invalidLayoutsAreIgnored() throws {
        let domain = "Loupe.ViewingProfileTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var profile = ViewingProfile(values: ZoomKeys.profileSelection("test"), camera: [:], priorities: [:], scenes: [:])
        profile.store(in: defaults, save: true)
        profile.montage.panels = 100
        profile.store(in: defaults)
        #expect(ViewingProfile.load("test", from: defaults) == nil)
        #expect(ViewingProfile.load("test", from: defaults, saved: true)?.montage.panels == 1)
    }
}
