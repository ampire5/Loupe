import AppKit
import LoupeCore
import LoupeDirector
import LoupeRender
import Testing
@testable import Loupe

struct DirectorPluginTests {
    @Test func optInIsLocalAndDoesNotModifyProfiles() throws {
        let suite = "test.director." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("Local", forKey: ViewingProfile.activeKey)
        ContextSettings.rememberMode(2, in: defaults)
        let first = DirectorPlugin(available: true, preferences: defaults)
        #expect(!first.enabled)
        first.setRequested(true, in: defaults)
        #expect(first.requested(in: defaults))
        #expect(!first.enabled)
        let next = DirectorPlugin(available: true, preferences: defaults)
        #expect(next.enabled)
        #expect(!DirectorPlugin(available: false, preferences: defaults).enabled)
        next.setRequested(false, in: defaults)
        #expect(!DirectorPlugin(available: true, preferences: defaults).enabled)
        #expect(defaults.string(forKey: ViewingProfile.activeKey) == "Local")
        #expect(ContextSettings.preferredMode(in: defaults) == 2)
    }

    @MainActor @Test func disabledViewerRejectsDirectAndRememberedCommands() {
        _ = NSApplication.shared
        let thumbs = ThumbnailStore(directory:nil,reader:FileReader(threads:1),thumbSize:320,limitBytes:0)
        let session = ViewerSession(cache:ImageCache(loader:MetalPyramidLoader()),thumbnails:thumbs,
                                    positions:FolderPositions(database:nil))
        let view = ViewerView(session:session,resampling:ResampleSettings(config:Config()),directorEnabled:false)
        defer { view.teardown(); session.close() }
        let files = ["first","second"].map { URL(fileURLWithPath:"/fixtures/"+$0+".jpg") }
        session.openSource(files,current:files[0])
        #expect(!view.toggleDirector())
        view.setPhotoContext(2,remember:false)
        view.configureContext(ContextSettings(mode:1),remember:false)
        view.syncContextPreferences()
        view.playBestMoments()
        #expect(view.contextSettings == ContextSettings())
        #expect(view.contextReport == nil)
        #expect(!view.subviews.contains { $0 is SequenceLab })
    }
}
