import SwiftUI

/// Settings ▸ Tone Check: the strip in Compose, whether Send asks first, and everything the
/// check looks for (ToneCheck's lists, editable, with the defaults a button away).
struct ToneSettingsView: View {
    @AppStorage(ToneCheck.settingKey) private var checkTone = true
    @AppStorage(ToneCheck.warnKey) private var toneWarnLevel = 0
    /// Lists as typed, by name (a list not in it shows as stored).
    @State private var texts: [String: String] = [:]
    @State private var isConfirmingRestore = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RetroToggle("Check tone while writing", isOn: $checkTone)
                .help("Compose shows a strip under the text when your own words may read as sharp or heated, and says why (Edit ▸ Check Tone While Writing)")
            RetroPicker("Warn before sending", selection: $toneWarnLevel, options: [
                (0, String(localized: "Off")),
                (ToneCheck.Level.warm.rawValue, String(localized: "When it may read as sharp")),
                (ToneCheck.Level.heated.rawValue, String(localized: "When it reads as heated")),
            ])
            SettingsNote("Send asks once before a message whose wording reads this way goes out. Only your own words and the subject are checked: not quoted text or your signature. Nothing is sent anywhere; it\u{2019}s word lists, on this Mac.")

            RetroHeading(Text("What it looks for"))
            SettingsNote("One of these, or three or more warning signs, and a message reads as heated (two flames, red). One or two warning signs, and it may read as sharp (one flame, amber). Words and phrases match whole words, without regard to case. Separate them with commas or new lines.")
            editor(.insults, title: String(localized: "Insults and swearing (any one: heated)"))

            RetroHeading(Text("Warning signs"))
            editor(.warningPhrases, title: String(localized: "Phrases that tend to sting"))
            editor(.acronyms, title: String(localized: "Shouting"),
                   note: String(localized: "Three or more words of three letters or more in capitals. These aren\u{2019}t counted:"))
            TermList(title: String(localized: "Piled-up punctuation"), terms: ["!!", "?!", "!?"])

            RetroButton("Restore Default Lists\u{2026}", id: "tone.restore") { isConfirmingRestore = true }
                .disabled(!ToneList.allCases.contains(where: \.isEdited))
                .padding(.top, 8)
        }
        .padding(28)
        .frame(width: 820, alignment: .topLeading)
        .alert("Restore the tone check\u{2019}s lists?", isPresented: $isConfirmingRestore) {
            Button("Restore", role: .destructive) {
                ToneWords.store.restoreDefaults()
                texts = [:]
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your changes to these lists are replaced by the words dumbmail came with.")
        }
    }

    func editor(_ list: ToneList, title: String, note: String? = nil) -> some View {
        TermEditor(title: title, note: note, isEdited: list.isEdited, text: Binding(
            get: { texts[list.rawValue] ?? list.terms.joined(separator: ", ") },
            set: { text in
                texts[list.rawValue] = text
                ToneWords.store.set(list.rawValue, to: parseTerms(text, normalize: list.normalize), defaults: list.defaults)
            }), id: "tone.list.\(list.rawValue)")
    }
}

/// A settings pane's explanation: smaller, secondary, wrapping.
struct SettingsNote: View {
    let text: LocalizedStringResource

    init(_ text: LocalizedStringResource) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: 620, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A named list of terms to edit, separated by commas or new lines. It grows to fit, so
/// every term shows.
struct TermEditor: View {
    let title: String
    var note: String? = nil
    let isEdited: Bool
    @Binding var text: String
    let id: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title).fontWeight(.medium)
                if isEdited {
                    Text("(changed)").font(.callout).foregroundStyle(Brand.amberInk)
                }
            }
            if let note {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The text laid out unseen sets the height; the editor sits over it.
            Text(verbatim: text + "\n")
                .font(Brand.mono(.body))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .hidden()
                .overlay { RetroTextEditor(text: $text, id: id) }
        }
        .frame(maxWidth: 620, alignment: .leading)
    }
}

/// A named list of the words, phrases, or addresses a check matches, as they're matched.
struct TermList: View {
    let title: String
    var note: String? = nil
    let terms: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium)
            if let note {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: terms.joined(separator: ", "))
                .font(Brand.mono(.callout))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 620, alignment: .leading)
    }
}
