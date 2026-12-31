import SwiftUI
import AppKit

/// The toolbar's search field: a standard Mac search field the window can move the keyboard
/// into and out of. (SwiftUI's focus tracking doesn't reliably reach a text field in a macOS
/// toolbar, which left the keyboard stuck in it.)
///
/// Keys inside it: Return or ↓ goes to the results (normal keys again), ⇧Return also searches
/// the server, Esc leaves search.
struct SearchBox: NSViewRepresentable {
    @Binding var text: String
    /// True while the keyboard is in the field (single-key commands pause meanwhile).
    @Binding var isEditing: Bool
    let controller: SearchBoxController
    var prompt = "Search"
    var onReturn: () -> Void = {}
    var onShiftReturn: () -> Void = {}
    var onEscape: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> FocusReportingSearchField {
        let field = FocusReportingSearchField()
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.sendsWholeSearchString = false
        field.onFocus = { [weak coordinator = context.coordinator] in
            coordinator?.parent.isEditing = true
        }
        field.onFocusChange = { [weak coordinator = context.coordinator] editing in
            guard let coordinator, coordinator.parent.isEditing != editing else { return }
            coordinator.parent.isEditing = editing
        }
        controller.field = field
        return field
    }

    func updateNSView(_ field: FocusReportingSearchField, context: Context) {
        context.coordinator.parent = self
        controller.field = field
        if field.stringValue != text {
            field.stringValue = text
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SearchBox

        init(parent: SearchBox) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        /// Sent whenever the keyboard leaves the field, edited or not.
        func controlTextDidEndEditing(_ notification: Notification) {
            parent.isEditing = false
        }

        /// The field's ⓧ button.
        func searchFieldDidEndSearching(_ sender: NSSearchField) {
            parent.text = ""
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    parent.onShiftReturn()
                } else {
                    parent.onReturn()
                }
                return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onReturn()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape()
                return true
            default:
                return false
            }
        }
    }
}

/// An NSSearchField that says when it gets the keyboard (its delegate only hears about edits
/// and the keyboard leaving).
///
/// It also watches the window's keyboard focus, and says whenever it has or hasn't got it. The
/// delegate's word can miss the keyboard leaving (searching, opening a result, and coming back
/// from another app left the single-key commands paused as if you were still typing here).
final class FocusReportingSearchField: NSSearchField {
    var onFocus: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    private var focusWatch: NSKeyValueObservation?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusWatch = window?.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
            // (Reported after the change settles, not in the middle of AppKit's own switching.)
            DispatchQueue.main.async { self?.reportFocus(in: window) }
        }
    }

    /// Whether the keyboard is in this field: its field editor is the window's first responder.
    private func reportFocus(in window: NSWindow) {
        guard window === self.window else { return }
        let editor = currentEditor()
        onFocusChange?(editor != nil && window.firstResponder === editor)
    }
}

/// Lets the window put the keyboard in the search field (/, ⌥⌘F) and take it out again.
@MainActor
final class SearchBoxController {
    fileprivate weak var field: NSSearchField?

    /// Moves the keyboard into the field, with what's there selected so typing replaces it.
    func focus() {
        guard let field, let window = field.window else { return }
        window.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    /// Takes the keyboard out of the field, back to the window, so single-key commands work.
    func leave() {
        guard let field, let window = field.window, field.currentEditor() != nil else { return }
        window.makeFirstResponder(nil)
    }
}
