import SwiftUI
import AppKit

/// Settings' keyboard, terminal-style: every setting is a stop, and the keyboard moves a cursor
/// from stop to stop whatever the Mac's Keyboard Navigation setting (which otherwise lets Tab
/// reach only text fields).
///
/// - ↑ / ↓: in the section list, the sections; in a list (accounts, rules…) or an account
///   choice, the next or previous one; elsewhere in a pane, the setting above or below.
/// - Tab / ⇧Tab: the next or previous stop, from the section list into the pane and round.
/// - Space / Return: toggle a checkbox, press a button (on a rule in the list, switch it on or off).
/// - ← / →: change a choice (a picker, a time, a date).
///
/// In a text field, letters, ← → and Return are the field's; Tab, ⇧Tab, ↑ and ↓ move on. In a
/// text box of several lines only Tab and ⇧Tab do.
@MainActor
@Observable
final class RetroFocus {
    enum Kind {
        /// The section list: ↑ ↓ move within it.
        case sections
        /// A list, or an account choice: one stop; ↑ ↓ choose within it, Tab moves on.
        case list
        case control
        case text
        case multiline
    }

    struct Handler {
        /// Space / Return.
        var activate: (() -> Void)? = nil
        /// ← (-1) / → (1).
        var adjust: ((Int) -> Void)? = nil
        /// ↑ (-1) / ↓ (1), for the section list.
        var vertical: ((Int) -> Void)? = nil
    }

    struct Stop {
        var frame: CGRect
        var kind: Kind
        var isEnabled: Bool
        /// Which part of the pane (`retroSection`): a list beside a form is gone through before
        /// the form, rather than row by row across both.
        var section: Int
        /// The view that placed it. Panes share ids (the account list in Snooze, Office Hours,
        /// and Vacation), and a pane going away mustn't take the next one's stops with it.
        var owner: UUID
        /// When that view appeared: of two with one id, the newer keeps it.
        var born: Date
    }

    /// ⌘[ and ⌘]: the section before or after (SettingsView), handled here so nothing else
    /// takes the keys too.
    @ObservationIgnored var stepSection: ((Int) -> Void)?

    /// A list's newly chosen row, to scroll into view (SettingsView watches it).
    var reveal: CGRect?

    /// For the status line: what was just saved (for a few seconds), and, in a pane with a Save
    /// button (Accounts, Vacation), that there are changes not saved yet.
    var confirmation: String?
    var unsavedNote: String?
    @ObservationIgnored private var confirmTask: Task<Void, Never>?

    /// Text views that aren't a RetroTextField or RetroTextEditor (the rich signature), by the
    /// stop they belong to, so typing in one is known to be there.
    @ObservationIgnored private var textOwners: [ObjectIdentifier: String] = [:]

    /// The stop with the cursor. Moving it off a text field takes the keyboard out of the field.
    var current: String? {
        didSet {
            guard current != oldValue else { return }
            let kind = current.flatMap { stops[$0]?.kind }
            if kind != .text && kind != .multiline, let window, window.firstResponder is NSText {
                window.makeFirstResponder(nil)
            }
        }
    }

    // Kept out of observation: they change as views lay out, which mustn't redraw anything.
    @ObservationIgnored private var stops: [String: Stop] = [:]
    /// Where each stop in the pane is within the pane's scrolling content, to scroll it into view.
    @ObservationIgnored private var paneFrames: [String: CGRect] = [:]
    /// Where each list row is in the pane (RetroList), to scroll a chosen one into view.
    @ObservationIgnored var rowFrames: [String: CGRect] = [:]
    @ObservationIgnored private var handlers: [String: Handler] = [:]
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored weak var window: NSWindow?

    static let space = "retroForm"
    /// The pane's scrolling content (SettingsView).
    static let paneSpace = "retroPane"
    static let sectionsID = "retro.sections"

    // MARK: Saving

