import SwiftUI

/// The message list's date column: always with the year ("Oct 9, 2026"), and with the time too
/// ("Oct 9, 2026, 2:05 PM") when the list is wide enough. Formats follow the system's region and
/// 12/24-hour settings; the column is as wide as the widest date in that format.
struct DateColumn: Equatable {
    var showsTime: Bool
    var width: CGFloat

    /// Room the subject keeps before the time is given up.
    static let minimumSubjectWidth: CGFloat = 320

    static func format(showingTime: Bool) -> Date.FormatStyle {
        showingTime
            ? .dateTime.year().month(.abbreviated).day().hour().minute()
            : .dateTime.year().month(.abbreviated).day()
    }

    /// The widest a date gets in a format: measured over every month, on the 28th at 22:58
    /// (two-digit day and hour), in the list's monospaced font at its size (ListText).
    static func widestWidth(showingTime: Bool, size: CGFloat = ListText.size) -> CGFloat {
        let font = Brand.nsMono(size: size, weight: .regular)
        let calendar = Calendar.current
        let style = format(showingTime: showingTime)
        var widest: CGFloat = 0
        for month in 1...12 {
            guard let date = calendar.date(from: DateComponents(year: 2026, month: month, day: 28, hour: 22, minute: 58)) else { continue }
            let size = (date.formatted(style) as NSString).size(withAttributes: [.font: font])
            widest = max(widest, ceil(size.width))
        }
        return widest + 4
    }

    /// Measured once for each list text size.
    private static var measured: [CGFloat: (date: CGFloat, dateAndTime: CGFloat)] = [:]

    private static var widths: (date: CGFloat, dateAndTime: CGFloat) {
        let size = ListText.size
        if let known = measured[size] { return known }
        let found = (widestWidth(showingTime: false, size: size), widestWidth(showingTime: true, size: size))
        measured[size] = found
        return found
    }

    static var dateWidth: CGFloat { widths.date }
    static var dateAndTimeWidth: CGFloat { widths.dateAndTime }

    /// For a list this wide, with this much taken by its other columns.
    static func fitting(listWidth: CGFloat, otherColumns: CGFloat) -> DateColumn {
        let roomForTime = listWidth >= otherColumns + dateAndTimeWidth + minimumSubjectWidth
        return DateColumn(showsTime: roomForTime, width: roomForTime ? dateAndTimeWidth : dateWidth)
    }

    func text(_ date: Date?) -> String {
        date?.formatted(Self.format(showingTime: showsTime)) ?? ""
    }
}

/// One line in the message index.
struct IndexRow: View {
    enum Style {
        case plain
        case cursor     // highlighted, not open
        case selected   // part of a multiple selection
        case open       // shown in the reader
    }

    let message: MessageSummary
    let style: Style
    @Environment(\.colorSchemeContrast) private var contrast
    /// Shown in search results, which come from several folders.
    var folderName: String? = nil
    /// Set when the sender is a list that was unsubscribed from (on this date) and this
    /// message came after it should have stopped.
    var leftListDate: Date? = nil
    /// Set when the row is part of a conversation (or stands for a collapsed one).
    var thread: ThreadRow? = nil
    /// Clicking ▸ / ▾ (with the conversation's key).
    var onToggleThread: (String) -> Void = { _ in }
    /// In All Inboxes: which account the message is in (a colored dot and its address).
    var accountBadge: AccountBadge? = nil
    /// Mail you wrote (Sent, Drafts): who it went to, shown in place of the sender.
    var recipients: String? = nil
    /// The columns shown, in the header's order, and the width of each but Subject (which
    /// fills the rest). ContentView works these out from the saved layout (ListColumns.swift).
    var columns: [SortColumn] = [.date, .from, .subject]
    var widths: [SortColumn: CGFloat] = [:]
    /// The date column's format (year always; time when there's room).
    var dateColumn = DateColumn(showsTime: false, width: DateColumn.dateWidth)
    /// The message's labels, as tags before the subject (MailLabel.swift).
    var labels: [LabelChip] = []
    /// The list's text size (ListText), and its widths' scale against the standard size.
    var textSize = ListText.size
    var scale: CGFloat { textSize / ListText.standardSize }

    /// A collapsed conversation shows N, *, and the paperclip (or calendar) if any of its messages would.
    var isFlagged: Bool { thread.map { $0.isCollapsed ? $0.hasFlagged : message.isFlagged } ?? message.isFlagged }
    var isUnread: Bool { thread.map { $0.isCollapsed ? $0.hasUnread : !message.isSeen } ?? !message.isSeen }
    var hasAttachments: Bool { thread.map { $0.isCollapsed ? $0.hasAttachments : message.hasAttachments } ?? message.hasAttachments }
    var hasInvite: Bool { thread.map { $0.isCollapsed ? $0.hasInvite : message.hasInvite } ?? message.hasInvite }

    var body: some View {
        HStack(spacing: 16) {
            // Status columns, Pine-style: * flagged, N new (unread), then a paperclip for attachments
            // (a little calendar instead for an invitation).
            HStack(spacing: 4) {
                (Text(isFlagged ? "*" : " ")
                    + Text(isUnread ? "N" : " ")
                        .font(Brand.mono(size: textSize, weight: .semibold))
                        .foregroundStyle(isFilled ? onFill : Brand.amberInk))
                    .frame(width: 24 * scale, alignment: .leading)
                Image(systemName: hasInvite ? "calendar" : "paperclip")
                    .font(.system(size: 11 * scale))
                    .frame(width: 12 * scale)
                    .opacity(hasAttachments || hasInvite ? 1 : 0)
                    .accessibilityLabel(hasInvite ? "Has an invitation" : "Has attachments")
                    .accessibilityHidden(!hasAttachments && !hasInvite)
                Image(systemName: "nosign")
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(isFilled ? onFill : Brand.amberInk)
                    .frame(width: 12 * scale)
                    .opacity(leftListDate == nil ? 0 : 1)
                    .helpIfAny(leftListDate.map { String(localized: "From a list you unsubscribed from on \($0.formatted(date: .abbreviated, time: .omitted)). It's still mailing you.") } ?? "")
                    .accessibilityLabel("From a list you unsubscribed from")
                    .accessibilityHidden(leftListDate == nil)
            }
            disclosure
            ForEach(columns, id: \.self) { column in
                cell(column)
            }
        }
        .font(Brand.mono(size: textSize))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(isFilled ? onFill : Color.primary)
        .background(background)
        .overlay(alignment: .leading) {
            if isInExpandedThread {
                Rectangle()
                    .fill(groupColor)
                    .frame(width: 4)
                    .accessibilityHidden(true)
            }
        }
        // A rule across the top of an expanded conversation, so it reads as one block.
        .overlay(alignment: .top) {
            if isInExpandedThread, thread?.isFirstOfExpanded == true {
                Rectangle()
                    .fill(groupColor.opacity(0.6))
                    .frame(height: 1)
                    .accessibilityHidden(true)
            }
        }
        // The cursor (highlighted, not open): a pale amber fill and a dark amber bar down the left edge.
        .overlay(alignment: .leading) {
            if style == .cursor {
                Rectangle()
                    .fill(contrast == .increased ? Color.accentColor : Brand.amberInk)
                    .frame(width: isInExpandedThread ? 4 : 3)
                    .accessibilityHidden(true)
            }
        }
        // VoiceOver: the row is one element, read as a sentence (`spokenSummary`), rather than
        // its markers and columns one by one. ContentView adds its actions.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenSummary)
        .accessibilityAddTraits(style == .plain ? .isButton : [.isButton, .isSelected])
    }

