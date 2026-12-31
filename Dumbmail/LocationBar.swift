import SwiftUI

/// The strip at the top of the message list saying where you are: the folder (or All Inboxes,
/// or a search) in bold, the account's full address beside it, and the bar tinted in the
/// account's color with a solid stripe down its left edge. The name is always written out, so
/// the color is never the only cue.
struct LocationBar: View {
    /// What the bar shows.
    struct Place: Equatable {
        /// "INBOX", "All Inboxes", "Search", or a saved search's name.
        var title: String
        /// The account's address; "3 accounts"; "“invoice” in you@gmail.com, every folder".
        var detail: String
        /// One dot per account, in All Inboxes (empty otherwise).
        var accountColors: [Color] = []
        /// The account's color, behind the bar; nil uses the accent color (All Inboxes).
        var tint: Color?
        var systemImage: String
    }

    let place: Place
    /// False leaves out the place line, keeping only the office hours and notice lines (the
    /// message screen, which names the account under the sender instead).
    var showsPlace = true
    /// The office hours line: when mail is checked next, or until when it's open (nil when off).
    var officeHours: String? = nil
    /// The free trial: its last days, or that it's over (Trial.swift); nil to leave it out.
    var trial: Trial.State? = nil
    /// Something gone wrong or needing attention, shown as a second line of the bar.
    var notice: Notice? = nil
    /// The account the notice is about, when that isn't obvious (All Inboxes, another account).
    var noticeAccount: String? = nil
    var onDismissNotice: () -> Void = {}
    @Environment(\.colorSchemeContrast) private var contrast

    private var color: Color { place.tint ?? .accentColor }
    private var increased: Bool { contrast == .increased }

    var body: some View {
        VStack(spacing: 0) {
            if showsPlace {
                placeLine
            }
            if let officeHours {
                officeHoursLine(officeHours)
            }
            if let trial, TrialLine.shows(trial) {
                TrialLine(state: trial)
            }
            if let notice {
                noticeLine(notice)
            }
        }
        // The tints are see-through; the page is under them.
        .background(Brand.paper)
        .onChange(of: notice?.id) { _, id in
            // VoiceOver reads a new notice out, since it appears away from where the user is.
            if id != nil, let notice { AccessibilityNotification.Announcement(spoken(notice)).post() }
        }
    }

    private func spoken(_ notice: Notice) -> String {
        noticeAccount.map { "\($0): \(notice.text)" } ?? notice.text
    }