    /// A setting was changed: in a pane that saves as it goes, say so for a moment. `delay`
    /// waits for typing to pause.
    func changed(_ what: String?, autosaves: Bool, delay: Duration = .zero) {
        guard autosaves else { return }
        let text = what.map { String(localized: "\u{2713} Saved: \($0)") } ?? String(localized: "\u{2713} Saved.")
        confirm(text, after: delay)
    }

    /// Shows `text` in the status line for a few seconds.
    func confirm(_ text: String, after delay: Duration = .zero) {
        confirmTask?.cancel()
        confirmTask = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            self?.confirmation = text
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.confirmation = nil
        }
    }

    /// A text view of the stop `id`'s own (the rich signature editor).
    func claim(_ textView: NSTextView?, for id: String) {
        guard let textView else { return }
        textOwners[ObjectIdentifier(textView)] = id
    }

    // MARK: Stops

    func place(_ id: String, frame: CGRect, kind: Kind, isEnabled: Bool, section: Int, owner: UUID, born: Date) {
        if let existing = stops[id], existing.owner != owner, existing.born > born { return }
        stops[id] = Stop(frame: frame, kind: kind, isEnabled: isEnabled, section: section, owner: owner, born: born)
    }

    /// A stop was switched on or off (a checkbox above it, say) without moving.
    func setEnabled(_ id: String, _ isEnabled: Bool, owner: UUID) {
        guard stops[id]?.owner == owner else { return }
        stops[id]?.isEnabled = isEnabled
    }

    func placeInPane(_ id: String, frame: CGRect, owner: UUID) {
        guard stops[id] == nil || stops[id]?.owner == owner else { return }
        paneFrames[id] = frame
    }

    /// Where the stop is in the pane's content, if it's in the pane.
    func paneFrame(_ id: String) -> CGRect? {
        guard stops[id]?.kind != .sections else { return nil }
        return paneFrames[id]
    }

    func setHandler(_ id: String, _ handler: Handler) {
        handlers[id] = handler
    }

    /// A stop's view went away: forgotten, unless another view has placed a stop with that id since.
    func remove(_ id: String, owner: UUID) {
        guard stops[id]?.owner == owner else { return }
        stops[id] = nil
        paneFrames[id] = nil
        handlers[id] = nil
        if current == id { current = nil }
    }

    /// The usable stops in reading order: the section list, then each part of the pane in turn,
    /// top to bottom, left to right.
    private var ordered: [String] {
        stops.filter { $0.value.isEnabled }
            .sorted { a, b in
                if a.value.kind == .sections { return b.value.kind != .sections }
                if b.value.kind == .sections { return false }
                if a.value.section != b.value.section { return a.value.section < b.value.section }
                let rowA = Int(a.value.frame.midY / 12), rowB = Int(b.value.frame.midY / 12)
                return rowA != rowB ? rowA < rowB : a.value.frame.minX < b.value.frame.minX
            }
            .map(\.key)
    }

    private func move(by offset: Int, wrapping: Bool, includingSections: Bool) {
        var order = ordered
        if !includingSections { order.removeAll { stops[$0]?.kind == .sections } }
        guard !order.isEmpty else { return }
        guard let current, let index = order.firstIndex(of: current) else {
            self.current = offset > 0 ? order.first : order.last
            return
        }
        var target = index + offset
        if wrapping {
            target = (target + order.count) % order.count
        } else {
            target = min(max(target, 0), order.count - 1)
        }
        self.current = order[target]
    }

    // MARK: Keys

    /// Watches the keyboard while the screen is up.
    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return handled ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        // This screen's window, with no sheet or menu over it.
        guard let window, event.window === window, window.attachedSheet == nil else { return false }
        // Typing in a text view the cursor knows (the rich signature, clicked into): the cursor
        // goes there.
        if let textView = window.firstResponder as? NSTextView,
           let owner = textOwners[ObjectIdentifier(textView)], owner != current {
            current = owner
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers == .command, let step = stepSection,
           let key = event.charactersIgnoringModifiers, key == "[" || key == "]" {
            step(key == "]" ? 1 : -1)
            return true
        }
        guard modifiers.isEmpty || modifiers == .shift else { return false }
        let shift = modifiers == .shift
        let kind = current.flatMap { stops[$0]?.kind }
        let handler = current.flatMap { handlers[$0] }

        // Typing somewhere the cursor isn't (a text box it doesn't know of): the keys are the
        // text's, except Tab and ⇧Tab, which always get out.
        if kind != .text && kind != .multiline, let textView = window.firstResponder as? NSTextView, textView.isEditable {
            guard event.keyCode == 48 else { return false }
            window.makeFirstResponder(nil)
            move(by: shift ? -1 : 1, wrapping: true, includingSections: true)
            return true
        }

        switch event.keyCode {
        case 48:  // Tab / ⇧Tab
            // Past either end, with keyboard navigation on: out to the toolbar (Back), as
            // AppKit's own Tab does. Tab from there comes back in (the cursor is nil then).
            if NSApp.isFullKeyboardAccessEnabled, let current, let index = ordered.firstIndex(of: current),
               !ordered.indices.contains(index + (shift ? -1 : 1)) {
                self.current = nil
                window.makeFirstResponder(nil)
                focusToolbarBack(in: window)
                return true
            }
            // Coming back in from the toolbar: the toolbar's control lets go of the keyboard.
            if current == nil, !(window.firstResponder is NSText) { window.makeFirstResponder(nil) }
            move(by: shift ? -1 : 1, wrapping: true, includingSections: true)
            return true
        case 126, 125:  // ↑ ↓
            guard !shift, kind != .multiline else { return false }
            let offset = event.keyCode == 126 ? -1 : 1
            if kind == .sections || kind == .list, let vertical = handler?.vertical {
                vertical(offset)
            } else if current == nil {
                current = Self.sectionsID
            } else {
                move(by: offset, wrapping: false, includingSections: false)
            }
            return true
        case 123, 124:  // ← →
            guard !shift, kind == .control || kind == .list, let adjust = handler?.adjust else { return false }
            adjust(event.keyCode == 123 ? -1 : 1)
            return true
        case 49, 36, 76:  // Space, Return, Enter
            guard !shift, kind == .control || kind == .sections || kind == .list else { return false }
            if let activate = handler?.activate {
                activate()
            } else if let adjust = handler?.adjust {
                adjust(1)
            } else {
                return false
            }
            return true
        default:
            return false
        }
    }
}