    /// What VoiceOver says for the row: its state, who, what, when, then the rest.
    /// "Unread, flagged. From Ann. Lunch Friday. October 9, 2026 at 2:05 PM. Has attachments."
    var spokenSummary: String {
        var parts: [String] = []
        var state: [String] = []
        if style == .open { state.append(String(localized: "Open")) }
        if isUnread { state.append(String(localized: "Unread")) }
        if isFlagged { state.append(String(localized: "Flagged")) }
        if !state.isEmpty { parts.append(state.formatted(.list(type: .and, width: .narrow))) }
        if let bundle = collapsedBundle, let thread {
            parts.append(String(localized: "\(bundle.name) bundle, \(thread.count) messages"))
            if !bundle.senders.isEmpty { parts.append(String(localized: "From \(bundle.senders)")) }
        } else if recipients != nil {
            let to = message.recipientNames
            parts.append(to.isEmpty ? String(localized: "No recipients") : String(localized: "To \(to)"))
            parts.append(message.subject)
        } else {
            let from = message.from.isEmpty ? message.senderAddress : message.from
            parts.append(thread?.isElsewhere == true ? String(localized: "Your reply to \(from)") : String(localized: "From \(from)"))
            parts.append(message.subject)
        }
        if let date = message.date { parts.append(date.formatted(date: .long, time: .shortened)) }
        if hasInvite {
            parts.append(String(localized: "Has an invitation"))
        } else if hasAttachments {
            parts.append(String(localized: "Has attachments"))
        }
        if collapsedBundle == nil, let thread, !thread.isLone {
            if thread.isCollapsed {
                parts.append(String(localized: "Conversation, \(thread.count) messages, folded"))
            } else if thread.isFirstOfExpanded {
                parts.append(thread.bundle.map { String(localized: "First message of the \($0.name) bundle") }
                             ?? String(localized: "First message of a conversation"))
            } else {
                parts.append(thread.bundle.map { String(localized: "In the \($0.name) bundle") }
                             ?? String(localized: "In a conversation"))
            }
        }
        let names = (collapsedBundle == nil ? thread?.bundle.map { [$0.name] } ?? [] : []) + labels.map(\.name)
        if !names.isEmpty {
            parts.append(names.count == 1 ? String(localized: "Label \(names[0])")
                                          : String(localized: "Labels \(names.formatted(.list(type: .and)))"))
        }
        if let accountBadge { parts.append(String(localized: "Account \(accountBadge.label)")) }
        if let folderName, !folderName.isEmpty { parts.append(String(localized: "In \(folderName)")) }
        if leftListDate != nil { parts.append(String(localized: "From a list you unsubscribed from")) }
        return parts.filter { !$0.isEmpty }.joined(separator: ". ")
    }

