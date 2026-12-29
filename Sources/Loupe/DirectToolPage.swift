import AppKit
import HomeScreenKit
import LoupeCore
import StashKitUI

/// Keeps custom source pages mounted across visits to the grid and viewer.
@MainActor final class DirectToolPage: NSView {
    private final class Page: NSView {
        let content: NSView
        let library: StashLibraryView?
        weak var savedFocus: NSView?
        private let onFilter: (Int) -> Void

        init(content: NSView, filters: [String], onFilter: @escaping (Int) -> Void) {
            self.content = content
            self.onFilter = onFilter
            library = content.subviews.compactMap { $0 as? StashLibraryView }.first
            super.init(frame: .zero)
            content.translatesAutoresizingMaskIntoConstraints = true
            needsLayout = true
            addSubview(content)
            if !filters.isEmpty {
                let control = NSSegmentedControl(labels: filters, trackingMode: .selectOne, target: self,
                                                 action: #selector(selectFilter(_:)))
                control.selectedSegment = 0
                control.sizeToFit()
                addSubview(control)
                sections = control
            }
        }

        private var sections: NSSegmentedControl?

        override func layout() {
            super.layout()
            var area = bounds
            if let sections {
                let height = sections.frame.height
                sections.setFrameOrigin(NSPoint(x: floor(bounds.midX - sections.frame.width / 2),
                                                y: bounds.maxY - height - 8))
                area.size.height = max(0, area.height - height - 16)
            }
            if content.frame != area { content.frame = area }
        }

        required init?(coder: NSCoder) { nil }

        @objc private func selectFilter(_ sender: NSSegmentedControl) {
            onFilter(sender.selectedSegment)
        }

        func setPresented(_ presented: Bool) {
            guard isHidden == presented else { return }
            if !presented, let window {
                let focused: NSView?
                if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
                    focused = editor.delegate as? NSView
                } else {
                    focused = window.firstResponder as? NSView
                }
                if let focused, focused.isDescendant(of: self) {
                    savedFocus = focused
                    window.makeFirstResponder(nil)
                }
            }
            if presented { isHidden = false }
            // StashKit's local mouse monitor checks its own view's hidden flag.
            library?.isHidden = !presented
            setAccessibilityHidden(!presented)
            if !presented { isHidden = true }
        }
    }

    private let source: LoupeHomeSource
    private let focusLibrary: () -> Void
    private var pages: [String: Page] = [:]
    private var activeID: String?
    var lookup: ((String) -> HomeSourceInfo)?

    init(source: LoupeHomeSource, focusLibrary: @escaping () -> Void) {
        self.source = source
        self.focusLibrary = focusLibrary
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    static func supports(_ location: BrowserLocation) -> Bool {
        guard case .source(let id) = location else { return false }
        return id == LibraryPage.sourceID || id == HomeCollections.everything || id == HomeCollections.webImages || id == HomeCollections.stash
    }

    @discardableResult
    func show(_ location: BrowserLocation) -> Bool {
        guard Self.supports(location), case .source(let id) = location else { return false }
        // Library settings can replace its view. Query the current library on every visit.
        if pages[id] == nil || id == HomeCollections.stash {
            let item = lookup?(id) ?? source.info(for: id)
            if pages[id]?.content !== item.page {
                if activeID == id { park() }
                pages.removeValue(forKey: id)?.removeFromSuperview()
            }
            guard let content = item.page else { return false }
            if pages[id] == nil {
                let page = Page(content: content, filters: item.pageFilters) { [weak self] index in
                    self?.source.pageFilterChosen(index, in: id)
                }
                page.setPresented(false)
                // A retained tool may have a strong intrinsic size. Isolate that
                // constraint system so it cannot resize the window or hidden grid.
                page.translatesAutoresizingMaskIntoConstraints = true
                page.autoresizingMask = [.width, .height]
                page.frame = bounds
                addSubview(page)
                pages[id] = page
            }
        }
        guard activeID != id else { return true }
        if let activeID { pages[activeID]?.setPresented(false) }
        activeID = id
        isHidden = false
        pages[id]?.setPresented(true)
        return true
    }

    func park() {
        if let activeID { pages[activeID]?.setPresented(false) }
        activeID = nil
        isHidden = true
    }

    func focusPage() {
        guard let activeID, let page = pages[activeID], let window, !isHiddenOrHasHiddenAncestor else { return }
        if let focused = page.savedFocus, focused.isDescendant(of: page), !focused.isHiddenOrHasHiddenAncestor,
           window.makeFirstResponder(focused) { return }
        if activeID == HomeCollections.stash { focusLibrary() }
        else { window.makeFirstResponder(page.content) }
    }
}
