import SwiftUI
import AppKit

/// Holds original native events until the inserted field can accept focus. Keeping this
/// queue independent from AppKit lets the headless fixture check ordering and cancellation.
struct SearchFocusQueue<Event> {
    private(set) var awaiting = false
    private var events: [Event] = []
    mutating func request(_ event: Event? = nil) {
        awaiting = true
        if let event { events.append(event) }
    }
    mutating func append(_ event: Event) { events.append(event) }
    mutating func ready() -> [Event] {
        let pending = events
        cancel()
        return pending
    }
    mutating func cancel() { awaiting = false; events.removeAll() }
}

final class PanelUI: ObservableObject {
    @Published var searching = false
    @Published var query = ""
    weak var window: NSWindow?
    weak var searchField: NSSearchField?
    weak var resultFocus: NSView?
    var keyMonitor: Any?
    private var focus = SearchFocusQueue<NSEvent>()
    let preview = SearchPreviewController()

    var composing: Bool { (window?.firstResponder as? NSTextView)?.hasMarkedText() == true }
    var resultsFocused: Bool { resultFocus != nil && window?.firstResponder === resultFocus }

    func beginSearch(typing event: NSEvent? = nil) {
        focus.request(event)
        searching = true
        focusSearch()
    }

    func bufferPendingInput(_ event: NSEvent) -> Bool {
        guard searching, focus.awaiting, event.keyCode != 53,
              event.modifierFlags.intersection([.command, .control]).isEmpty else { return false }
        focus.append(event)
        return true
    }

    func focusSearch() {
        guard searching, focus.awaiting, let field = searchField, let window = field.window,
              window.makeFirstResponder(field) else { return }
        self.window = window
        // Post in reverse at the front so the first original event is delivered first,
        // ahead of later queued typing. AppKit retains Shift and IME interpretation.
        for event in focus.ready().reversed() { NSApp.postEvent(event, atStart: true) }
    }

    func endSearch() {
        searching = false
        query = ""
        focus.cancel()
        window?.makeFirstResponder(nil)
    }
}

/// Native field editor keeps marked text and input-method cancellation in AppKit.
struct PanelSearchField: NSViewRepresentable {
    @ObservedObject var ui: PanelUI
    final class Field: NSSearchField {
        var mounted: (() -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { mounted?() }
        }
    }
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        let ui: PanelUI
        init(_ ui: PanelUI) { self.ui = ui }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            ui.query = field.stringValue
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(ui) }
    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.mounted = { [weak ui] in ui?.focusSearch() }
        field.placeholderString = "Search all files"
        field.controlSize = .small
        field.font = .systemFont(ofSize: 11)
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        ui.searchField = field
        return field
    }
    func updateNSView(_ field: Field, context: Context) {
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