    /// One column's cell, sized as the header says.
    @ViewBuilder
    func cell(_ column: SortColumn) -> some View {
        let width = widths[column] ?? 100
        switch column {
        case .date:
            Text(dateColumn.text(message.date))
                .lineLimit(1)
                .frame(width: width, alignment: .leading)
                .help(message.date?.formatted(date: .complete, time: .shortened) ?? "")
                .accessibilityLabel(message.date?.formatted(date: .long, time: .shortened) ?? String(localized: "No date"))
        case .account:
            HStack(spacing: 5) {
                if let accountBadge {
                    Circle()
                        .fill(accountBadge.color.swiftUIColor)
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(isFilled ? onFill.opacity(0.8) : Color.clear, lineWidth: 1))
                    Text(accountBadge.label)
                        .lineLimit(1)
                        .truncationMode(.middle)   // "jason.fos…@gmail.com": the domain stays
                        .opacity(0.8)
                }
            }
            .frame(width: width, alignment: .leading)
            .helpIfAny(accountBadge?.label ?? "")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accountBadge.map { "Account: \($0.label)" } ?? "")
        case .folder:
            Text(folderName ?? "")
                .frame(width: width, alignment: .leading)
                .lineLimit(1)
                .truncationMode(.head)   // "…Sent Mail" rather than "[Gmail]/…"
                .opacity(0.7)
        case .from where collapsedBundle != nil:
            // A bundle's row: its symbol and name in its color.
            if let bundle = collapsedBundle {
                HStack(spacing: 5) {
                    Image(systemName: bundle.symbol)
                        .foregroundStyle(isFilled ? onFill : bundle.color.swiftUIColor)
                        .frame(width: 16)
                    Text(bundle.name)
                        .font(Brand.mono(size: textSize, weight: .semibold))
                        .lineLimit(1)
                }
                .frame(width: width, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Bundle: \(bundle.name)")
            }
        case .subject where collapsedBundle != nil:
            // …and who's in it.
            Text(collapsedBundle?.senders ?? "")
                .lineLimit(1)
                .opacity(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .from where recipients != nil:
            Text(recipients ?? "")
                .frame(width: width, alignment: .leading)
                .lineLimit(1)
                .helpIfAny(message.recipientNames)
        case .from:
            Text(thread?.isElsewhere == true ? "\(message.from) (sent)" : message.from)
                .frame(width: width, alignment: .leading)
                .lineLimit(1)
                .opacity(thread?.isElsewhere == true ? 0.6 : 1)
                .helpIfAny(thread?.isElsewhere == true ? String(localized: "Your reply, from \(message.folder.displayName)") : "")
        case .subject:
            HStack(spacing: 5) {
                // An opened-out bundle's messages (and a bundle of one) carry its name.
                if let bundle = thread?.bundle {
                    labelTag(LabelChip(name: bundle.name, color: bundle.color.swiftUIColor))
                }
                ForEach(labels, id: \.self) { label in
                    labelTag(label)
                }
                subjectText
                    .lineLimit(1)
                    .opacity(thread?.isElsewhere == true ? 0.6 : 1)
                    .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .size:
            Text(message.size.map(formattedSize) ?? "")
                .lineLimit(1)
                .opacity(0.7)
                .frame(width: width, alignment: .trailing)
        }
    }

    /// A label as a small rounded tag in its color (gray for a Gmail label not given one).
    func labelTag(_ label: LabelChip) -> some View {
        let color = label.color ?? Color.gray
        return Text(label.name)
            .font(Brand.mono(size: (textSize * 10 / 13).rounded()))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(isFilled ? onFill : Color.primary)
            .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(isFilled ? 0.45 : 0.25)))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(color.opacity(0.6), lineWidth: 1))
            .fixedSize()
            .accessibilityLabel("Label \(label.name)")
    }

    /// ▸ 4 for a collapsed conversation (4 messages), ▾ on the first row of an expanded one.
    @ViewBuilder
    var disclosure: some View {
        let label: String = {
            guard let thread else { return "" }
            if thread.isCollapsed { return "\u{25B8}\(thread.count)" }
            return thread.isFirstOfExpanded ? "\u{25BE}" : ""
        }()
        Text(label)
            .frame(width: 34 * scale, alignment: .leading)
            .contentShape(Rectangle())
            // Anywhere in this column of a conversation's rows folds it up or opens it out
            // (ahead of the row's own click, which opens the message).
            .highPriorityGesture(TapGesture().onEnded { if let thread { onToggleThread(thread.key) } },
                                 including: thread == nil || thread?.isLone == true ? .none : .all)
            .helpIfAny(disclosureHelp)
            .accessibilityLabel(thread?.isCollapsed == true
                                ? (thread?.bundle.map { String(localized: "\($0.name) bundle, \(thread?.count ?? 0) messages") }
                                   ?? String(localized: "Conversation, \(thread?.count ?? 0) messages"))
                                : "")
    }

    var disclosureHelp: String {
        guard let thread, !thread.isLone else { return "" }
        if thread.isCollapsed {
            if let bundle = thread.bundle {
                return String(localized: "The \(bundle.name) bundle of \(thread.count) messages. Click or \u{2192} to show them all.")
            }
            return String(localized: "A conversation of \(thread.count) messages. Click or \u{2192} to show them all.")
        }
        return thread.bundle == nil
            ? String(localized: "Click here or press \u{2190} to fold this conversation up (\\ folds them all)")
            : String(localized: "Click here or press \u{2190} to fold this bundle up (\\ folds them all)")
    }

    /// A collapsed bundle's row (its name and senders instead of one message's).
    var collapsedBundle: BundleInfo? {
        guard let thread, thread.isCollapsed else { return nil }
        return thread.bundle
    }

    /// An expanded conversation's tint and bar: amber, or a bundle's own color.
    var groupColor: Color {
        thread?.bundle?.color.swiftUIColor ?? Brand.amber
    }

    /// In an expanded conversation, tree lines show which message each reply answers.
    var subjectText: Text {
        guard let thread, !thread.isCollapsed, !thread.tree.isEmpty else { return Text(message.subject) }
        let lines = Text(thread.tree + " ").foregroundStyle(isFilled ? onFill.opacity(0.7) : Brand.amberInk)
        return Text("\(lines)\(message.subject)")
    }

    /// An expanded conversation's rows share a bar down the left edge and a faint tint — faint, so
    /// a strong color like a red bundle's never competes with the cursor's fill.
    var isInExpandedThread: Bool {
        thread.map { !$0.isCollapsed && !$0.isLone } ?? false
    }

    /// The open message and a multiple selection are filled; the cursor has a pale fill and its bar.
    var isFilled: Bool { style == .open || style == .selected }

    /// Text and icons on the fill: ink on amber, or white on the deeper accent under Increase Contrast.
    var onFill: Color { contrast == .increased ? Color.white : Brand.onAmber }

    var background: Color {
        switch style {
        case .plain: isInExpandedThread ? groupColor.opacity(0.07) : .clear
        case .cursor: contrast == .increased ? Color.accentColor.opacity(0.25) : Brand.amber.opacity(0.18)
        case .selected, .open: contrast == .increased ? Color.accentColor : Brand.amber
        }
    }
}

