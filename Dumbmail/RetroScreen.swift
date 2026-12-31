import SwiftUI

/// The list of sections down the left of a screen (Settings' panes, the Address Book's groups),
/// drawn like the mailbox's rows: the chosen one filled amber. Click one, or Tab to the list and
/// use ↑ and ↓. (In Settings, RetroFocus moves the keyboard to it and through it.)
struct RetroSidebar<Item: Hashable & Identifiable>: View {
    struct Group: Identifiable {
        let id: String
        /// A heading over the group's items, or nil for none.
        let title: String?
        let items: [Item]
    }

    let groups: [Group]
    @Binding var chosen: Item
    let title: (Item) -> String
    let symbol: (Item) -> String
    var help: (Item) -> String = { _ in "" }
    var width: CGFloat = 210
    /// The keyboard's focus, when the screen moves it here itself (the Address Book's Tab).
    var focus: FocusState<Bool>.Binding? = nil

    @FocusState private var isFocused: Bool
    /// VoiceOver on the chosen row whenever the keyboard comes to the list (RetroStopModifier
    /// does the same for the pane's stops).
    @AccessibilityFocusState private var voiceOverItem: Item.ID?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(RetroFocus.self) private var retroFocus: RetroFocus?

    /// The keyboard is in the list (its own focus, or RetroFocus's cursor).
    private var hasKeyboard: Bool {
        retroFocus.map { $0.current == RetroFocus.sectionsID } ?? focus?.wrappedValue ?? isFocused
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(groups) { group in
                    if let heading = group.title {
                        Text(heading.uppercased())
                            .font(Brand.mono(.caption, weight: .semibold))
                            .foregroundStyle(Brand.inkMuted)
                            .padding(.horizontal, 14)
                            .padding(.top, 10)
                            .padding(.bottom, 2)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(group.items) { item in
                        row(item)
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .frame(width: width)
        .background(Brand.paperSunken)
        .overlay(alignment: .trailing) { Brand.rule.frame(width: 1) }
        .focusable(retroFocus == nil)
        .focused(focus ?? $isFocused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { move(by: -1) }
        .onKeyPress(.downArrow) { move(by: 1) }
        .retroStop(RetroFocus.sectionsID, kind: .sections, handler: .init(vertical: { _ = move(by: $0) }))
        .onChange(of: hasKeyboard) { _, now in if now { followWithVoiceOver() } }
        .onChange(of: chosen) { _, _ in if hasKeyboard { followWithVoiceOver() } }
    }

    private func followWithVoiceOver() {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        voiceOverItem = chosen.id
    }

    private func row(_ item: Item) -> some View {
        let isChosen = item == chosen
        let fill = contrast == .increased ? Color.accentColor : Brand.amber
        let onFill = contrast == .increased ? Color.white : Brand.onAmber
        return HStack(spacing: 8) {
            Image(systemName: symbol(item))
                .frame(width: 18)
                .foregroundStyle(isChosen ? onFill : Brand.inkMuted)
                .accessibilityHidden(true)
            Text(title(item))
                .lineLimit(1)
                .foregroundStyle(isChosen ? onFill : Brand.ink)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(isChosen ? fill : .clear)
        // With the keyboard in the list, the chosen row has the cursor's bar too.
        .overlay(alignment: .leading) {
            if isChosen && hasKeyboard {
                Rectangle().fill(contrast == .increased ? Color.white : Brand.amberInk).frame(width: 3)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { chosen = item }
        .help(help(item))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { chosen = item }
        .accessibilityFocused($voiceOverItem, equals: item.id)
    }

    private func move(by offset: Int) -> KeyPress.Result {
        let all = groups.flatMap(\.items)
        guard let index = all.firstIndex(of: chosen) else { return .ignored }
        chosen = all[min(max(index + offset, 0), all.count - 1)]
        return .handled
    }
}

/// A screen's command bar, as in the mailbox: a status line, then rows of commands with their
/// keys (`CommandButton(key:_:)`, in GridRows). View ▸ Show Command Bar hides the rows; the keys still
/// work.
struct ScreenCommandBar<Rows: View>: View {
    let status: String
    var statusColor: Color = Brand.ink
    @ViewBuilder let rows: Rows
    @AppStorage("showCommandBar") private var showCommandBar = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(status)
                .lineLimit(1)
                .foregroundStyle(statusColor)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: status)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 2) {
                rows
            }
            .frame(height: showCommandBar ? nil : 0)
            .opacity(showCommandBar ? 1 : 0)
            .clipped()
            .accessibilityHidden(!showCommandBar)
        }
        .buttonStyle(.plain)
        .font(Brand.mono(.body))
        .fontDesign(.monospaced)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.paperSunken)
        .overlay(alignment: .top) { Brand.rule.frame(height: 1) }
    }
}
