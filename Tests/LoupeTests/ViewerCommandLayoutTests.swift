import AppKit
import Testing
import WebKit
@testable import Loupe

@MainActor @Suite(.serialized) struct ViewerCommandLayoutTests {
    private func checkPage(_ script: String) async throws {
        _ = NSApplication.shared
        let panel = ViewerCommandPanel(frame: NSRect(x: 0, y: 0, width: 390, height: 48))
        panel.present(true, visible: true)
        panel.layoutSubtreeIfNeeded()
        let deadline = ContinuousClock.now + .seconds(8)
        while !panel.ready, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(panel.ready)
        // Set the row width synchronously so the checks also run on an occluded WebKit page.
        let result = try await panel.web.evaluateJavaScript("""
            (() => {
              const state = {position:'1 / 20', zoom:'100%', back:'Files', profile:'Default',
                group:'All', meta:'', details:'', active:['manual'], smart:false,
                strength:0.8, amount:0.5, progress:0};
              const resize = width => {
                nav.style.boxSizing = 'border-box';
                nav.style.width = width + 'px';
                layout();
                if (nav.scrollWidth > nav.clientWidth) throw Error('overflow at ' + width);
              };
              const press = key => document.activeElement.dispatchEvent(
                new KeyboardEvent('keydown', {key, bubbles:true, cancelable:true}));
              render(state);
              \(script)
              return 'ok';
            })()
            """) as? String
        #expect(result == "ok")
    }

    @Test func resizeMovesOnlyGroupsThatCrossTheBoundary() async throws {
        try await checkPage("""
            resize(2400);
            if (!$('more').hidden || tray.children.length) return 'wide toolbar';
            $('colour').focus();
            resize(390);
            if (document.activeElement !== $('more') || !tray.hidden) return 'focus after narrowing';
            $('more').click();
            if (document.activeElement !== $('colour')) return 'keyboard entry';
            const changes = new MutationObserver(() => {});
            changes.observe(tray, {childList:true});
            changes.observe(nav, {childList:true});
            render({...state, position:'2 / 20', zoom:'101%'});
            resize(390);
            if (changes.takeRecords().length) return 'unnecessary reparenting';
            changes.disconnect();
            resize(2400);
            if (document.activeElement !== $('colour') || !tray.hidden) return 'focus after widening';
            for (const width of [1200, 800, 390, 320, 390, 800, 1200, 2400]) {
              resize(width);
              render({...state, smart:true});
              resize(width);
              render(state);
            }
            """)
    }

    @Test func keyboardSkipsDisabledControlsAndRespectsSliderKeys() async throws {
        try await checkPage("""
            resize(390);
            $('more').focus();
            press('ArrowDown');
            if ($('more').getAttribute('aria-expanded') !== 'true') return 'expand';
            press('ArrowRight');
            if (document.activeElement !== $('vibrance')) return 'disabled strength';
            render({...state, active:['manual','colour']});
            press('ArrowLeft');
            if (document.activeElement !== $('strength')) return 'enabled strength';
            if (!press('ArrowRight') || document.activeElement !== $('strength')) return 'slider';
            press('Escape');
            if (document.activeElement !== $('more') || !tray.hidden) return 'dismiss';
            press('End');
            if (document.activeElement !== $('pin')) return 'last command';
            press('Home');
            if (document.activeElement !== $('back')) return 'first command';
            """)
    }
    @Test func arrowsFollowWrappedToolsAndReturnToMore() async throws {
        try await checkPage("""
            for (const toolbarStyle of ['A','B']) {
              render({...state, toolbarStyle, active:['pin','colour']});
              if ($('pin').title !== 'Unpin toolbar' || $('back').title !== 'Files') return 'hint';
              resize(320);
              tray.style.width='300px';
              $('more').focus();
              press('ArrowDown');
              const first=document.activeElement;
              press('ArrowDown');
              if (document.activeElement===first || !tray.contains(document.activeElement)) return 'second row';
              first.focus();
              press('ArrowUp');
              if (!tray.hidden || document.activeElement!==more) return 'return to more';
              $('more').click();
              $('strength').focus();
              if (!press('ArrowUp')) return 'slider intercepted';
              press('Escape');
            }
            """)
    }

    @Test func returningFromMoreToTheToolbarClosesTheTrayWithoutStealingFocus() async throws {
        try await checkPage("""
            for (const toolbarStyle of ['A', 'B']) {
              render({...state, toolbarStyle});
              resize(320);
              $('more').focus();
              press('ArrowDown');
              if (!tray.contains(document.activeElement)) return 'enter ' + toolbarStyle;
              $('pin').focus();
              if (!tray.hidden || $('more').getAttribute('aria-expanded') !== 'false')
                return 'close ' + toolbarStyle;
              if (document.activeElement !== $('pin')) return 'preserve focus ' + toolbarStyle;
            }
            """)
    }

}
