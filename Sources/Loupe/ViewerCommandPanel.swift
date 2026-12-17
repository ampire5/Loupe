import AppKit
import WebKit
import SlotModel

/// One retained command row per pilot viewer. Pixels and tab dragging stay native.
@MainActor final class ViewerCommandPanel: NSView, WKNavigationDelegate {
    private final class Relay: NSObject, WKScriptMessageHandler {
        weak var owner: ViewerCommandPanel?
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let owner, message.webView === owner.web, message.frameInfo.isMainFrame,
                  let body = message.body as? [String: Any], let id = body["id"] as? String,
                  let value = body["value"] as? Double, value.isFinite,
                  let x = body["x"] as? Double, let y = body["y"] as? Double, x.isFinite, y.isFinite,
                  owner.acceptsCommands
            else { return }
            let point = NSPoint(x: x, y: owner.web.isFlipped ? y : owner.web.bounds.height - y)
            if id == "expand" { owner.expand(value == 1, contentHeight: y) }
            else if id == "trayHeight" {
                if owner.tracking { owner.resizeTray(y) }
            }
            else { owner.command?(id, value, point, body["keyboard"] as? Bool == true) }
        }
    }

    let web: WKWebView
    let tabs = NSView()
    var command: ((String, Double, NSPoint, Bool) -> Void)?
    var changed: (() -> Void)?
    var onTrayClosed: (() -> Void)?
    private(set) var ready = false
    private(set) var active = false
    private var rowHeight: NSLayoutConstraint!
    private var tabHeight: NSLayoutConstraint!
    private var navigation: WKNavigation?
    private var retried = false
    private var activation = 0
    private var sending = false
    private var pending: [String: Any]?
    private var last: NSDictionary?
    private var expanded = false
    private var outsideClick: Any?
    private var trayResizeObserver: NSObjectProtocol?
    private var trayContentHeight: CGFloat = 0
    private var styleObserver: NSObjectProtocol?
    private var toolbarStyle = MissionToolbarStyle.current.rawValue

    private var toolbarHeight: CGFloat { toolbarStyle == "B" ? 68 : 50 }

    deinit {
        MainActor.assumeIsolated {
            if let outsideClick { NSEvent.removeMonitor(outsideClick) }
            if let trayResizeObserver { NotificationCenter.default.removeObserver(trayResizeObserver) }
            if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) }
        }
    }

    var acceptsCommands: Bool {
        guard ready, active, shown, !isHiddenOrHasHiddenAncestor, let window = hostWindow ?? window,
              window.isVisible, window.isKeyWindow, !window.isMiniaturized, window.attachedSheet == nil else { return false }
        return window.tabGroup?.selectedWindow.map { $0 === window } ?? true
    }

    func collapse() {
        guard expanded else { return }
        expand(false)
        web.evaluateJavaScript(borrowed ? "window.missionRow?.expand(false)" : "expand(false)", completionHandler: nil)
    }
    var ownsInput: Bool {
        guard shown, let focused = (hostWindow ?? window)?.firstResponder as? NSView else { return false }
        return focused === web || focused.isDescendant(of: web)
    }
    var tracking: Bool { expanded }
    private let borrowed: Bool
    private let slot = NSView()

    override convenience init(frame: NSRect) { self.init(frame: frame, shared: nil) }

    init(frame frameRect: NSRect, shared: WKWebView?) {
        borrowed = shared != nil
        let config = shared?.configuration ?? WKWebViewConfiguration()
        let relay = Relay()
        config.userContentController.add(relay, name: "viewer")
        web = shared ?? WKWebView(frame: .zero, configuration: config)
        super.init(frame: frameRect)
        wantsLayer = true
        relay.owner = self
        isHidden = true
        translatesAutoresizingMaskIntoConstraints = false
        let surface: NSView = borrowed ? slot : web
        for view in [tabs, surface] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
            view.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
            view.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        }
        tabHeight = tabs.heightAnchor.constraint(equalToConstant: 0)
        rowHeight = surface.heightAnchor.constraint(equalToConstant: toolbarHeight)
        NSLayoutConstraint.activate([tabs.topAnchor.constraint(equalTo: topAnchor), tabHeight,
            surface.topAnchor.constraint(equalTo: tabs.bottomAnchor), rowHeight, surface.bottomAnchor.constraint(equalTo: bottomAnchor)])
        styleObserver = NotificationCenter.default.addObserver(forName: .missionToolbarStyleChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateToolbarStyle() }
        }
        if borrowed { ready = true; return }
        web.navigationDelegate = self
        loadPage()
    }

    private func loadPage() {
        navigation = web.loadHTMLString(String(decoding: PackageResources.viewer_html, as: UTF8.self)
            .replacingOccurrences(of: "id=\"neighbors\" hidden", with: NeighborOverview.enabled ? "id=\"neighbors\"" : "id=\"neighbors\" hidden"), baseURL: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    var heightChanged: (() -> Void)?
    weak var hostWindow: NSWindow?
    var totalHeight: CGFloat { tabHeight.constant + rowHeight.constant }
    var headerHeight: CGFloat { tabHeight.constant + toolbarHeight }

    private func updateToolbarStyle() {
        let style = MissionToolbarStyle.current.rawValue
        guard toolbarStyle != style else { return }
        toolbarStyle = style
        collapse()
        rowHeight.constant = toolbarHeight
        heightChanged?()
        if let state = last as? [String: Any] { publish(state) }
    }

    func resizeTabs(_ height: CGFloat) {
        if tabHeight.constant != height {
            tabHeight.constant = height
            if expanded { fitTray() }
            heightChanged?()
        }
    }

    private(set) var shown = false
    private var transition = 0

    override func hitTest(_ point: NSPoint) -> NSView? {
        shown ? super.hitTest(point) : nil
    }

    func present(_ enabled: Bool, visible: Bool, animated: Bool = false) {
        let visible = enabled && visible
        if active && !enabled { activation &+= 1 }
        if borrowed && enabled != active {
            if enabled {
                web.removeFromSuperview()
                slot.addSubview(web)
                NSLayoutConstraint.activate([web.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
                    web.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
                    web.topAnchor.constraint(equalTo: slot.topAnchor),
                    web.bottomAnchor.constraint(equalTo: slot.bottomAnchor)])
                web.isHidden = false
            } else {
                web.evaluateJavaScript("window.missionRow?.hide()", completionHandler: nil)
            }
        }
        active = enabled
        if !visible { collapse() }
        if !enabled { last = nil; pending = nil }
        guard shown != visible || (!enabled && !isHidden) else { return }
        let start = StripVisibilityMotion.state(of: self, enteringFromEdge: false)
        let distance = max(toolbarHeight, bounds.height)
        let initial = isHidden ? StripVisibilityMotion.State(opacity: 0, y: distance) : start
        transition &+= 1
        let token = transition
        shown = visible
        setAccessibilityHidden(!visible)
        if visible { isHidden = false }
        alphaValue = visible ? 1 : 0
        StripVisibilityMotion.animate(self, from: initial, shown: visible, slides: true,
            duration: animated ? (visible ? SlotMotion.duration : SlotMotion.fade) : 0,
            exitTravel: distance) { [weak self] in
                guard let self, self.transition == token else { return }
                self.isHidden = !self.shown
            }
    }

    private func resizeTray(_ height: CGFloat) {
        trayContentHeight = height
        fitTray()
    }

    private func fitTray() {
        let available = max(toolbarHeight, (hostWindow?.contentView?.bounds.height ?? superview?.bounds.height ?? 300) - tabHeight.constant - 40)
        let fitted = min(available, 220, toolbarHeight + max(0, trayContentHeight.rounded(.up)))
        if rowHeight.constant != fitted { rowHeight.constant = fitted; heightChanged?() }
    }

    private func expand(_ open: Bool, contentHeight: CGFloat = 0) {
        let wasExpanded = expanded
        if let outsideClick { NSEvent.removeMonitor(outsideClick); self.outsideClick = nil }
        if let trayResizeObserver {
            NotificationCenter.default.removeObserver(trayResizeObserver)
            self.trayResizeObserver = nil
        }
        if open {
            if let window = hostWindow ?? window {
                trayResizeObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResizeNotification, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.fitTray() }
                }
            }
            outsideClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    if let self, event.window === self.hostWindow, event.window !== self.window { self.collapse() }
                    else if let self, event.window === self.window,
                       !self.web.bounds.contains(self.web.convert(event.locationInWindow, from: nil)) { self.collapse() }
                }
                return event
            }
        }
        expanded = open
        if open {
            resizeTray(contentHeight)
        } else {
            rowHeight.constant = toolbarHeight
            if wasExpanded { heightChanged?(); onTrayClosed?() }
        }
    }

    func publish(_ snapshot: [String: Any]) {
        var state = snapshot
        state["toolbarStyle"] = toolbarStyle
        guard active, last?.isEqual(to: state) != true else { return }
        last = state as NSDictionary
        pending = state
        flush()
    }

    // Keep the grid document alive while the native canvas owns the image.
    private static let installRow: String = {
        let html = String(decoding: PackageResources.viewer_html, as: UTF8.self)
        guard let start = html.range(of: "<style>"), let script = html.range(of: "<script>"),
              let end = html.range(of: "</script>") else { return "throw Error('Viewer markup')" }
        let markup = html[start.lowerBound..<script.lowerBound].replacingOccurrences(of: ":root{", with: ":host{")
            .replacingOccurrences(of: "body{", with: ":host{")
        let source = html[script.upperBound..<end.lowerBound]
        return """
        if (!window.missionRow) {
            const host = document.createElement('div');
            host.id = 'missionViewerRow';
            host.style.cssText = 'position:fixed;inset:0;z-index:2147483647;display:none';
            document.body.append(host);
            const root = host.attachShadow({mode:'open'});
            root.innerHTML = \(String(reflecting: markup));
            root.createComment = document.createComment.bind(document);
            root.body = host;
            (function(document) {
                \(source)
                window.missionRow = {expand, hide(){host.style.display='none'}, show(s){host.style.display='block';render(s)}};
            })(root);
        }
        window.missionRow.show(state);
        """
    }()

    func documentReloaded() {
        guard borrowed else { return }
        installed = false
        ready = true
        last = nil
    }

    private var installed = false

    private func flush() {
        guard ready, active, borrowed || navigation != nil, !sending, let pending else { return }
        let navigation = self.navigation
        self.pending = nil
        sending = true
        let current = activation
        let script = borrowed ? (installed ? "window.missionRow.show(state)" : Self.installRow) : "render(state)"
        web.callAsyncJavaScript(script, arguments: ["state": pending], in: nil, in: .page) { [weak self] result in
            guard let self, self.navigation === navigation else { return }
            self.sending = false
            if case .success = result, self.borrowed { self.installed = true }
            if case .failure = result, self.borrowed && self.installed {
                self.installed = false
                if self.activation == current && self.pending == nil { self.pending = pending }
                self.flush()
            } else if case .failure = result, self.activation == current { self.failed() }
            else { self.flush() }
        }
    }

    private func failed() {
        if borrowed { ready = false; sending = false; changed?(); return }
        navigation = nil
        ready = false
        sending = false
        pending = nil
        last = nil
        if expanded { expand(false) }
        // The owner needs the active flag to unmount tabs and restore the native toolbar.
        changed?()
        if active { present(false, visible: false) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === web, let navigation, navigation === self.navigation else { return }
        ready = true
        changed?()
        flush()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === web, let navigation, navigation === self.navigation else { return }
        failed()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === web, let navigation, navigation === self.navigation else { return }
        failed()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === web else { return }
        // A pending render may have already reported this process loss.
        if navigation != nil { failed() }
        guard !retried else { return }
        retried = true
        loadPage()
    }
}