// MARK: - A stop

/// Makes a view a stop: where it is (for the order), what kind, and what its keys do. Clicking
/// it puts the cursor there.
struct RetroStopModifier: ViewModifier {
    let id: String
    let kind: RetroFocus.Kind
    let handler: RetroFocus.Handler
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.retroSection) private var section
    @State private var owner = UUID()
    @State private var born = Date()
    /// VoiceOver goes where the cursor goes: it follows only the keyboard's real focus, which the
    /// cursor moves only for text (so text stops are left to that). Only this way round: had the
    /// cursor also followed VoiceOver, the two reports of a move into a text field (ours, and the
    /// field's own focus) could arrive out of order and pull each other back and forth without
    /// end. VoiceOver users change a setting with VO-Space, the controls' own action.
    /// The section list does this per row (RetroSidebar).
    @AccessibilityFocusState private var hasVoiceOver: Bool

    func body(content: Content) -> some View {
        // (The handler is refreshed with each redraw, so it acts on what's shown now.)
        let _ = focus?.setHandler(id, handler)
        let hasCursor = focus?.current == id
        return content
            .id(id)
            .accessibilityFocused($hasVoiceOver)
            .onChange(of: hasCursor) { _, now in
                guard now, kind == .control, NSWorkspace.shared.isVoiceOverEnabled else { return }
                hasVoiceOver = true
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RetroFocus.space)) } action: { frame in
                focus?.place(id, frame: frame, kind: kind, isEnabled: isEnabled, section: section, owner: owner, born: born)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RetroFocus.paneSpace)) } action: { frame in
                focus?.placeInPane(id, frame: frame, owner: owner)
            }
            .onChange(of: isEnabled) { _, enabled in
                focus?.setEnabled(id, enabled, owner: owner)
                if !enabled, focus?.current == id { focus?.current = nil }
            }
            .onDisappear { focus?.remove(id, owner: owner) }
            .simultaneousGesture(TapGesture().onEnded { if isEnabled { focus?.current = id } })
    }
}