    /// Amber, with an icon and a close button; stays until dismissed or settled (see Notice).
    private func noticeLine(_ notice: Notice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Brand.amberInk)
                .accessibilityHidden(true)
            (noticeAccount.map { Text("\($0): ").font(Brand.mono(.callout, weight: .semibold)) } ?? Text(""))
                + Text(notice.text)
            Spacer(minLength: 8)
            Button {
                onDismissNotice()
            } label: {
                Label("Dismiss", systemImage: "xmark.circle.fill")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Dismiss this notice (Esc, when nothing is selected)")
        }
        .font(Brand.mono(.callout))
        .lineLimit(2)
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.amber.opacity(increased ? 0.3 : 0.18))
        .overlay(alignment: .leading) {
            Rectangle().fill(Brand.amber).frame(width: increased ? 6 : 4)
        }
        .accessibilityElement(children: .combine)
    }

    /// Quiet: a moon and the words, in the account's tint, no close button (it's a setting).
    private func officeHoursLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "moon.zzz.fill")
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text("Office hours: ").font(Brand.mono(.callout, weight: .semibold)) + Text(text)
            Spacer(minLength: 8)
        }
        .font(Brand.mono(.callout))
        .foregroundStyle(increased ? Color.primary : Color.secondary)
        .lineLimit(2)
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(increased ? 0.14 : 0.06))
        .overlay(alignment: .leading) {
            Rectangle().fill(color).frame(width: increased ? 6 : 4)
        }
        .accessibilityElement(children: .combine)
        .help("Settings ▸ Office Hours")
    }

    private var placeLine: some View {
        HStack(spacing: 10) {
            Image(systemName: place.systemImage)
                .foregroundStyle(color)
                .font(.system(size: 15, weight: .semibold))
                .accessibilityHidden(true)
            Text(place.title)
                .font(Brand.mono(.title3, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.head)   // "…/Receipts" rather than "[Gmail]/…"
                .layoutPriority(1)
            if !place.accountColors.isEmpty {
                HStack(spacing: 3) {
                    ForEach(place.accountColors.indices, id: \.self) { index in
                        Circle().fill(place.accountColors[index]).frame(width: 8, height: 8)
                    }
                }
                .accessibilityHidden(true)
            }
            if !place.detail.isEmpty {
                Text(place.detail)
                    .foregroundStyle(increased ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
        }
        .font(Brand.mono(.body))
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(increased ? 0.22 : 0.12))
        .overlay(alignment: .leading) {
            Rectangle().fill(color).frame(width: increased ? 6 : 4)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A problem worth seeing where the eye already goes: "Couldn't delete, so the message is back."
/// Shown in the location bar until dismissed (× or Esc), replaced by another, or settled: one
/// posted while its account was offline clears itself when that account reconnects, and one
/// about an action clears when the same account's next archive, delete, or move succeeds.
struct Notice: Equatable, Identifiable {
    let id = UUID()
    var text: String
    /// Whose problem it is (nil: not about one account).
    var account: UUID?
    /// Posted while the account was offline, so it's over once the account is connected again.
    var clearsWhenConnected: Bool
}

extension ContentView {
    /// Shows a notice in the location bar (and in the status line, which a refresh may soon
    /// overwrite; the notice stays).
    func postNotice(_ text: String, account: UUID?) {
        status = text
        let offline = account.map { connectionStatuses[$0] != "Connected" } ?? false
        notice = Notice(text: text, account: account, clearsWhenConnected: offline)
        // VoiceOver says it at once: it's something that went wrong or needs attention.
        var announcement = AttributedString(text)
        announcement.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(announcement).post()
    }

    /// The notice's account, named when it isn't the one plainly on screen.
    var noticeAccountLabel: String? {
        guard let id = notice?.account, isAllInboxes || id != accountID,
              let account = accounts.first(where: { $0.id == id }) else { return nil }
        return account.label
    }

    /// Where the window is, for the location bar.
    var locationPlace: LocationBar.Place {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        // A saved search: its name, and what it looks for and where.
        if let saved = shownSavedSearch {
            let colors = saved.account == nil && accounts.count > 1
                ? accounts.map { $0.displayColor(in: accounts).swiftUIColor } : []
            let tint = saved.account.flatMap { id in accounts.first { $0.id == id } }?
                .displayColor(in: accounts).swiftUIColor
            let query = "\u{201C}\(saved.trimmedQuery)\u{201D}"
            return LocationBar.Place(title: saved.name,
                                     detail: accounts.count > 1 ? String(localized: "\(query) in \(savedSearchPlace(saved))") : query,
                                     accountColors: colors, tint: tint,
                                     systemImage: "magnifyingglass.circle.fill")
        }
        if isAllInboxes {
            let colors = accounts.map { $0.displayColor(in: accounts).swiftUIColor }
            if isSearching {
                return LocationBar.Place(title: String(localized: "Search"), detail: String(localized: "\u{201C}\(query)\u{201D} in every account"),
                                         accountColors: colors, tint: nil, systemImage: "magnifyingglass")
            }
            return LocationBar.Place(title: AllInboxes.title, detail: "\(accounts.count) accounts",
                                     accountColors: colors, tint: nil, systemImage: "tray.2.fill")
        }
        let account = currentAccount
        let tint = account?.displayColor(in: accounts).swiftUIColor
        let address = account?.label ?? ""
        if isSearching {
            return LocationBar.Place(title: String(localized: "Search"), detail: String(localized: "\u{201C}\(query)\u{201D} in \(address), every folder"),
                                     tint: tint, systemImage: "magnifyingglass")
        }
        return LocationBar.Place(title: account?.title(for: currentFolder) ?? currentFolder.displayName, detail: address, tint: tint,
                                 systemImage: folderSymbol(currentFolder, in: account))
    }

    /// An icon for the folder: the inbox, Sent, Drafts, and so on by their role in the account.
    func folderSymbol(_ folder: Folder, in account: AccountSettings?) -> String {
        Folder.symbol(for: folder, in: account)
    }

    /// A folder's name as the account shows it (Gmail's All Mail as Archive, say).
    func folderTitle(_ folder: Folder, account id: UUID) -> String {
        accounts.first { $0.id == id }?.title(for: folder) ?? folder.displayName
    }

    /// How wide All Inboxes' account column is: room for the longest address (up to 32
    /// characters; longer ones are shortened in the middle), plus the dot.
    var accountColumnWidth: CGFloat {
        let longest = min(32, accounts.map(\.label.count).max() ?? 10)
        let font = Brand.nsMono(size: ListText.size, weight: .regular)
        let character = ("M" as NSString).size(withAttributes: [.font: font]).width
        return 8 + 5 + CGFloat(longest) * character + 2
    }
}

extension Folder {
    /// An icon for the folder: the inbox, Sent, Drafts, and so on by their role in the account.
    static func symbol(for folder: Folder, in account: AccountSettings?, filled: Bool = true) -> String {
        let fill = filled ? ".fill" : ""
        if folder.id == Folder.inbox.id { return "tray" + fill }
        let roles: [(FolderRole, String)] = [
            (.sent, "paperplane"), (.drafts, "doc"), (.trash, "trash"),
            (.archive, "archivebox"), (.junk, "xmark.bin"),
        ]
        for (role, symbol) in roles where account?.specialFolder(role)?.id == folder.id {
            return symbol + fill
        }
        return "folder" + fill
    }
}
