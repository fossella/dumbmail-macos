import SwiftUI

/// A To or Cc field that suggests addresses as you type (from `AddressBook`), in a list right
/// under it. ↓ / ↑ move through the list, Return or Tab takes the highlighted one, a click takes
/// any of them, Esc closes the list, and ⇧⌫ (or a row's ⓧ) forgets a suggestion for good.
/// Your nicknames are suggested first; taking one puts in its addresses, and a nickname typed
/// out in full becomes its addresses when you leave the field.
struct AddressField: View {
    @Binding var text: String
    /// The account the message is from: its correspondents rank first.
    let fromAccount: UUID
    let book: AddressBook
    /// True while the list is showing (so Esc closes it rather than the window).
    @Binding var isSuggesting: Bool
    /// The keyboard starts here when Compose opens (a new message, with no one in To yet).
    var startsFocused = false

    @State private var suggestions: [AddressSuggestion] = []
    @State private var highlighted = 0
    /// The fragment Esc closed the list for; it stays closed until the typing changes.
    @State private var dismissedFragment: String?
    /// Forgotten this session (the book is a snapshot, so it doesn't know yet).
    @State private var forgottenNow: Set<String> = []
    @FocusState private var isFocused: Bool

    init(text: Binding<String>, fromAccount: UUID, book: AddressBook, isSuggesting: Binding<Bool>,
         startsFocused: Bool = false) {
        _text = text
        self.fromAccount = fromAccount
        self.book = book
        _isSuggesting = isSuggesting
        self.startsFocused = startsFocused
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField("", text: $text, prompt: Text("Names or addresses, separated by commas"))
                .focused($isFocused)
                .onAppear {
                    // (Once the field is in the window, so it can take the keyboard.)
                    if startsFocused { DispatchQueue.main.async { isFocused = true } }
                }
                .onChange(of: text) { old, new in
                    if let separated = AddressBook.separating(old, new) { text = separated }
                    update()
                }
                .onChange(of: isFocused) { _, focused in
                    if !focused {
                        hide()
                        let tidied = AddressBook.tidied(text)
                        if tidied != text { text = tidied }
                        expandNicknames()
                    }
                }
                .onChange(of: book.correspondents.count + book.contacts.count + book.otherContacts.count + book.nicknames.count) { _, _ in update() }
                .onKeyPress(.downArrow) { move(by: 1) }
                .onKeyPress(.upArrow) { move(by: -1) }
                .onKeyPress(.return) { acceptHighlighted() }
                .onKeyPress(.tab) { acceptHighlighted() }
                .onKeyPress(.escape) { dismissList() }
                .onKeyPress(.delete, phases: .down) { press in
                    guard press.modifiers.contains(.shift), !suggestions.isEmpty,
                          suggestions[highlighted].source != .nickname else { return .ignored }
                    forget(suggestions[highlighted])
                    return .handled
                }
            if !suggestions.isEmpty {
                suggestionList
            }
        }
    }

    var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                row(suggestion, isHighlighted: index == highlighted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .foregroundStyle(index == highlighted ? Color.white : Color.primary)
                    .background(index == highlighted ? Color.accentColor : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { accept(suggestion) }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(index == highlighted ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { accept(suggestion) }
                    .onHover { inside in if inside { highlighted = index } }
            }
        }
        .padding(2)
        .background(Brand.paper)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: .separatorColor)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Address suggestions")
    }

    @ViewBuilder
    func row(_ suggestion: AddressSuggestion, isHighlighted: Bool) -> some View {
        let dim = isHighlighted ? Color.white.opacity(0.8) : Color.secondary
        HStack(spacing: 8) {
            if suggestion.source == .nickname {
                Image(systemName: "person.2")
                    .foregroundStyle(dim)
                    .help("Group")
                    .accessibilityLabel("Group")
                Text(suggestion.name)
                    .bold()
                    .lineLimit(1)
                Text(suggestion.address)
                    .foregroundStyle(dim)
                    .lineLimit(1)
                Spacer()
            } else {
                Text(suggestion.name.isEmpty ? suggestion.address : suggestion.name)
                    .lineLimit(1)
                if !suggestion.name.isEmpty {
                    Text(suggestion.address)
                        .foregroundStyle(dim)
                        .lineLimit(1)
                }
                if suggestion.source != .mail {
                    Image(systemName: "person.crop.circle")
                        .foregroundStyle(dim)
                        .help("In Contacts")
                        .accessibilityLabel("In Contacts")
                }
                Spacer()
                Button {
                    forget(suggestion)
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(dim)
                .help("Don't suggest \(suggestion.address) again (⇧⌫)")
                .accessibilityLabel("Don't suggest again")
            }
        }
    }

    // MARK: - Behavior

    /// Recomputes the list for what's being typed.
    func update() {
        guard isFocused else { return hide() }
        let fragment = AddressBook.split(text).fragment
        if let dismissedFragment, dismissedFragment == fragment { return hide() }
        dismissedFragment = nil
        var book = self.book
        book.forgotten.formUnion(forgottenNow)
        suggestions = book.suggestions(for: fragment, from: fromAccount,
                                       excluding: AddressBook.enteredAddresses(in: text))
        highlighted = min(highlighted, max(0, suggestions.count - 1))
        if suggestions.isEmpty { highlighted = 0 }
        isSuggesting = !suggestions.isEmpty
    }

    func hide() {
        suggestions = []
        highlighted = 0
        isSuggesting = false
    }

    /// A nickname typed out in full becomes its addresses.
    func expandNicknames() {
        let expanded = Nicknames.expand(text, using: book.nicknames)
        if expanded != text { text = expanded }
    }

    func move(by step: Int) -> KeyPress.Result {
        guard !suggestions.isEmpty else { return .ignored }
        highlighted = (highlighted + step + suggestions.count) % suggestions.count
        return .handled
    }

    func acceptHighlighted() -> KeyPress.Result {
        guard !suggestions.isEmpty else { return .ignored }
        accept(suggestions[highlighted])
        return .handled
    }

    func accept(_ suggestion: AddressSuggestion) {
        text = AddressBook.accepting(suggestion, in: text)
        hide()
    }

    func dismissList() -> KeyPress.Result {
        guard !suggestions.isEmpty else { return .ignored }
        dismissedFragment = AddressBook.split(text).fragment
        hide()
        return .handled
    }

    func forget(_ suggestion: AddressSuggestion) {
        guard suggestion.source != .nickname else { return }
        ForgottenAddresses.forget(suggestion.address)
        forgottenNow.insert(suggestion.address.lowercased())
        update()
    }
}
