#if DEBUG
import AppKit
import WebKit
import LoupeCore
import QuartzCore

@MainActor enum CollectionWebBench {
    enum Failure: Error { case timeout, unavailable, scroll, interaction }
    static func children(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { children($0) }
    }
    static func memory() -> Int {
        var usage = rusage_info_v4()
        withUnsafeMutablePointer(to: &usage) {
            _ = proc_pid_rusage(getpid(), RUSAGE_INFO_V4, UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self))
        }
        return Int(usage.ri_phys_footprint / 1048576)
    }
    static func status(_ label: String) {
        print("STATUS", label, memory(), Date().timeIntervalSince1970, getpid())
        fflush(stdout)
    }
    static func run() async throws {
        let store = ThumbnailStore(directory: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/Loupe"),
            reader: FileReader(threads: 1), thumbSize: 512, limitBytes: 2 << 30)
        let win = NSWindow(contentRect: NSRect(x:0,y:0,width:1180,height:770), styleMask:[.titled,.resizable], backing:.buffered, defer:false)
        win.title = "Collections · Svelte"
        win.level = .floating
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        status("base")
        let start = CACurrentMediaTime()
        var subset = 0, frame: URL?
        let page = LibraryPage(store: store, language: { true }) { groups,_,_ in subset = groups.count }
        page.state.openFrame = { _, current in frame = current }
        win.contentView = page
        func webView() -> WKWebView? { children(page).compactMap { $0 as? WKWebView }.first }
        func waitForPicture(_ label: String, _ screen: String, _ from: Double) async throws {
            while CACurrentMediaTime()-from < 12 {
                if !page.state.openError.isEmpty { throw Failure.unavailable }
                if let web = webView(), (try? await web.evaluateJavaScript("document.body?.dataset.screen === '\(screen)' && [...document.images].some(x=>x.naturalWidth>0)")) as? Bool == true {
                    print("IMAGE", label, Int((CACurrentMediaTime() - from) * 1000))
                    return
                }
                try await Task.sleep(for:.milliseconds(8))
            }
            throw Failure.timeout
        }
        try await waitForPicture("first","home",start)
        try await Task.sleep(for:.seconds(2))
        let sets = try await store.collectionSets()
        print("SETS",sets.count)
        status("home")
        for round in 0..<3 {
            let t = CACurrentMediaTime()
            page.state.push(.sets)
            try await waitForPicture("sets","sets",t)
            try await Task.sleep(for:.milliseconds(600))
            if round == 2 {
                status("grid")
                guard let web = webView() else { throw Failure.unavailable }
                if try await web.evaluateJavaScript("document.hidden") as? Bool == true {
                    // WebKit suspends animation frames for an occluded window.
                    let y = try await web.evaluateJavaScript("scrollTo(0,6000); scrollY") as? Double ?? 0
                    print("SCROLL", y, "hidden window, frame timing unavailable")
                    guard y > 5900 else { throw Failure.scroll }
                } else {
                    let result = try await web.callAsyncJavaScript("""
                    const frames=[];const start=performance.now();
                    await new Promise(done=>{const timeout=setTimeout(done,5000);function run(){
                    const t=performance.now();frames.push(t);
                    scrollTo(0,Math.min(6000,2*(t-start)));
                    if(t-start<3000)requestAnimationFrame(run);else done()
                    }requestAnimationFrame(run)});
                    return [scrollY,...frames]
                    """, arguments:[:], in:nil, contentWorld:.page) as? [Double] ?? []
                    print("SCROLL", result.first ?? -1)
                    guard result.first ?? 0 > 5900 else { throw Failure.scroll }
                    let intervals = zip(result.dropFirst(2), result.dropFirst()).map(-)
                    let times = intervals.sorted()
                    guard !times.isEmpty else { throw Failure.scroll }
                    print("INTERVAL",times.count,times[times.count/2],times[times.count*95/100],times.last!,times.filter{$0>33.34}.count)
                }
                status("scrolled")
                _ = try await web.evaluateJavaScript("scrollTo(0,0)")
                try await Task.sleep(for: .milliseconds(250))
            }
            let back = CACurrentMediaTime()
            page.state.back()
            try await waitForPicture("return","home",back)
            try await Task.sleep(for:.milliseconds(700))
        }
        status("returned")
        if let web = webView(), let set = sets.first(where: { $0.count > 40 && $0.month > 0 }) {
            let m = try await store.collectionMap(set)
            page.state.push(.set(set))
            try await Task.sleep(for:.seconds(1))
            _ = try await web.evaluateJavaScript("window.onerror=(m)=>document.body.dataset.failure=String(m); window.addEventListener('error',e=>{if(e.target.tagName==='IMG')document.body.dataset.imageError=e.target.src},true); document.querySelector('.track').scrollIntoView({block:'center'})")
            if try await web.evaluateJavaScript("document.hidden") as? Bool == true {
                try await Task.sleep(for: .seconds(1))
            } else {
                try await Task.sleep(for: .milliseconds(150))
            }
            let strip = try await web.evaluateJavaScript("""
            (() => {
              const input=document.querySelector('.seek input');
              if(!input) return false;
              input.value=3;
              input.dispatchEvent(new Event('input',{bubbles:true}));
              return document.querySelectorAll('.strip button').length === 9;
            })()
            """)
            guard strip as? Bool == true else { throw Failure.interaction }
            _ = try await web.evaluateJavaScript("document.querySelector('.seek .open').click()")
            try await Task.sleep(for:.milliseconds(200))
            guard frame?.lastPathComponent == m.names[3] else { throw Failure.interaction }
            frame = nil
            let hit = try await web.evaluateJavaScript("""
            (()=>{const t=document.querySelector('.track');const r=t.getBoundingClientRect();
            t.dispatchEvent(new PointerEvent('pointermove',{bubbles:true,clientX:r.left+r.width*.6,clientY:r.top+5}));return !!t})()
            """)
            // Timer throttling can delay the hover preview in a hidden web view.
            let deadline = ContinuousClock.now + .seconds(4)
            while ContinuousClock.now < deadline {
                if try await web.evaluateJavaScript("!!document.querySelector('aside img')?.naturalWidth") as? Bool == true { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            print("tooltip",try await web.evaluateJavaScript("JSON.stringify([document.body.dataset.failure,document.querySelector('aside img')?.naturalWidth,document.querySelector('.track').disabled,document.body.dataset.imageError,document.querySelector('.track').getBoundingClientRect().width,document.querySelector('.track b')?.style.left])") as? String ?? "-")
            let number = try await web.evaluateJavaScript("Number(document.querySelector('aside span')?.textContent.slice(1)??0)") as? Int ?? 0
            _ = try await web.evaluateJavaScript("""
            (()=>{const t=document.querySelector('.track');const r=t.getBoundingClientRect();
            t.dispatchEvent(new MouseEvent('click',{bubbles:true,clientX:r.left+r.width*.6,detail:1}));
            document.querySelector('.count').click()})()
            """)
            try await Task.sleep(for:.milliseconds(300))
            print("INTERACTION",hit as? Bool ?? false,number,subset,frame.flatMap { m.names.firstIndex(of: $0.lastPathComponent) }.map { $0 + 1 } ?? 0)
            guard number>0, m.names.indices.contains(number-1), frame?.lastPathComponent==m.names[number-1],subset>0 else {throw Failure.interaction}
        }
        status("done")
    }
}
#endif