extension EnvironmentValues {
    /// The part of a Settings pane its stops are in, for their order: lower first. A pane with
    /// a list beside a form puts the form in 1.
    @Entry var retroSection = 0
    /// Changes here are kept as they're made (most panes), so a change says "Saved". False
    /// where a Save button keeps them (Accounts, Vacation), which say so themselves.
    @Entry var retroAutosaves = true
}

extension View {
    func retroStop(_ id: String, kind: RetroFocus.Kind = .control, handler: RetroFocus.Handler = .init()) -> some View {
        modifier(RetroStopModifier(id: id, kind: kind, handler: handler))
    }
}

/// A heading in a Settings pane: small capitals in amber over a rule, with room above, so the
/// pane reads as sections.
struct RetroHeading: View {
    let text: Text

    init(_ text: Text) {
        self.text = text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            text
                .font(Brand.mono(.callout, weight: .semibold))
                .textCase(.uppercase)
                .tracking(0.8)
                .foregroundStyle(Brand.amberInk)
            Brand.rule.frame(height: 1)
        }
        .padding(.top, 16)
        .padding(.bottom, 2)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The cursor on a stop, as in the mailbox: a pale amber fill and a dark amber bar on the left.
struct RetroCursor: ViewModifier {
    let isOn: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(isOn ? (contrast == .increased ? Color.accentColor.opacity(0.25) : Brand.amber.opacity(0.22)) : .clear)
            .overlay(alignment: .leading) {
                if isOn {
                    Rectangle().fill(contrast == .increased ? Color.accentColor : Brand.amberInk).frame(width: 3)
                }
            }
    }
}

/// A stop's id: given, or where it's written (plus its title, for one written in a ForEach).
func retroID(_ given: String?, _ title: String, _ file: String, _ line: Int) -> String {
    given ?? "\(file):\(line):\(title)"
}

// MARK: - Controls

/// A checkbox: "[x] Title". Space, Return, or a click flips it.
struct RetroToggle: View {
    let title: String
    @Binding var isOn: Bool
    let id: String
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.retroAutosaves) private var autosaves

    private func flip() {
        isOn.toggle()
        focus?.changed("\(title) \u{2014} \(isOn ? String(localized: "on") : String(localized: "off"))", autosaves: autosaves)
    }

    init(verbatim title: String, isOn: Binding<Bool>, id: String? = nil, file: String = #fileID, line: Int = #line) {
        self.title = title
        _isOn = isOn
        self.id = retroID(id, title, file, line)
    }

    init(_ title: LocalizedStringResource, isOn: Binding<Bool>, id: String? = nil, file: String = #fileID, line: Int = #line) {
        self.init(verbatim: String(localized: title), isOn: isOn, id: id, file: file, line: line)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(isOn ? "[x]" : "[ ]")
                .font(Brand.mono(.body, weight: .semibold))
                .foregroundStyle(isOn ? Brand.amberInk : Brand.inkMuted)
                .accessibilityHidden(true)
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Brand.ink)
        .opacity(isEnabled ? 1 : 0.45)
        .modifier(RetroCursor(isOn: focus?.current == id))
        .contentShape(Rectangle())
        .onTapGesture { if isEnabled { flip() } }
        .retroStop(id, handler: .init(activate: { flip() }))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? String(localized: "On") : String(localized: "Off"))
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { flip() }
    }
}