/// The buttons shown on an open message.
struct ReaderActions {
    var isSeen: Bool
    var isFlagged: Bool
    /// The message is in the Drafts folder, so it can be opened in Compose again.
    var isDraft: Bool
    /// Mail you wrote (in Sent or Drafts): the header names who it went to, not you.
    var isOwnMail = false
    var editDraft: () -> Void
    /// The open message's mailing list (and whether it was left); nil when it isn't list mail,
    /// and then there's no list bar.
    var listStatus: ListStatus?
    var unsubscribe: () -> Void
    /// Offer to archive everything from this sender in the folder.
    var archiveFromSender: () -> Void
    /// Stop treating the list as left.
    var forgetLeftList: () -> Void
    /// The message is in the junk folder (so the button is Not Junk).
    var isInJunk: Bool
    var junk: () -> Void
    /// The end of the message has been on screen (for the "forwarding unread" check).
    var reachedEnd: () -> Void
    var reply: () -> Void
    var forward: () -> Void
    var archive: () -> Void
    var delete: () -> Void
    var toggleRead: () -> Void
    var toggleFlag: () -> Void
    /// Move to a folder, Snooze, and Label. Nil leaves the button out.
    var move: (() -> Void)? = nil
    var snooze: (() -> Void)? = nil
    var canSnooze = true
    var label: (() -> Void)? = nil
    /// The message's account, and a way to open Compose with a prepared message (Reply to
    /// List, replies to a digest's messages, mail to a list's owner). Nil leaves those
    /// buttons out.
    var accountID: UUID? = nil
    var startDraft: ((Draft) -> Void)? = nil
    /// Sender details' New Message (to an address) and Find Their Mail (a search for mail
    /// from it). Nil leaves the button out.
    var writeTo: ((String) -> Void)? = nil
    var findMailFrom: ((String) -> Void)? = nil
    /// Add to Address Book… for everyone the message names (AddressBookScreen.swift).
    var addPeople: (() -> Void)? = nil
    /// Make Nickname… from the message's sender and recipients (MakeNickname.swift).
    var makeNickname: (() -> Void)? = nil
    /// Its labels and bundle, under the subject (the list, which shows them, is off screen).
    var tags: [LabelChip] = []
    /// Its account, as a tag under the sender (nil with only one account).
    var account: LabelChip? = nil
}


/// The reader's text settings: View ▸ Bigger Text / Smaller Text / Actual Size (⌘+ / ⌘−),
/// Plain Text in Monospaced Font, and Show All Headers (⇧⌘H).
enum ReaderText {
    static let sizeKey = "readerTextSize"
    static let monospacedKey = "plainTextMonospaced"
    static let allHeadersKey = "readerShowsAllHeaders"
    static let standardSize = Double(NSFont.systemFontSize)
    static let sizes: [Double] = [10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28]

    static func bigger(than size: Double) -> Double { sizes.first { $0 > size } ?? size }
    static func smaller(than size: Double) -> Double { sizes.last { $0 < size } ?? size }
}

/// The open message, laid out like a page: the subject and sender at the top, quieter details
/// under them, the draft / list / attachments / images bars as one family of cards, and the
/// text in a readable column, on the system's document background rather than grey.
struct ReaderView: View {
    let message: ParsedMessage?
    let actions: ReaderActions
    /// Called when a link in the message is clicked.
    let onOpenLink: (URL) -> Void
    /// Space scrolls the message through this.
    let scroller: ReaderScroller

    /// Plain text or HTML: nil means the default (HTML only when there's no plain-text version).
    /// Kept by the window (so h and m can change them) and reset for each message.
    @Binding var htmlChoice: Bool?
    @Binding var allowRemoteContent: Bool
    /// The senders whose images always load (shared with Settings).
    @AppStorage(TrustedSenders.storageKey) private var trustedSendersJSON = "[]"
    /// Settings ▸ General ▸ Remote images: block until asked, or load skipping likely trackers.
    @AppStorage(ImageTrackers.settingKey) private var remoteImages = ImageTrackers.ask
    @AppStorage(ReaderText.sizeKey) private var textSize = ReaderText.standardSize
    @AppStorage(ReaderText.monospacedKey) private var monospaced = true
    /// Every header as it arrived, in a card under the header (View ▸ Show All Headers).
    @AppStorage(ReaderText.allHeadersKey) private var showsAllHeaders = false
    /// Long Cc lines show one line until opened out. (A fresh ReaderView per message.)
    @State private var showsAllRecipients = false
    /// The sender details card, from clicking the From line.
    @State private var showsSenderDetails = false

    init(message: ParsedMessage?, actions: ReaderActions, scroller: ReaderScroller,
         htmlChoice: Binding<Bool?>, allowRemoteContent: Binding<Bool>,
         onOpenLink: @escaping (URL) -> Void) {
        self.message = message
        self.actions = actions
        self.scroller = scroller
        self._htmlChoice = htmlChoice
        self._allowRemoteContent = allowRemoteContent
        self.onOpenLink = onOpenLink
    }

    var senderIsTrusted: Bool {
        guard let message, !message.senderAddress.isEmpty else { return false }
        return TrustedSenders.decode(trustedSendersJSON).contains(message.senderAddress)
    }

    /// Images load if you asked for them on this message, or always trust this sender, except
    /// in mail that came encrypted (`MessageSecurity.neverLoadsRemoteContent`, and
    /// `loadsRemoteContentOnlyWhenAsked`).
    var remoteContentAllowed: Bool {
        guard message?.security?.neverLoadsRemoteContent != true else { return false }
        return allowRemoteContent || (senderIsTrusted && !onlyWhenAsked)
    }

    /// Mail that came encrypted: images only when asked for this message.
    var onlyWhenAsked: Bool { message?.security?.loadsRemoteContentOnlyWhenAsked == true }

    /// Loading pictures but leaving out likely trackers: the setting is on, and this message
    /// hasn't been given everything (Load Everything, m, or a trusted sender).
    func skipsTrackers(_ message: ParsedMessage) -> Bool {
        remoteImages == ImageTrackers.skipTrackers && !remoteContentAllowed && !onlyWhenAsked && showsHTML
            && HTMLPage.hasRemoteContent(message.html ?? "")
    }

    /// The message's HTML with likely trackers left out, and what was left out.
    func filtered(_ message: ParsedMessage) -> (html: String, skipped: [ImageTrackers.Skipped]) {
        ImageTrackers.filter(message.html ?? "", recipients: Accounts.all.map(\.address))
    }

    var showsHTML: Bool {
        guard let message, message.html != nil else { return false }
        return htmlChoice ?? !message.hasPlainText
    }

