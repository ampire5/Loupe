#if DEBUG
import AppKit
import WebKit
import LoupeCore
import QuartzCore

@MainActor final class CollectionComparison: NSObject {
    enum Failure: Error { case timeout, fallback, empty, scroll, interaction }
    static var waiting = false
    static var stamp: Double?
    static func picture() {
        if waiting && stamp == nil { stamp = CACurrentMediaTime() }
    }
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
    private var frames = [Double]()
    private var started = 0.0
    private var scroll: NSScrollView?
    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        frames.append(now)
        let y = min(6000, (now - started) * 2000)
        scroll?.contentView.scroll(to: NSPoint(x: 0, y: y))
        if y >= 6000 { link.invalidate() }
    }
    static func run() async throws {
        let useWeb = CommandLine.arguments.contains("--svelte")
        let store = ThumbnailStore(directory: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/Loupe"),
            reader: FileReader(threads: 1), thumbSize: 512, limitBytes: 2 << 30)
        let win = NSWindow(contentRect: NSRect(x:0,y:0,width:1180,height:770), styleMask:[.titled,.resizable], backing:.buffered, defer:false)
        win.title = useWeb ? "Collections · Svelte" : "Collections · SwiftUI"
        win.level = .floating
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        status("base")
        let start = CACurrentMediaTime()
        var subset = 0, frame: URL?
        waiting = true
        let page = LibraryPage(store: store, language: { true }) { groups,_,_ in subset = groups.count }
        page.state.webEnabled = useWeb
        page.state.openFrame = { _, current in frame = current }
        win.contentView = page
        func webView() -> WKWebView? { children(page).compactMap { $0 as? WKWebView }.first }
        func waitForPicture(_ label: String, _ screen: String, _ from: Double) async throws {
            while CACurrentMediaTime()-from < 12 {
                if page.state.webEnabled != useWeb { throw Failure.fallback }
                if useWeb {
                    if let web = webView(), (try? await web.evaluateJavaScript("document.body?.dataset.screen === '\(screen)' && [...document.images].some(x=>x.naturalWidth>0)")) as? Bool == true {
                        stamp = CACurrentMediaTime()
                    }
                }
                if let stamp {
                    print("IMAGE",label,Int((stamp-from)*1000))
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
            stamp = nil
            let t = CACurrentMediaTime()
            page.state.push(.sets)
            try await waitForPicture("sets","sets",t)
            try await Task.sleep(for:.milliseconds(600))
            if round == 2 {
                status("grid")
                var intervals = [Double]()
                if let web = webView() {
                    let result = try await web.callAsyncJavaScript("""
                    const frames=[];const start=performance.now();
                    await new Promise(done=>{const timeout=setTimeout(done,5000);function run(){
                    const t=performance.now();frames.push(t);
                    scrollTo(0,Math.min(6000,2*(t-start)));
                    if(t-start<3000)requestAnimationFrame(run);else done()
                    }requestAnimationFrame(run)});
                    return [scrollY,...frames]
                    """, arguments:[:], in:nil, contentWorld:.page) as? [Double] ?? []
                    print("SCROLL",result.first ?? -1)
                    guard result.first ?? 0 > 5900 else { throw Failure.scroll }
                    intervals = zip(result.dropFirst(2),result.dropFirst()).map(-)
                } else {
                    let probe = CollectionComparison()
                    probe.scroll = children(page).compactMap { $0 as? NSScrollView }.max {
                        ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
                    }
                    guard let scroll = probe.scroll else { throw Failure.scroll }
                    probe.started = CACurrentMediaTime()
                    let link = win.displayLink(target:probe,selector:#selector(tick(_:)))
                    link.add(to:.main,forMode:.common)
                    try await Task.sleep(for:.milliseconds(3250))
                    link.invalidate()
                    print("SCROLL",scroll.contentView.bounds.minY)
                    guard scroll.contentView.bounds.minY > 5900 else { throw Failure.scroll }
                    intervals = zip(probe.frames.dropFirst(),probe.frames).map { ($0-$1)*1000 }
                }
                let times = intervals.sorted()
                guard !times.isEmpty else { throw Failure.scroll }
                print("INTERVAL",times.count,times[times.count/2],times[times.count*95/100],times.last!,times.filter{$0>33.34}.count)
                status("scrolled")
                if let web = webView() { _ = try await web.evaluateJavaScript("scrollTo(0,0)") }
                else {
                    for scroll in children(page).compactMap({ $0 as? NSScrollView }) {
                        scroll.contentView.scroll(to: .zero)
                    }
                }
                try await Task.sleep(for: .milliseconds(250))
            }
            stamp = nil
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
            try await Task.sleep(for:.milliseconds(150))
            let hit = try await web.evaluateJavaScript("""
            (()=>{const t=document.querySelector('.track');const r=t.getBoundingClientRect();
            t.dispatchEvent(new PointerEvent('pointermove',{bubbles:true,clientX:r.left+r.width*.6,clientY:r.top+5}));return !!t})()
            """)
            try await Task.sleep(for:.milliseconds(400))
            print("tooltip",try await web.evaluateJavaScript("JSON.stringify([document.body.dataset.failure,document.querySelector('aside img')?.naturalWidth,document.querySelector('.track').disabled,document.body.dataset.imageError,document.querySelector('.track').getBoundingClientRect().width,document.querySelector('.track b')?.style.left])") as? String ?? "-")
            let number = try await web.evaluateJavaScript("Number(document.querySelector('aside span')?.textContent.slice(1)??0)") as? Int ?? 0
            _ = try await web.evaluateJavaScript("""
            (()=>{const t=document.querySelector('.track');const r=t.getBoundingClientRect();
            t.dispatchEvent(new MouseEvent('click',{bubbles:true,clientX:r.left+r.width*.6,detail:1}));
            document.querySelector('.count').click()})()
            """)
            try await Task.sleep(for:.milliseconds(300))
            print("INTERACTION",hit as? Bool ?? false,number,subset,frame != nil)
            guard number>0, m.names.indices.contains(number-1), frame?.lastPathComponent==m.names[number-1],subset>0 else {throw Failure.interaction}
        }
        status("done")
    }
}
#endif