/// A checkbox with more than a title beside it (an icon, a second line): "[x]" then the label.
struct RetroCheckbox<Label: View>: View {
    @Binding var isOn: Bool
    let id: String
    @ViewBuilder let label: Label
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.retroAutosaves) private var autosaves

    private func flip() {
        isOn.toggle()
        focus?.changed(nil, autosaves: autosaves)
    }

    init(isOn: Binding<Bool>, id: String, @ViewBuilder label: () -> Label) {
        _isOn = isOn
        self.id = id
        self.label = label()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(isOn ? "[x]" : "[ ]")
                .font(Brand.mono(.body, weight: .semibold))
                .foregroundStyle(isOn ? Brand.amberInk : Brand.inkMuted)
                .accessibilityHidden(true)
            label
        }
        .foregroundStyle(Brand.ink)
        .opacity(isEnabled ? 1 : 0.45)
        .modifier(RetroCursor(isOn: focus?.current == id))
        .contentShape(Rectangle())
        .onTapGesture { if isEnabled { flip() } }
        .retroStop(id, handler: .init(activate: { flip() }))
        .accessibilityElement(children: .combine)
        .accessibilityValue(isOn ? String(localized: "On") : String(localized: "Off"))
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { flip() }
    }
}

/// A choice among a few: "‹ Value ›", ← and → (or Space) step through them; a click shows them all.
struct RetroPicker<Value: Hashable>: View {
    let title: LocalizedStringResource?
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    /// ↑ and ↓ choose too (an account choice), so they don't move on.
    let usesUpDown: Bool
    let id: String
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.retroAutosaves) private var autosaves

    init(_ title: LocalizedStringResource? = nil, selection: Binding<Value>, options: [(value: Value, label: String)],
         usesUpDown: Bool = false, id: String? = nil, file: String = #fileID, line: Int = #line) {
        self.title = title
        _selection = selection
        self.options = options
        self.usesUpDown = usesUpDown
        self.id = retroID(id, title?.key ?? "picker", file, line)
    }

    private var label: String {
        options.first { $0.value == selection }?.label ?? ""
    }

    private func step(_ offset: Int) {
        guard !options.isEmpty else { return }
        let index = options.firstIndex { $0.value == selection } ?? 0
        choose(options[(index + offset + options.count) % options.count].value)
    }

    private func choose(_ value: Value) {
        selection = value
        // (Choosing which account to show isn't a setting.)
        if !usesUpDown { focus?.changed(options.first { $0.value == value }?.label, autosaves: autosaves) }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let title { Text(title) + Text(verbatim: ":") }
            Menu {
                ForEach(options.indices, id: \.self) { index in
                    Button(options[index].label) { choose(options[index].value) }
                }
            } label: {
                Text("\u{2039} \(label) \u{203A}")
                    .font(Brand.mono(.body, weight: .medium))
                    .foregroundStyle(Brand.ink)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .foregroundStyle(Brand.ink)
        .opacity(isEnabled ? 1 : 0.45)
        .modifier(RetroCursor(isOn: focus?.current == id))
        .retroStop(id, kind: usesUpDown ? .list : .control,
                   handler: .init(adjust: { step($0) }, vertical: usesUpDown ? { step($0) } : nil))
        .accessibilityElement(children: .combine)
        .accessibilityValue(label)
        .accessibilityAdjustableAction { direction in step(direction == .increment ? 1 : -1) }
    }
}

/// A button: "[ Title ]". Space, Return, or a click presses it.
struct RetroButton: View {
    let title: String
    var isDestructive = false
    let action: () -> Void
    let id: String
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @Environment(\.isEnabled) private var isEnabled

    init(verbatim title: String, role: ButtonRole? = nil, id: String? = nil, file: String = #fileID, line: Int = #line,
         action: @escaping () -> Void) {
        self.title = title
        isDestructive = role == .destructive
        self.action = action
        self.id = retroID(id, title, file, line)
    }