    var body: some View {
        Group {
            if let message {
                VStack(alignment: .leading, spacing: 0) {
                    header(message)
                    bars(message)
                    Brand.rule.frame(height: 1)
                    if showsHTML, skipsTrackers(message) {
                        HTMLMessageView(html: filtered(message).html, allowRemoteContent: true, imagesOnly: true,
                                        trackerAddresses: Accounts.all.map(\.address),
                                        zoom: textSize / ReaderText.standardSize,
                                        onOpenLink: onOpenLink, onReachedEnd: actions.reachedEnd,
                                        scroller: scroller)
                    } else if showsHTML, let html = message.html {
                        HTMLMessageView(html: html, allowRemoteContent: remoteContentAllowed,
                                        zoom: textSize / ReaderText.standardSize,
                                        onOpenLink: onOpenLink, onReachedEnd: actions.reachedEnd,
                                        scroller: scroller)
                    } else if !message.digest.isEmpty {
                        DigestView(digest: message, fontSize: textSize, monospaced: monospaced,
                                   onOpenLink: onOpenLink, onReply: digestReply)
                    } else {
                        PlainTextMessageView(text: message.linkedBody, fontSize: textSize, monospaced: monospaced,
                                             onOpenLink: onOpenLink, onReachedEnd: actions.reachedEnd,
                                             scroller: scroller)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image("LogoMark")
                        .resizable()
                        .scaledToFit()
                        .frame(height: 48)
                        .accessibilityHidden(true)
                    Text("Click a message, or press Return to open the highlighted one.")
                        .foregroundStyle(Brand.inkMuted)
                }
                .font(Brand.mono(.body))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Brand.paper)
    }

    // MARK: - Header

    /// A label or bundle as a small rounded tag in its color, as in the list's rows.
    func tagChip(_ label: LabelChip) -> some View {
        let color = label.color ?? Color.gray
        return Text(label.name)
            .font(Brand.mono(size: (textSize * 10 / 13).rounded()))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.25)))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(color.opacity(0.6), lineWidth: 1))
            .fixedSize()
    }

    /// Subject, then who it's from (name prominent, address quieter), the date, and Cc. For
    /// mail you wrote, who it went to in place of who it's from.
    func header(_ message: ParsedMessage) -> some View {
        let sender = Self.senderName(from: message.from, address: message.senderAddress)
        return HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(message.subject.isEmpty ? String(localized: "(no subject)") : message.subject)
                    .font(Brand.mono(.title3, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    // (No accessibility modifiers in this header: it's selectable text, drawn by an
                    // AppKit view, and a modifier here makes SwiftUI and that view ask each other
                    // for the label without end whenever anything asks for its children: a crash.)
                if actions.account != nil || !actions.tags.isEmpty {
                    HStack(spacing: 5) {
                        if let account = actions.account {
                            tagChip(account)
                        }
                        ForEach(actions.tags, id: \.self) { tag in tagChip(tag) }
                    }
                }
                if actions.isOwnMail && !message.to.isEmpty {
                    recipients(String(localized: "To"), message.to, prominent: true)
                } else {
                    senderLine(message, name: sender)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(message.date)
                        .foregroundStyle(.secondary)
                    if !message.allHeaders.isEmpty {
                        Button(showsAllHeaders ? "Hide Headers" : "All Headers") { showsAllHeaders.toggle() }
                            .buttonStyle(.link)
                            .font(Brand.mono(.callout))
                            .fixedSize()
                            .help("Every header the message arrived with (⇧⌘H)")
                    }
                }
                if !message.cc.isEmpty {
                    recipients(String(localized: "Cc"), message.cc)
                }
            }
            .textSelection(.enabled)
            .font(Brand.mono(.body))
            Spacer(minLength: 8)
            messageButtons
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    /// The sender's name and address. Clicking it shows who they are (SenderDetails.swift).
    @ViewBuilder
    func senderLine(_ message: ParsedMessage, name: String) -> some View {
        let line = HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name)
                .font(Brand.mono(.body, weight: .semibold))
            if !message.senderAddress.isEmpty, name != message.senderAddress {
                Text(message.senderAddress)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        if message.senderAddress.isEmpty {
            line
        } else {
            Button { showsSenderDetails.toggle() } label: { line.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Who this is: other addresses, address books, and how much mail you've exchanged")
                .popover(isPresented: $showsSenderDetails, arrowEdge: .bottom) {
                    SenderDetailsView(address: message.senderAddress, shownName: name,
                                      writeTo: actions.writeTo, findMailFrom: actions.findMailFrom,
                                      addPeople: AddingPeople(message: message).people.count > 1 ? actions.addPeople : nil,
                                      makeNickname: actions.makeNickname,
                                      dismiss: { showsSenderDetails = false })
                }
        }
    }

    /// "Cc: ann@x, bob@y" in a quieter color (or, `prominent`, as the sender's name is); a long
    /// list shows one line with "Show All".
    @ViewBuilder
    func recipients(_ label: String, _ value: String, prominent: Bool = false) -> some View {
        let isLong = value.count > 90 || value.filter({ $0 == "," }).count >= 3
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(label):")
                .foregroundStyle(.tertiary)
            Text(value)
                .font(Brand.mono(.body, weight: prominent ? .semibold : .regular))
                .foregroundStyle(prominent ? .primary : .secondary)
                .lineLimit(showsAllRecipients || !isLong ? nil : 1)
                .truncationMode(.tail)
            if isLong {
                Button(showsAllRecipients ? "Show Less" : "Show All") { showsAllRecipients.toggle() }
                    .buttonStyle(.link)
                    .font(Brand.mono(.callout))
                    .fixedSize()
            }
        }
    }

    /// "Ann Lee <ann@example.com>" → "Ann Lee"; no name → the address.
    static func senderName(from: String, address: String) -> String {
        guard let open = from.firstIndex(of: "<") else {
            return from.isEmpty ? address : from
        }
        let name = from[..<open].trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return name.isEmpty ? (address.isEmpty ? from : address) : name
    }

    // MARK: - Bars

    /// The cards between the header and the text: security, draft, invitation, attachments, HTML.
    @ViewBuilder
    func bars(_ message: ParsedMessage) -> some View {
        let options = optionsBar(for: message)
        let headers = showsAllHeaders && !message.allHeaders.isEmpty
        if actions.isDraft || !message.attachments.isEmpty || message.invite != nil || options != nil || message.security != nil || headers {
            VStack(alignment: .leading, spacing: 6) {
                if headers {
                    allHeadersCard(message.allHeaders)
                }
                if let security = message.security {
                    securityBar(security)
                }
                if actions.isDraft {
                    draftBar
                }
                if let invite = message.invite {
                    ReaderCard(tint: nil, systemImage: "calendar") {
                        InviteCard(invite: invite)
                    }
                }
                if !message.attachments.isEmpty {
                    ReaderCard(tint: nil) {
                        AttachmentList(attachments: message.attachments)
                    }
                }
                if let options {
                    options
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    /// Every header as it arrived, folded lines and all, scrolling when there are many.
    func allHeadersCard(_ headers: String) -> some View {
        ReaderCard(tint: nil) {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView {
                    // (No accessibility modifiers on selectable text: see header(_:).)
                    Text(headers)
                        .font(Brand.mono(size: (textSize * 11 / 13).rounded()))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxHeight: 240)
                HStack(spacing: 12) {
                    Button("Copy Headers") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(headers, forType: .string)
                    }
                    Button("Hide") { showsAllHeaders = false }
                        .help("Hide the headers (⇧⌘H)")
                }
            }
        }
    }

    /// S/MIME (SMIME.swift): encrypted, signed, and whether the signature checked out.
    func securityBar(_ security: MessageSecurity) -> some View {
        let (tint, fill, symbol, text) = SecurityDescription.describe(security)
        return ReaderCard(tint: tint, fill: fill, systemImage: symbol) {
            Text(text)
                .foregroundStyle(tint ?? .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Shown on messages in the Drafts folder.
    var draftBar: some View {
        ReaderCard(tint: .accentColor, systemImage: "doc.text") {
            Text("This is a draft.")
                .foregroundStyle(.secondary)
            Button("Edit Draft") { actions.editDraft() }
                .help("Open this draft in a compose window to keep writing (e)")
        }
    }

    /// On mailing-list mail, beside the other buttons: a Newsletter menu saying which list it
    /// is (or when you left it), with Unsubscribe and the list's own links. Amber when the list
    /// is still mailing after being told to stop.
    func newsletterButton(_ message: ParsedMessage) -> some View {
        let list = actions.listStatus
        let warns = list?.ignoredRequest == true
        return Menu {
            Text(listText(message, list: list))
            Divider()
            if let list {
                if list.left == nil {
                    Button("Unsubscribe…") { actions.unsubscribe() }
                } else if list.canUnsubscribe {
                    Button("Unsubscribe Again…") { actions.unsubscribe() }
                }
            }
            listLinks(message)
            if list?.left != nil {
                Divider()
                Button("Archive All from Sender…") { actions.archiveFromSender() }
                Button("Forget I Unsubscribed") { actions.forgetLeftList() }
            }
        } label: {
            Label("Newsletter", systemImage: list?.left == nil ? "newspaper" : (warns ? "exclamationmark.triangle" : "nosign"))
                .labelStyle(.titleAndIcon)
        }
        .menuStyle(.button)
        .fixedSize()
        .tint(warns ? Brand.amber : nil)
        .help(listText(message, list: list) + String(localized: ". Unsubscribe (k, ⇧⌘K), reply to the list, and the list's links."))
    }

    /// "From the mailing list “Weekly News”", "You unsubscribed from “Weekly News” on Mar 3", …
    func listText(_ message: ParsedMessage, list: ListStatus?) -> String {
        guard let list else {
            return message.digest.isEmpty ? String(localized: "From a mailing list")
                : String(localized: "A digest of \(message.digest.count) messages")
        }
        guard let left = list.left else {
            return String(localized: "From the mailing list \u{201C}\(list.name)\u{201D}")
        }
        let when = left.date.formatted(date: .abbreviated, time: .omitted)
        return list.ignoredRequest
            ? String(localized: "You unsubscribed from \u{201C}\(list.name)\u{201D} on \(when), but it's still mailing you")
            : String(localized: "You unsubscribed from \u{201C}\(list.name)\u{201D} on \(when)")
    }

    // MARK: Mailing lists (MailingList.swift)

    /// Whether the message has list headers worth a button: posting, archive, help, owner.
    func hasListLinks(_ message: ParsedMessage) -> Bool {
        (MailingList.postingAddress(message.listPost) != nil && actions.startDraft != nil)
            || MailingList.bestLink(message.listArchive) != nil
            || MailingList.bestLink(message.listHelp) != nil
            || MailingList.bestLink(message.listOwner) != nil
    }

    /// Reply to List, then the list's archive, help, and owner.
    @ViewBuilder
    func listLinks(_ message: ParsedMessage) -> some View {
        if let address = MailingList.postingAddress(message.listPost), let start = actions.startDraft,
           let account = actions.accountID {
            Button("Reply to List") {
                start(MessageComposer.reply(to: message, accountID: account, sendingTo: address))
            }
            .help("Reply to everyone on the list, at \(address) (⌥⌘R)")
        }
        if let archive = MailingList.bestLink(message.listArchive) {
            listLinkButton(String(localized: "Past Issues Online"), archive)
                .help("The list's archive of past messages, on the web: \(archive.absoluteString)")
        }
        if let help = MailingList.bestLink(message.listHelp) {
            listLinkButton(String(localized: "Help"), help)
                .help("About the list: \(help.absoluteString)")
        }
        if let owner = MailingList.bestLink(message.listOwner) {
            listLinkButton(String(localized: "Email Owner"), owner)
                .help("The list's owner: \(owner.absoluteString)")
        }
    }

    /// One of the list's links. A web page gets a ↗ after its name, since it opens in the
    /// browser (an address opens Compose). An arrow in the text, because macOS menus leave out
    /// SwiftUI's item icons.
    func listLinkButton(_ title: String, _ url: URL) -> some View {
        let isMail = url.scheme?.lowercased() == "mailto"
        return Button(isMail ? title : "\(title) \u{2197}") { openListLink(url) }
    }

    /// A web page goes through the usual link check; an address opens Compose.
    func openListLink(_ url: URL) {
        if url.scheme?.lowercased() == "mailto", let start = actions.startDraft, let account = actions.accountID {
            var mail = Draft(accountID: account)
            let address = url.absoluteString.dropFirst("mailto:".count).split(separator: "?").first.map(String.init) ?? ""
            mail.to = address.removingPercentEncoding ?? address
            start(mail)
        } else {
            onOpenLink(url)
        }
    }

    /// A reply to one of a digest's messages (to its author, or to the list).
    var digestReply: ((ParsedMessage, Bool) -> Void)? {
        guard let start = actions.startDraft, let account = actions.accountID else { return nil }
        return { message, toList in
            let address = toList ? MailingList.postingAddress(message.listPost) : nil
            start(MessageComposer.reply(to: message, accountID: account, sendingTo: address))
        }
    }

    /// Reply, Archive, and so on, for people who'd rather click than type.
    /// The buttons that act on the open message (the toolbar keeps only Get Mail, New
    /// Message, Go to Folder, and search). Two rows when the reader is too narrow for one.
    var messageButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                newsletter
                replyButtons
                filingButtons
                markingButtons
            }
            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 10) {
                    newsletter
                    replyButtons
                    filingButtons
                }
                markingButtons
            }
        }
        .font(.system(size: 15))     // bigger icons than the default small buttons
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    /// The Newsletter menu, on mailing-list mail.
    @ViewBuilder
    var newsletter: some View {
        if let message, actions.listStatus != nil || hasListLinks(message) {
            newsletterButton(message)
        }
    }

    var replyButtons: some View {
        HStack(spacing: 4) {
            Button(action: actions.reply) {
                Image(systemName: "arrowshape.turn.up.left")
            }
            .help("Reply (r, ⌘R)")
            .accessibilityLabel("Reply")
            Button(action: actions.forward) {
                Image(systemName: "arrowshape.turn.up.right")
            }
            .help("Forward, with attachments (f, ⇧⌘F)")
            .accessibilityLabel("Forward")
        }
    }

    var filingButtons: some View {
        HStack(spacing: 4) {
            Button(action: actions.archive) {
                Image(systemName: "archivebox")
            }
            .help("Archive (a, ⌃⌘A)")
            .accessibilityLabel("Archive")
            Button(action: actions.delete) {
                Image(systemName: "trash")
            }
            .help("Delete (d, ⌘⌫)")
            .accessibilityLabel("Delete")
            Button(action: actions.junk) {
                Image(systemName: actions.isInJunk ? "tray.and.arrow.up" : "xmark.bin")
            }
            .help(actions.isInJunk
                  ? "Not Junk: back to the inbox, and don't treat this sender as junk (j, ⇧⌘J)"
                  : "Junk: move to Junk, and this sender's future mail too (j, ⇧⌘J)")
            .accessibilityLabel(actions.isInJunk ? "Not Junk" : "Junk")
            if let move = actions.move {
                Button(action: move) {
                    Image(systemName: "folder")
                }
                .help("Move to a folder (s, ⇧⌘M)")
                .accessibilityLabel("Move to Folder")
            }
        }
    }

    var markingButtons: some View {
        HStack(spacing: 4) {
            if let snooze = actions.snooze {
                Button(action: snooze) {
                    Image(systemName: "clock")
                }
                .help("Snooze until a time you choose (z)")
                .accessibilityLabel("Snooze")
                .disabled(!actions.canSnooze)
            }
            if let label = actions.label {
                Button(action: label) {
                    Image(systemName: "tag")
                }
                .help("Add or remove labels (t)")
                .accessibilityLabel("Label")
            }
            Button(action: actions.toggleRead) {
                Image(systemName: actions.isSeen ? "envelope.badge" : "envelope.open")
            }
            .help(actions.isSeen ? "Mark as unread (u, ⇧⌘U)" : "Mark as read (u, ⇧⌘U)")
            .accessibilityLabel(actions.isSeen ? "Mark as Unread" : "Mark as Read")
            Button(action: actions.toggleFlag) {
                Image(systemName: actions.isFlagged ? "flag.fill" : "flag")
            }
            .help(actions.isFlagged ? "Unflag (*, ⇧⌘L)" : "Flag (*, ⇧⌘L)")
            .accessibilityLabel(actions.isFlagged ? "Unflag" : "Flag")
            if let message, HTMLPage.hasRemoteContent(message.html ?? "") {
                imagesButton(message)
            }
        }
    }

    // MARK: Images

    /// The message's images aren't all loading yet (blocked, or loading without trackers).
    var canLoadImages: Bool {
        message?.security?.neverLoadsRemoteContent != true && !(showsHTML && remoteContentAllowed)
    }

    /// Images load for this message only because it was asked, so it can be taken back.
    var canBlockImages: Bool {
        showsHTML && allowRemoteContent && !senderIsTrusted
    }

    /// Loads the images, switching to the HTML version first if needed.
    func loadImages() {
        if !showsHTML { htmlChoice = true }
        allowRemoteContent = true
    }

    func setSenderTrusted(_ trusted: Bool) {
        guard let address = message?.senderAddress, !address.isEmpty else { return }
        var list = TrustedSenders.decode(trustedSendersJSON)
        list.removeAll { $0 == address }
        if trusted { list.append(address) }
        trustedSendersJSON = TrustedSenders.encode(list)
    }

    /// Beside Flag, on a message with remote images: a menu saying what's loading, with Load
    /// Images or Block Images, and Always Load from the sender.
    func imagesButton(_ message: ParsedMessage) -> some View {
        let sender = message.senderAddress
        let canLoad = canLoadImages
        let skipping = showsHTML && skipsTrackers(message)
        let status: String
        let symbol: String
        if message.security?.neverLoadsRemoteContent == true {
            symbol = "photo.badge.exclamationmark"
            status = String(localized: "Remote images never load in mail encrypted with S/MIME: someone could change a copy so that loading them sends its text to them.")
        } else if showsHTML && senderIsTrusted && !onlyWhenAsked {
            symbol = "photo.fill"
            status = String(localized: "Images load automatically from this sender.")
        } else if skipping {
            let skipped = filtered(message).skipped
            symbol = "eye.slash"
            status = skipped.isEmpty ? String(localized: "Images loaded. No likely trackers found.")
                : String(localized: "Images loaded, leaving out \(ImageTrackers.summary(skipped)).")
        } else if canLoad && onlyWhenAsked {
            symbol = "photo.badge.exclamationmark"
            status = String(localized: "Remote images in encrypted mail load only when you ask, even from a sender you always load.")
        } else if canLoad {
            symbol = "photo.badge.exclamationmark"
            status = String(localized: "Remote images are blocked, so the sender can't tell you opened this.")
        } else {
            symbol = "photo"
            status = String(localized: "This message's images are loading.")
        }
        return Menu {
            Text(status)
            Divider()
            if canLoad {
                Button(skipping ? "Load Everything (m)" : "Load Images (m)") { loadImages() }
            }
            if canBlockImages {
                Button(remoteImages == ImageTrackers.skipTrackers ? "Leave Out Trackers" : "Block Images") {
                    allowRemoteContent = false
                }
            }
            if !sender.isEmpty {
                Toggle("Always Load from \(sender)", isOn: Binding(
                    get: { senderIsTrusted },
                    set: { trusted in
                        setSenderTrusted(trusted)
                        if trusted && !showsHTML { htmlChoice = true }
                    }))
            }
        } label: {
            Image(systemName: symbol)
        }
        .menuStyle(.button)     // drawn like the bordered buttons beside it
        .menuIndicator(.hidden)
        .fixedSize()
        .help(status)
        .accessibilityLabel("Images")
        // (No accessibilityValue: on this AppKit-backed menu, SwiftUI and AppKit then ask each
        // other for the label without end, and the app crashes. The tooltip says what's blocked.)
    }

    /// The Plain Text / HTML switch, when the message has both; nil otherwise. (Images are the
    /// toolbar's images button, ContentView.)
    func optionsBar(for message: ParsedMessage) -> AnyView? {
        guard message.hasPlainText && message.html != nil else { return nil }
        return AnyView(ReaderCard(tint: nil, systemImage: "doc.richtext") {
            Text(showsHTML ? "Showing the formatted version." : "Showing the plain-text version.")
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button(showsHTML ? "Show Plain Text" : "Show HTML") {
                htmlChoice = !showsHTML
            }
            .help(showsHTML ? "Show the message's plain-text version (h)" : "Show the message's formatted (HTML) version (h)")
        })
    }
}

/// One of the reader's bars, drawn as a card: a soft tint (or a neutral one), a stripe of the
/// tint down the left edge, an icon, then the content in a row.
struct ReaderCard<Content: View>: View {
    var tint: Color?
    /// The stripe and background, when they differ from the icon's tint (a warning's amber fill
    /// beside its amber-ink icon).
    var fill: Color? = nil
    var systemImage: String? = nil
    @ViewBuilder var content: Content
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(tint ?? Color.secondary)
                    .frame(width: 16)
                    .accessibilityHidden(true)
            }
            content
            Spacer(minLength: 0)
        }
        .font(Brand.mono(.callout))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((fill ?? tint ?? Color.secondary).opacity(contrast == .increased ? 0.2 : 0.09),
                    in: RoundedRectangle(cornerRadius: Brand.Radius.md))
        .overlay(alignment: .leading) {
            if let stripe = fill ?? tint {
                UnevenRoundedRectangle(topLeadingRadius: Brand.Radius.md, bottomLeadingRadius: Brand.Radius.md)
                    .fill(stripe)
                    .frame(width: 3)
            }
        }
    }
}


