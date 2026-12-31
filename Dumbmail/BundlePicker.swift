import SwiftUI

/// One bundle as the picker offers it.
struct BundleChoice: Identifiable {
    let bundle: MailBundle
    let name: String
    let symbol: String
    let color: LabelColor
    var id: String { bundle.key }
}

/// v, Message ▸ Bundle…: where these senders' mail goes from now on. People (never bundled)
/// first, then each bundle; keys 1–9, Esc to cancel.
struct BundlePicker: View {
    let senders: [String]
    let choices: [BundleChoice]
    /// Where they are now: a bundle, People (`.some(nil)`), or mixed (nil).
    let current: MailBundle??
    let isOn: Bool
    let onChoose: (MailBundle?) -> Void

    @Environment(\.dismiss) private var dismiss

    init(senders: [String], choices: [BundleChoice], current: MailBundle??, isOn: Bool,
         onChoose: @escaping (MailBundle?) -> Void) {
        self.senders = senders
        self.choices = choices
        self.current = current
        self.isOn = isOn
        self.onChoose = onChoose
    }

    private var title: String {
        senders.count == 1 ? String(localized: "Mail from \(senders[0]) goes in:") : String(localized: "Mail from these \(senders.count) senders goes in:")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .lineLimit(2)
                .help(senders.joined(separator: ", "))
            VStack(spacing: 2) {
                row(number: 1, symbol: "person.2", color: .secondary, name: String(localized: "People"),
                    detail: String(localized: "Stays in the inbox on its own"), isCurrent: current == .some(nil)) {
                    choose(nil)
                }
                ForEach(Array(choices.prefix(8).enumerated()), id: \.element.id) { index, choice in
                    row(number: index + 2, symbol: choice.symbol, color: choice.color.swiftUIColor, name: choice.name,
                        detail: nil, isCurrent: current == .some(.some(choice.bundle))) {
                        choose(choice.bundle)
                    }
                }
            }
            if !isOn {
                Text("Bundles are off (Settings ▸ Bundles); this takes effect when they're on.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Change it any time in Settings ▸ Bundles.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    func choose(_ bundle: MailBundle?) {
        onChoose(bundle)
        dismiss()
    }

    func row(number: Int, symbol: String, color: Color, name: String, detail: String?, isCurrent: Bool,
             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(color)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isCurrent {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        .accessibilityLabel("Now")
                }
                Text("\(number)")
                    .font(Brand.mono(.caption))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.6)))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
        .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: [])
        .help("\(name) (\(number))")
    }
}