    init(_ title: LocalizedStringResource, role: ButtonRole? = nil, id: String? = nil, file: String = #fileID,
         line: Int = #line, action: @escaping () -> Void) {
        self.init(verbatim: String(localized: title), role: role, id: id, file: file, line: line, action: action)
    }

    var body: some View {
        Text("[ \(title) ]")
            .font(Brand.mono(.body, weight: .medium))
            .foregroundStyle(isDestructive ? Brand.danger : Brand.ink)
            .opacity(isEnabled ? 1 : 0.45)
            .fixedSize()
            .modifier(RetroCursor(isOn: focus?.current == id))
            .contentShape(Rectangle())
            .onTapGesture { if isEnabled { action() } }
            .retroStop(id, handler: .init(activate: action))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

/// A one-line text field, on a sunken strip. The cursor arriving puts the keyboard in it.
struct RetroTextField: View {
    @Binding var text: String
    var prompt: Text
    var isSecure = false
    var onSubmit: () -> Void = {}
    let id: String
    @FocusState private var isFocused: Bool
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.retroAutosaves) private var autosaves

    init(text: Binding<String>, prompt: LocalizedStringResource? = nil, isSecure: Bool = false, id: String? = nil,
         file: String = #fileID, line: Int = #line, onSubmit: @escaping () -> Void = {}) {
        _text = text
        self.prompt = prompt.map { Text($0) } ?? Text(verbatim: "")
        self.isSecure = isSecure
        self.onSubmit = onSubmit
        self.id = retroID(id, prompt?.key ?? "field", file, line)
    }

    var body: some View {
        let hasCursor = focus?.current == id
        Group {
            if isSecure {
                SecureField("", text: $text, prompt: prompt)
            } else {
                TextField("", text: $text, prompt: prompt)
            }
        }
        .textFieldStyle(.plain)
        .focused($isFocused)
        .onSubmit(onSubmit)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Brand.paperSunken)
        .overlay(alignment: .bottom) { (hasCursor ? Brand.amberInk : Brand.rule).frame(height: hasCursor ? 2 : 1) }
        .opacity(isEnabled ? 1 : 0.45)
        .retroStop(id, kind: .text)
        .onChange(of: hasCursor) { _, on in isFocused = on }
        .onChange(of: isFocused) { _, on in if on { focus?.current = id } }
        // The cursor sent here before the field existed (Add Label: its name).
        .onAppear { if hasCursor { DispatchQueue.main.async { isFocused = true } } }
        // Typed: saved once typing pauses.
        .onChange(of: text) { _, _ in
            if isFocused { focus?.changed(nil, autosaves: autosaves, delay: .milliseconds(700)) }
        }
    }
}

/// A text box of several lines (a signature, a vacation message). Tab and ⇧Tab leave it.
struct RetroTextEditor: View {
    @Binding var text: String
    let id: String
    @FocusState private var isFocused: Bool
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @Environment(\.retroAutosaves) private var autosaves

    init(text: Binding<String>, id: String? = nil, file: String = #fileID, line: Int = #line) {
        _text = text
        self.id = retroID(id, "editor", file, line)
    }

    var body: some View {
        let hasCursor = focus?.current == id
        TextEditor(text: $text)
            .font(Brand.mono(.body))
            .scrollContentBackground(.hidden)
            .focused($isFocused)
            .padding(4)
            .background(Brand.paperSunken)
            .overlay { Rectangle().stroke(hasCursor ? Brand.amberInk : Brand.rule, lineWidth: hasCursor ? 2 : 1) }
            .retroStop(id, kind: .multiline)
            .onChange(of: hasCursor) { _, on in isFocused = on }
            .onChange(of: isFocused) { _, on in if on { focus?.current = id } }
            .onChange(of: text) { _, _ in
                if isFocused { focus?.changed(nil, autosaves: autosaves, delay: .milliseconds(700)) }
            }
    }
}

