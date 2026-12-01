import SwiftUI
import AppKit

final class PanelUI: ObservableObject {
    @Published var searching = false
    @Published var query = ""
    weak var window: NSWindow?
    weak var searchField: NSSearchField?
    weak var resultFocus: NSView?
    var keyMonitor: Any?
    let preview = SearchPreviewController()

    var composing: Bool { (window?.firstResponder as? NSTextView)?.hasMarkedText() == true }
    var resultsFocused: Bool { resultFocus != nil && window?.firstResponder === resultFocus }

    func beginSearch() {
        searching = true
        DispatchQueue.main.async { [weak self] in
            guard let self, searching, let field = searchField else { return }
            window?.makeFirstResponder(field)
        }
    }

    func endSearch() {
        searching = false
        query = ""
        window?.makeFirstResponder(nil)
    }
}

/// Native field editor keeps marked text and input-method cancellation in AppKit.
struct PanelSearchField: NSViewRepresentable {
    @ObservedObject var ui: PanelUI
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        let ui: PanelUI
        init(_ ui: PanelUI) { self.ui = ui }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            ui.query = field.stringValue
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(ui) }
    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search all files"
        field.controlSize = .small
        field.font = .systemFont(ofSize: 11)
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        ui.searchField = field
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) {
        ui.searchField = field
        // Replacing a marked string would commit or destroy an active IME composition.
        if !ui.composing && field.stringValue != ui.query { field.stringValue = ui.query }
    }
}

/// Tab moves from the search editor to this result-list responder. The highlighted row
/// is the keyboard target; Shift-Tab returns to the editor without losing the query.
struct SearchResultFocus: NSViewRepresentable {
    let ui: PanelUI
    final class V: NSView {
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { /* Routed by the panel's key monitor. */ }
    }
    func makeNSView(context: Context) -> V {
        let view = V()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.list)
        view.setAccessibilityLabel("Search results")
        ui.resultFocus = view
        return view
    }
    func updateNSView(_ view: V, context: Context) { ui.resultFocus = view }
}

/// Pure routing rules are shared by the event monitor and the headless search fixture.
enum PanelSearchKey: Equatable {
    case focus, close, preview, move(Int), open(reveal: Bool), results, editor, type(String), none

    static func route(code: UInt16, characters: String, command: Bool, control: Bool,
                      option: Bool, shift: Bool, searching: Bool, composing: Bool,
                      editing: Bool, resultsFocused: Bool) -> Self {
        if composing { return .none }
        if command && !control && !option && characters.lowercased() == "f" { return .focus }
        if searching {
            if command && !control && !option && characters.lowercased() == "y" { return .preview }
            if code == 49 && resultsFocused && !command && !control && !option { return .preview }
            if code == 53 { return .close }
            if !command && !control && !option {
                if code == 48 { return shift ? .editor : .results }
                if code == 125 { return .move(1) }
                if code == 126 { return .move(-1) }
            }
            if (code == 36 || code == 76) && !control && !option { return .open(reveal: command) }
        } else if !editing && !command && !control && !option &&
                    !characters.isEmpty && characters.unicodeScalars.allSatisfy({ !$0.properties.isWhitespace && $0.value >= 32 && $0.value < 0xF700 }) {
            return .type(characters)
        }
        return .none
    }
}