/// Settings ▸ Bundles: bundling on or off, each built-in bundle, labels as bundles, the
/// senders taught with v, and (folded up until asked for) how mail is sorted. Changes are kept
/// as made.
struct BundlesSettingsView: View {
    @State private var settings = BundleSettings.current
    @State private var labels = MailLabels.all
    @State private var showsSorting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            RetroToggle("Bundle automated mail in the inbox", isOn: $settings.isOn)
            Text("Receipts, travel, newsletters, promotions, and notifications gather into one row each, at their newest message; click a bundle (or press \u{2192}) to open it out. Flagged mail, and mail from people you've written to, always stays on its own.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                RetroHeading(Text("Bundles"))
                ForEach(MailBundle.builtIn, id: \.self) { bundle in
                    RetroCheckbox(isOn: builtInBinding(bundle), id: "bundle.\(bundle.key)") {
                        HStack(spacing: 8) {
                            Image(systemName: bundle.symbol)
                                .foregroundStyle(bundle.builtInColor.swiftUIColor)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(bundle.builtInName)
                                Text(bundle.explanation).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .disabled(!settings.isOn)

            VStack(alignment: .leading, spacing: 8) {
                RetroHeading(Text("Labels as bundles"))
                if labels.isEmpty {
                    Text("Make labels in Settings ▸ Labels. A label made a bundle gathers its mail here, and a rule that applies it files mail into the bundle.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Mail with the label goes in its own bundle (ahead of the guesses above). A rule that applies the label files mail into it.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(labels) { label in
                        RetroCheckbox(isOn: labelBinding(label.id), id: "bundle.label.\(label.id)") {
                            HStack(spacing: 8) {
                                Circle().fill(label.color.swiftUIColor).frame(width: 10, height: 10)
                                Text(label.name)
                            }
                        }
                    }
                }
            }
            .disabled(!settings.isOn)

            VStack(alignment: .leading, spacing: 8) {
                RetroHeading(Text("Senders you've sorted"))
                if settings.senders.isEmpty {
                    Text("None yet. Press v on a message to choose its sender's bundle, or keep the sender out of bundles.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(settings.senders.keys.sorted(), id: \.self) { sender in
                        HStack(spacing: 8) {
                            Text(sender).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(destinationName(settings.senders[sender] ?? ""))
                                .foregroundStyle(.secondary)
                            RetroButton("Forget", id: "bundle.sender.\(sender)") {
                                settings.senders[sender] = nil
                            }
                            .help("Forget: guess again for this sender")
                            .accessibilityLabel("Forget \(sender)")
                        }
                        .frame(maxWidth: 520)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                RetroHeading(Text("Advanced"))
                RetroButton(showsSorting ? "Hide How Mail Is Sorted" : "Show How Mail Is Sorted", id: "bundle.sorting") {
                    showsSorting.toggle()
                }
                if showsSorting { BundleSortingRules() }
            }
        }
        .padding(28)
        .frame(width: 820, alignment: .topLeading)
        .onChange(of: settings) { _, new in BundleSettings.write(new) }
        .onReceive(NotificationCenter.default.publisher(for: .bundlesDidChange)) { _ in
            let saved = BundleSettings.current
            if saved != settings { settings = saved }   // taught with v meanwhile
        }
        .onReceive(NotificationCenter.default.publisher(for: .labelsDidChange)) { _ in labels = MailLabels.all }
    }

    func builtInBinding(_ bundle: MailBundle) -> Binding<Bool> {
        Binding(get: { !settings.off.contains(bundle.key) }, set: { isOn in
            if isOn { settings.off.remove(bundle.key) } else { settings.off.insert(bundle.key) }
        })
    }

    func labelBinding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { settings.labelBundles.contains(id) }, set: { isOn in
            if isOn {
                if !settings.labelBundles.contains(id) { settings.labelBundles.append(id) }
            } else {
                settings.labelBundles.removeAll { $0 == id }
            }
        })
    }

    /// "Receipts", a label's name, or "People".
    func destinationName(_ key: String) -> String {
        if key == BundleSettings.people { return String(localized: "People (never bundled)") }
        guard let bundle = MailBundle(key: key) else { return "?" }
        if case .label(let id) = bundle {
            return labels.first { $0.id == id }.map { String(localized: "\($0.name) (label)") } ?? String(localized: "A removed label")
        }
        return bundle.builtInName
    }
}

/// Settings ▸ Bundles ▸ Advanced: the order `MailBundles.bundle(for:)` decides in, and what
/// `MailBundles.guess` looks for: its lists, editable, with the defaults a button away.
struct BundleSortingRules: View {
    /// Lists as typed, by name (a list not in it shows as stored).
    @State private var texts: [String: String] = [:]
    @State private var isConfirmingRestore = false
    /// The inbox is laid out again once typing pauses, not at every key.
    @State private var announce: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("In order").fontWeight(.medium)
                SettingsNote("The first of these that fits decides where a message goes.")
                SettingsNote("""
                1. Flagged mail stays on its own.
                2. A sender you\u{2019}ve sorted (v) goes where you put it, or stays on its own if you chose People.
                3. Mail with a label that\u{2019}s a bundle goes in that bundle (the first one, in the order under Labels as bundles).
                4. Mail from people you\u{2019}ve written to stays on its own.
                5. With Gmail\u{2019}s categories followed: Primary stays on its own and Promotions goes in Promotions. Social, Updates, and Forums keep the guess below, unless it\u{2019}s Promotions; then Social and Updates go in Notifications, and Forums in Newsletters.
                6. Otherwise, the guess below.
                """)
                SettingsNote("A message whose bundle is turned off stays on its own. A conversation goes in a bundle only when every message of it here does.")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Guessing").fontWeight(.medium)
                SettingsNote("Only mail that looks sent by a program is guessed at: mail with a List-Id, List-Unsubscribe, Precedence (bulk, list, or junk), Auto-Submitted, or Feedback-ID header, or from a sender like those below. Everything else is from a person and stays on its own.")
                editor(.automatedParts, title: String(localized: "Program senders: anywhere in the name before the @"))
                editor(.automatedNames, title: String(localized: "Program senders: the whole name before the @"))
                SettingsNote("Then the first of these that fits. Subject words match whole words, without regard to case or punctuation: \u{201C}order\u{201D} is in \u{201C}Your order has shipped\u{201D}, not in \u{201C}Border crossing\u{201D}. A domain includes its subdomains. Separate terms with commas or new lines.")
            }

            rules(.travel, [
                (String(localized: "From"), .travelDomains),
                (String(localized: "Or a subject with"), .travelPhrases),
            ])
            rules(.receipts, [
                (String(localized: "A subject with"), .receiptPhrases),
            ])
            rules(.notifications, [
                (String(localized: "From a social network"), .socialDomains),
                (String(localized: "Or a hiring site"), .noticeDomains),
                (String(localized: "Or a sender with, in the name before the @"), .notificationParts),
                (String(localized: "Or an Auto-Submitted header, or a subject about you"), .noticePhrases),
                (String(localized: "Or a subject about something you follow"), .alertPhrases),
            ])
            rules(.newsletters, [
                (String(localized: "From"), .newsletterDomains),
                (String(localized: "Or a sender with, in the name before the @"), .newsletterParts),
                (String(localized: "Or a subject with"), .newsletterPhrases),
            ])
            rules(.promotions, [
                (String(localized: "A sender with, in the name before the @"), .promotionParts),
                (String(localized: "Or a subject with"), .promotionPhrases),
            ], note: String(localized: "Or any other mail from a list (List-Id, List-Unsubscribe, or Precedence)."))
            VStack(alignment: .leading, spacing: 4) {
                bundleName(.notifications)
                SettingsNote("Anything else that looks sent by a program.")
            }

            RetroButton("Restore Default Lists\u{2026}", id: "bundle.restore") { isConfirmingRestore = true }
                .disabled(!BundleList.allCases.contains(where: \.isEdited))
        }
        .padding(.top, 4)
        .alert("Restore the lists bundles are guessed from?", isPresented: $isConfirmingRestore) {
            Button("Restore", role: .destructive) {
                BundleWords.store.restoreDefaults()
                texts = [:]
                announce?.cancel()
                NotificationCenter.default.post(name: .bundlesDidChange, object: nil)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your changes to these lists are replaced by the ones dumbmail came with. Senders you\u{2019}ve sorted and labels as bundles stay as they are.")
        }
    }

    func rules(_ bundle: MailBundle, _ lists: [(String, BundleList)], note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            bundleName(bundle)
            ForEach(lists, id: \.1) { list in
                editor(list.1, title: list.0)
            }
            if let note {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    func editor(_ list: BundleList, title: String) -> some View {
        TermEditor(title: title, isEdited: list.isEdited, text: Binding(
            get: { texts[list.rawValue] ?? list.terms.joined(separator: ", ") },
            set: { text in
                texts[list.rawValue] = text
                BundleWords.store.set(list.rawValue, to: parseTerms(text, normalize: list.normalize), defaults: list.defaults)
                announce?.cancel()
                announce = Task {
                    try? await Task.sleep(for: .milliseconds(700))
                    guard !Task.isCancelled else { return }
                    NotificationCenter.default.post(name: .bundlesDidChange, object: nil)
                }
            }), id: "bundle.list.\(list.rawValue)")
    }

    func bundleName(_ bundle: MailBundle) -> some View {
        HStack(spacing: 8) {
            Image(systemName: bundle.symbol)
                .foregroundStyle(bundle.builtInColor.swiftUIColor)
                .frame(width: 18)
            Text(bundle.builtInName).fontWeight(.semibold)
        }
    }
}