/// The reader's words for what S/MIME found.
enum SecurityDescription {
    static func describe(_ security: MessageSecurity) -> (tint: Color?, fill: Color?, symbol: String, text: String) {
        if let problem = security.problem {
            return (Brand.danger, nil, "lock.slash", problem)
        }
        let kind = security.kind == .pgp ? "PGP" : "S/MIME"
        let lock = security.encrypted ? String(localized: "Encrypted (\(kind)). ") : (security.signature != nil ? "\(kind). " : "")
        // A good signature over part of the text: never green, since the rest could be anyone's.
        let partly = String(localized: "Only part of this message is signed: the text between \u{201C}BEGIN PGP SIGNED MESSAGE\u{201D} and \u{201C}BEGIN PGP SIGNATURE\u{201D}. Anything above or below it could have been added by anyone.")
        switch security.signature {
        case .valid(let signer)? where security.partlySigned:
            return (Brand.amberInk, Brand.amber, "exclamationmark.shield",
                    lock + String(localized: "Signed by \(signer), and the signed part checks out. ") + partly)
        case .unverifiedKey(let signer)? where security.partlySigned:
            return (Brand.amberInk, Brand.amber, "exclamationmark.shield",
                    lock + String(localized: "Signed with a key for \(signer), not one you\u{2019}ve verified. ") + partly)
        case .valid(let signer)?:
            return (Brand.success, nil, security.encrypted ? "lock.fill" : "checkmark.seal.fill",
                    lock + String(localized: "Signed by \(signer), and it checks out: nothing was changed after it was sent."))
        case .wrongSigner(let signer, let sender)?:
            return (Brand.amberInk, Brand.amber, "exclamationmark.shield",
                    lock + String(localized: "Signed by \(signer), not by the sender (\(sender.isEmpty ? String(localized: "unknown") : sender)). It may not be from who it says."))
        case .untrusted(let signer, let matches)?:
            return (Brand.amberInk, Brand.amber, "exclamationmark.shield",
                    lock + (matches
                        ? String(localized: "Signed by \(signer), unchanged since, but this Mac doesn\u{2019}t trust the certificate (made by the sender themselves, or by an unknown issuer).")
                        : String(localized: "Signed by \(signer) (not the sender), unchanged since, but this Mac doesn\u{2019}t trust the certificate (made by the sender themselves, or by an unknown issuer).")))
        case .invalid(let reason)?:
            return (Brand.danger, nil, "xmark.seal.fill", lock + String(localized: "The signature doesn\u{2019}t check out: \(reason)"))
        case .unverifiedKey(let signer)?:
            return (Brand.amberInk, Brand.amber, "exclamationmark.shield",
                    lock + String(localized: "Signed with a key for \(signer), unchanged since, but not one you\u{2019}ve verified: it was picked up automatically, and anyone can send a key with any address on it. To trust it, compare its fingerprint with them (Settings \u{25B8} Privacy)."))
        case .unknownKey?:
            return (Brand.amberInk, Brand.amber, "questionmark.key.filled",
                    lock + String(localized: "Signed with a PGP key that isn\u{2019}t known here yet, so the signature can\u{2019}t be checked."))
        case nil:
            return (nil, nil, "lock.fill", String(localized: "Encrypted to you. Only your key could open it."))
        }
    }
}

extension View {
    /// A tooltip only when there's something to say. Each `.help` sets up hover tracking even
    /// when empty, which adds up over a long list's rows as they scroll into view.
    @ViewBuilder
    func helpIfAny(_ text: String) -> some View {
        if text.isEmpty { self } else { help(text) }
    }
}
