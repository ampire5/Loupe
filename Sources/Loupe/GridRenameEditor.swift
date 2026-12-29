import AppKit

@MainActor
final class GridRenameEditor: NSObject, NSTextFieldDelegate {
    private var field: NSTextField?
    private var finish: ((String?) -> Void)?

    func begin(in parent: NSView, frame: CGRect, name: String, selectionLength: Int,
               finish: @escaping (String?) -> Void) {
        cancel()
        guard let window = parent.window else {
            finish(nil)
            return
        }

        let field = NSTextField(string: name)
        field.frame = frame
        field.setAccessibilityLabel("Rename")
        field.delegate = self
        parent.addSubview(field)
        self.field = field
        self.finish = finish

        guard window.makeFirstResponder(field), let editor = field.currentEditor() else {
            complete(nil, endEditing: true)
            return
        }
        editor.selectedRange = NSRange(location: 0, length: min(max(0, selectionLength), name.utf16.count))
    }

    func cancel() {
        finish = nil
        complete(nil, endEditing: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === field else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            complete(textView.string, endEditing: true)
        case #selector(NSResponder.cancelOperation(_:)):
            complete(nil, endEditing: true)
        default:
            return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let source = notification.object as? NSTextField, source === field else { return }
        complete(nil, endEditing: false)
    }

    private func complete(_ name: String?, endEditing: Bool) {
        guard let field else { return }
        let callback = finish
        self.field = nil
        finish = nil
        field.delegate = nil
        if endEditing { field.abortEditing() }
        field.removeFromSuperview()
        callback?(name)
    }
}