/// A list (accounts, identities, rules…) as one stop: Tab comes to it once, ↑ and ↓ choose
/// the row above or below, and Tab goes on to the settings for the chosen one. Rows are drawn
/// as in the mailbox: the chosen one filled amber, with the cursor's bar while the list has it.
struct RetroList<Item: Identifiable, Row: View>: View {
    let id: String
    let items: [Item]
    let chosen: Item.ID?
    let choose: (Item.ID) -> Void
    /// Space / Return on the chosen row (a rule's on/off), if anything.
    var activate: ((Item.ID) -> Void)? = nil
    var minHeight: CGFloat? = nil
    @ViewBuilder let row: (Item) -> Row
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @Environment(\.colorSchemeContrast) private var contrast
    /// VoiceOver on the chosen row while the list has the cursor, following ↑ and ↓.
    @AccessibilityFocusState private var voiceOverRow: Item.ID?

    init(id: String, items: [Item], chosen: Item.ID?, choose: @escaping (Item.ID) -> Void,
         activate: ((Item.ID) -> Void)? = nil, minHeight: CGFloat? = nil, @ViewBuilder row: @escaping (Item) -> Row) {
        self.id = id
        self.items = items
        self.chosen = chosen
        self.choose = choose
        self.activate = activate
        self.minHeight = minHeight
        self.row = row
    }

    private func followWithVoiceOver() {
        guard NSWorkspace.shared.isVoiceOverEnabled, let chosen else { return }
        voiceOverRow = chosen
    }

    private func rowKey(_ item: Item.ID) -> String { "\(id)#\(item)" }

    var body: some View {
        let hasCursor = focus?.current == id
        let fill = contrast == .increased ? Color.accentColor : Brand.amber
        let onFill = contrast == .increased ? Color.white : Brand.onAmber
        VStack(spacing: 0) {
            ForEach(items) { item in
                let isChosen = item.id == chosen
                row(item)
                    .foregroundStyle(isChosen ? onFill : Brand.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(isChosen ? fill : .clear)
                    .overlay(alignment: .leading) {
                        if isChosen && hasCursor {
                            Rectangle().fill(contrast == .increased ? Color.white : Brand.amberInk).frame(width: 3)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        choose(item.id)
                        focus?.current = id
                    }
                    // Where each row is, so a row chosen with ↑ ↓ can be scrolled into view.
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RetroFocus.paneSpace)) } action: { frame in
                        focus?.rowFrames[rowKey(item.id)] = frame
                    }
                    .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
                    .accessibilityFocused($voiceOverRow, equals: item.id)
            }
        }
        .onChange(of: hasCursor) { _, now in if now { followWithVoiceOver() } }
        .onChange(of: chosen) { _, _ in if hasCursor { followWithVoiceOver() } }
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .top)
        .background(Brand.paper)
        .overlay { Rectangle().stroke(hasCursor ? Brand.amberInk : Brand.rule, lineWidth: hasCursor ? 2 : 1) }
        .retroStop(id, kind: .list, handler: .init(activate: activate.map { act in { if let chosen { act(chosen) } } },
                                                   vertical: { step($0) }))
    }

    private func step(_ offset: Int) {
        guard !items.isEmpty else { return }
        let index = items.firstIndex { $0.id == chosen } ?? (offset > 0 ? -1 : items.count)
        let target = items[min(max(index + offset, 0), items.count - 1)].id
        guard target != chosen else { return }
        choose(target)
        focus?.reveal = focus?.rowFrames[rowKey(target)]
    }
}

/// A time of day: "‹ 09:00 ›", ← and → a quarter of an hour; a click shows the clock.
struct RetroTimeField: View {
    @Binding var date: Date
    let id: String
    @State private var isPicking = false
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @Environment(\.retroAutosaves) private var autosaves

