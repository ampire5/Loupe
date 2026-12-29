import AppKit
import HomeScreenKit

extension Notification.Name {
    static let missionToolbarStyleChanged = Notification.Name("Loupe.missionToolbarStyleChanged")
}

enum MissionToolbarStyle: String, CaseIterable {
    case compact = "A", labeled = "B"
    @MainActor static var current: Self {
        get { Self(rawValue: UserDefaults.standard.string(forKey: "missionToolbarStyle") ?? "") ?? .compact }
        set {
            guard newValue != current else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: "missionToolbarStyle")
            NotificationCenter.default.post(name: .missionToolbarStyleChanged, object: nil)
        }
    }
}

@MainActor final class MissionToolbarMenu: NSObject, NSMenuDelegate {
    static let shared = MissionToolbarMenu()

    func make() -> NSMenu {
        let menu = NSMenu(title: "Toolbar Appearance")
        menu.delegate = self
        for style in MissionToolbarStyle.allCases {
            let item = menu.addItem(withTitle: style == .compact ? "Compact" : "Icons and Labels",
                                    action: #selector(choose(_:)), keyEquivalent: "")
            item.representedObject = style.rawValue
            item.target = self
        }
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            item.state = item.representedObject as? String == MissionToolbarStyle.current.rawValue ? .on : .off
        }
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String, let style = MissionToolbarStyle(rawValue: key) else { return }
        MissionToolbarStyle.current = style
    }

    func popUp(_ point: NSPoint, in view: NSView, owner: NSWindow? = nil) {
        let target = owner ?? view.window
        DispatchQueue.main.async { [weak view, weak target] in
            guard let view, view.window != nil, target?.isKeyWindow == true, !view.isHiddenOrHasHiddenAncestor else { return }
            MissionToolbarMenu.shared.make().popUp(positioning: nil, at: point, in: view)
        }
    }
}

@MainActor final class MissionHeaderStyle: NSObject {
    private weak var header: MissionNavigationBar?
    private let height: NSLayoutConstraint
    var changed: (() -> Void)?

    init(_ header: MissionNavigationBar) {
        self.header = header
        height = header.heightAnchor.constraint(equalToConstant: 48)
        super.init()
        header.menu = MissionToolbarMenu.shared.make()
        apply()
        height.isActive = true
        NotificationCenter.default.addObserver(self, selector: #selector(apply), name: .missionToolbarStyleChanged, object: nil)
    }

    @objc private func apply() {
        guard let header else { return }
        header.setToolbarStyle(MissionToolbarStyle.current.rawValue)
        height.constant = header.preferredHeight
        changed?()
    }
}

/// Let AppKit handle the real title bar. Extend its zoom action only to
/// unoccupied parts of the custom navigation bar and tab strip.
@MainActor enum MissionTitleAction {
    static func isBackground(_ hit: NSView) -> Bool {
        var view: NSView? = hit
        while let item = view {
            if let strip = item as? MissionTabStrip { return strip.isTitleBackground(hit) }
            if item is MissionNavigationBar || item is MissionTabMount || FolderChrome67.isHeader(item) { return true }
            if let label = item as? NSTextField {
                if label.isEditable || label.isSelectable { return false }
            } else if item is NSControl || item is NSTextView { return false }
            view = item.superview
        }
        return false
    }

    static func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .leftMouseDown, event.clickCount == 2, accepts(event, in: window) else { return false }
        return zoom(window)
    }

    static func canDrag(_ event: NSEvent, in window: NSWindow) -> Bool {
        event.type == .leftMouseDown && event.clickCount == 1 && window.isMovable &&
        !window.styleMask.contains(.fullScreen) && window.attachedSheet == nil &&
        !window.inLiveResize && accepts(event, in: window)
    }

    private static func accepts(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.window === window,
              event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
              // Full-size content can put a draggable header behind a titlebar
              // accessory. Leave its events to AppKit and the actual hit view.
              !window.titlebarAccessoryViewControllers.contains(where: { accessory in
                  let view = accessory.view
                  return !accessory.isHidden && view.window === window &&
                      view.visibleRect.contains(view.convert(event.locationInWindow, from: nil))
              }),
              let root = window.contentView, let parent = root.superview,
              let hit = root.hitTest(parent.convert(event.locationInWindow, from: nil)),
              isBackground(hit) else { return false }
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let button = window.standardWindowButton(type), !button.isHiddenOrHasHiddenAncestor,
               button.bounds.contains(button.convert(event.locationInWindow, from: nil)) { return false }
        }
        return true
    }

    @discardableResult static func zoom(_ window: NSWindow) -> Bool {
        guard window.styleMask.contains(.resizable), !window.styleMask.contains(.fullScreen),
              window.attachedSheet == nil, !window.inLiveResize else { return false }
        window.performZoom(nil)
        return true
    }
}

/// Point sizes shared by native folder chrome and Metal text masks.
enum GridTextSize: String, CaseIterable, Sendable {
    case compact, standard, large

    var nameSize: CGFloat {
        switch self {
        case .compact: 11
        case .standard: 12
        case .large: 14
        }
    }
    var detailSize: CGFloat { nameSize - 2 }
    var badgeSize: CGFloat { self == .large ? 11 : nameSize - 2 }
    static let changed = Notification.Name("Loupe.gridTextSizeChanged")
    private static let key = "mission-grid-text-size"
    @MainActor static var current = Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .standard {
        didSet {
            guard current != oldValue else { return }
            UserDefaults.standard.set(current.rawValue, forKey: key)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }
}

@MainActor final class GridTextMenu: NSObject, NSMenuDelegate {
    static let shared = GridTextMenu()
    func make() -> NSMenu {
        let menu = NSMenu(title: "Grid Text Size")
        menu.delegate = self
        for size in GridTextSize.allCases {
            let item = menu.addItem(withTitle: size.rawValue.capitalized, action: #selector(choose(_:)), keyEquivalent: "")
            item.representedObject = size.rawValue
            item.target = self
        }
        menuNeedsUpdate(menu)
        return menu
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            item.state = item.representedObject as? String == GridTextSize.current.rawValue ? .on : .off
        }
    }
    @objc private func choose(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String, let size = GridTextSize(rawValue: key) else { return }
        GridTextSize.current = size
    }
}