    init(date: Binding<Date>, id: String? = nil, file: String = #fileID, line: Int = #line) {
        _date = date
        self.id = retroID(id, "time", file, line)
    }

    private func set(_ new: Date) {
        date = new
        focus?.changed(new.formatted(date: .omitted, time: .shortened), autosaves: autosaves)
    }

    var body: some View {
        Text("\u{2039} \(date.formatted(date: .omitted, time: .shortened)) \u{203A}")
            .font(Brand.mono(.body, weight: .medium))
            .foregroundStyle(Brand.ink)
            .fixedSize()
            .modifier(RetroCursor(isOn: focus?.current == id))
            .contentShape(Rectangle())
            .onTapGesture { isPicking = true }
            .popover(isPresented: $isPicking) {
                DatePicker("", selection: Binding(get: { date }, set: { set($0) }), displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .padding()
            }
            .retroStop(id, handler: .init(adjust: { set(date.addingTimeInterval(Double($0) * 15 * 60)) }))
            .accessibilityElement(children: .ignore)
            .accessibilityValue(date.formatted(date: .omitted, time: .shortened))
            .accessibilityAdjustableAction { direction in
                date = date.addingTimeInterval((direction == .increment ? 1 : -1) * 15 * 60)
            }
    }
}

/// A day: "‹ Oct 28, 2026 ›", ← and → a day; a click shows a calendar.
struct RetroDateField: View {
    @Binding var date: Date
    let id: String
    @State private var isPicking = false
    @Environment(RetroFocus.self) private var focus: RetroFocus?
    @Environment(\.retroAutosaves) private var autosaves

    init(date: Binding<Date>, id: String? = nil, file: String = #fileID, line: Int = #line) {
        _date = date
        self.id = retroID(id, "date", file, line)
    }

    private func step(_ days: Int) {
        set(Calendar.current.date(byAdding: .day, value: days, to: date) ?? date)
    }

    private func set(_ new: Date) {
        date = new
        focus?.changed(new.formatted(date: .abbreviated, time: .omitted), autosaves: autosaves)
    }

    var body: some View {
        Text("\u{2039} \(date.formatted(date: .abbreviated, time: .omitted)) \u{203A}")
            .font(Brand.mono(.body, weight: .medium))
            .foregroundStyle(Brand.ink)
            .fixedSize()
            .modifier(RetroCursor(isOn: focus?.current == id))
            .contentShape(Rectangle())
            .onTapGesture { isPicking = true }
            .popover(isPresented: $isPicking) {
                DatePicker("", selection: Binding(get: { date }, set: { set($0) }), displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .padding()
            }
            .retroStop(id, handler: .init(adjust: { step($0) }))
            .accessibilityElement(children: .ignore)
            .accessibilityValue(date.formatted(date: .abbreviated, time: .omitted))
            .accessibilityAdjustableAction { direction in step(direction == .increment ? 1 : -1) }
    }
}

/// Tells a RetroFocus which window it's in, so its keys are only that window's.
struct RetroWindowReader: NSViewRepresentable {
    let focus: RetroFocus

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in focus.window = view?.window }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if focus.window == nil { focus.window = view.window }
    }
}

/// Puts the keyboard on the toolbar's first control (Back, on the screens that have their own
/// Tab order: Settings, the Address Book), for Tab past either end of the screen. AppKit's own
/// Tab doesn't get there from SwiftUI's content. False if there's no such control.
@discardableResult
func focusToolbarBack(in window: NSWindow) -> Bool {
    func firstKeyView(in view: NSView) -> NSView? {
        if view.acceptsFirstResponder, view.canBecomeKeyView || view is NSControl { return view }
        for subview in view.subviews {
            if let found = firstKeyView(in: subview) { return found }
        }
        return nil
    }
    for item in window.toolbar?.items ?? [] {
        guard let view = item.view, let target = firstKeyView(in: view) else { continue }
        return window.makeFirstResponder(target)
    }
    return false
}
