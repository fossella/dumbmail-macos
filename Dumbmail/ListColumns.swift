import SwiftUI
import AppKit

/// The message list's columns: a header row over the list naming them, Eudora-style. Click a
/// header to sort by it (again to reverse; an arrow shows the order). Drag a header sideways to
/// move its column, or drag the divider at its right edge to resize it (Subject takes whatever
/// room is left). Right-click a header for Move Left / Move Right and the optional Size and
/// Account columns. Order, widths, and sort are remembered. Sorting reorders only what's in the
/// list; finding is search's job.
nonisolated enum SortColumn: String, Sendable, CaseIterable, Codable {
    case date, account, folder, from, subject, size

    var title: String {
        switch self {
        case .date: return String(localized: "Date")
        case .account: return String(localized: "Account")
        case .folder: return String(localized: "Folder")
        case .from: return String(localized: "From")
        case .subject: return String(localized: "Subject")
        case .size: return String(localized: "Size")
        }
    }

    /// The order a first click gives: newest, largest first for dates and sizes; A to Z otherwise.
    var startsAscending: Bool { self != .date && self != .size }

    /// Subject fills the room the other columns leave; the rest have widths.
    var isFlexible: Bool { self == .subject }
}

nonisolated struct ListSort: Equatable, Sendable {
    var column: SortColumn
    var ascending: Bool

    /// Newest first: the order the list comes in, so nothing needs sorting.
    static let standard = ListSort(column: .date, ascending: false)
    var isStandard: Bool { self == .standard }

    /// Clicking a header: the same column flips its order; another starts in its natural order.
    func clicking(_ clicked: SortColumn) -> ListSort {
        clicked == column ? ListSort(column: column, ascending: !ascending)
                          : ListSort(column: clicked, ascending: clicked.startsAscending)
    }

    /// "Re: Re: Fwd: Lunch" and "lunch" sort together.
    static func subjectKey(_ subject: String) -> String {
        var text = subject.trimmingCharacters(in: .whitespaces).lowercased()
        let prefixes = ["re:", "fwd:", "fw:", "aw:", "wg:", "sv:", "tr:"]
        var changed = true
        while changed {
            changed = false
            for prefix in prefixes where text.hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                changed = true
            }
        }
        return text
    }

    /// Sorts rows, keeping each expanded conversation's rows together and in their own order:
    /// consecutive rows with the same `group` key move as one block, placed by its newest message
    /// (or by `place`, for a conversation keeping its place: ContentView.holdPlaces).
    func apply<Row>(_ rows: [Row], group: (Row) -> String?, message: (Row) -> MessageSummary,
                    place: (String) -> MessageSummary? = { _ in nil },
                    accountLabel: (UUID) -> String,
                    from: (MessageSummary) -> String = { $0.from }) -> [Row] {
        guard !isStandard, rows.count > 1 else { return rows }
        var blocks: [[Row]] = []
        var lastKey: String?
        for row in rows {
            let key = group(row)
            if let key, key == lastKey, !blocks.isEmpty {
                blocks[blocks.count - 1].append(row)
            } else {
                blocks.append([row])
            }
            lastKey = key
        }
        func lead(_ block: [Row]) -> MessageSummary {
            if let key = group(block[0]), let held = place(key) { return held }
            return block.map(message).min(by: Threading.newerFirst) ?? message(block[0])
        }
        let keyed = blocks.map { (lead($0), $0) }
        let sortedBlocks = keyed.sorted { a, b in
            let (x, y) = (a.0, b.0)
            let ordered: ComparisonResult
            switch column {
            case .date:
                ordered = Threading.order(x, y) ? .orderedAscending : (Threading.order(y, x) ? .orderedDescending : .orderedSame)
            case .account: ordered = accountLabel(x.account).localizedStandardCompare(accountLabel(y.account))
            case .folder: ordered = x.folder.displayName.localizedStandardCompare(y.folder.displayName)
            case .from: ordered = from(x).localizedStandardCompare(from(y))
            case .subject: ordered = Self.subjectKey(x.subject).localizedStandardCompare(Self.subjectKey(y.subject))
            case .size: ordered = (x.size ?? 0) == (y.size ?? 0) ? .orderedSame : ((x.size ?? 0) < (y.size ?? 0) ? .orderedAscending : .orderedDescending)
            }
            if ordered == .orderedSame { return Threading.newerFirst(x, y) }   // ties: newest first
            return ascending ? ordered == .orderedAscending : ordered == .orderedDescending
        }
        return sortedBlocks.flatMap { $0.1 }
    }
}

/// The list's column order, the widths set by dragging, and whether Size shows. Saved as JSON.
nonisolated struct ListLayout: Codable, Equatable, Sendable {
    var order: [SortColumn] = ListLayout.standardOrder
    /// Widths set by dragging, by column; a column not here uses its standard (or automatic) width.
    var widths: [String: Double] = [:]
    var showsSize = false

    static let standardOrder: [SortColumn] = [.date, .account, .folder, .from, .subject, .size]
    static let widthRange: ClosedRange<CGFloat> = 60...600
    /// Width of the status columns (* N, paperclip, ⊘) and the conversation column (▸ 3), at
    /// the list's text size (IndexRow draws them the same).
    static var statusWidth: CGFloat { 24 * ListText.scale + 4 + 12 * ListText.scale + 4 + 12 * ListText.scale }
    static var conversationWidth: CGFloat { 34 * ListText.scale }
    static let gap: CGFloat = 16
    static let padding: CGFloat = 8

    /// Standard widths (at the list's text size); Date and Account work theirs out (nil here).
    static func standardWidth(_ column: SortColumn) -> CGFloat? {
        let width: CGFloat
        switch column {
        case .from: width = 200
        case .folder: width = 130
        case .size: width = 70
        case .date, .account, .subject: return nil
        }
        return (width * ListText.scale).rounded()
    }

    func setWidth(_ column: SortColumn) -> CGFloat? {
        widths[column.rawValue].map { CGFloat($0) }
    }

    mutating func resize(_ column: SortColumn, to width: CGFloat) {
        widths[column.rawValue] = Double(min(max(width, Self.widthRange.lowerBound), Self.widthRange.upperBound))
    }

    /// Moves a column to where `target` (another shown column) is, among those shown; hidden
    /// columns keep their places relative to the rest.
    mutating func move(_ column: SortColumn, to target: SortColumn) {
        guard column != target, let from = order.firstIndex(of: column), order.contains(target) else { return }
        order.remove(at: from)
        let to = order.firstIndex(of: target)!
        // Moving right lands after the target; moving left, before it.
        order.insert(column, at: from <= to ? to + 1 : to)
    }

    /// Move Left / Move Right: past the neighboring shown column.
    mutating func step(_ column: SortColumn, by offset: Int, shown: [SortColumn]) {
        guard let index = shown.firstIndex(of: column), shown.indices.contains(index + offset) else { return }
        move(column, to: shown[index + offset])
    }

    /// Every column listed once (older saved layouts, or ones missing a column, are repaired).
    var repaired: ListLayout {
        var copy = self
        var seen: [SortColumn] = []
        for column in order where !seen.contains(column) { seen.append(column) }
        for column in Self.standardOrder where !seen.contains(column) { seen.append(column) }
        copy.order = seen
        return copy
    }

    /// Where each shown column starts and how wide it is, in a header or row `totalWidth` wide.
    /// Subject gets what's left (at least 80).
    static func frames(columns: [SortColumn], widths: [SortColumn: CGFloat], totalWidth: CGFloat)
        -> [(column: SortColumn, x: CGFloat, width: CGFloat)] {
        let fixed = columns.filter { !$0.isFlexible }.reduce(0) { $0 + (widths[$1] ?? 0) }
        let gaps = gap * CGFloat(columns.count + 1)
        let flexible = max(80, totalWidth - padding * 2 - statusWidth - conversationWidth - gaps - fixed)
        var x = padding + statusWidth + gap + conversationWidth + gap
        var frames: [(SortColumn, CGFloat, CGFloat)] = []
        for column in columns {
            let width = column.isFlexible ? flexible : (widths[column] ?? 0)
            frames.append((column, x, width))
            x += width + gap
        }
        return frames
    }

    /// Where a header dragged by `offset` lands: the shown column under its middle.
    static func dropTarget(dragging column: SortColumn, offset: CGFloat,
                           frames: [(column: SortColumn, x: CGFloat, width: CGFloat)]) -> SortColumn? {
        guard let own = frames.first(where: { $0.column == column }) else { return nil }
        let middle = own.x + own.width / 2 + offset
        if let first = frames.first, middle < first.x { return first.column }
        if let last = frames.last, middle > last.x + last.width { return last.column }
        return frames.first { middle >= $0.x && middle < $0.x + $0.width + gap }?.column
    }
}

/// The message list's text size: View ▸ Bigger List Text / Smaller List Text (⌥⌘+ / ⌥⌘−).
/// Its columns' standard widths, the date column, and the header grow with it.
nonisolated enum ListText {
    static let sizeKey = "listTextSize"
    /// 13 pt, the Mac's standard text size (NSFont.systemFontSize).
    static let standardSize: CGFloat = 13
    static let sizes: [CGFloat] = [11, 12, 13, 14, 15, 16, 18, 20, 22, 24]

    static var size: CGFloat {
        (UserDefaults.standard.object(forKey: sizeKey) as? Double).map { CGFloat($0) } ?? standardSize
    }

    static var scale: CGFloat { size / standardSize }

    static func bigger(than size: Double) -> Double { Double(sizes.first { $0 > CGFloat(size) } ?? CGFloat(size)) }
    static func smaller(than size: Double) -> Double { Double(sizes.last { $0 < CGFloat(size) } ?? CGFloat(size)) }
}

/// The header row over the message list. Its columns line up with IndexRow's.
struct ColumnHeaderRow: View {
    let columns: [SortColumn]
    let widths: [SortColumn: CGFloat]
    let sort: ListSort
    let showsSize: Bool
    let showsAccount: Bool
    /// The Account column can be turned on and off (All Inboxes only).
    let canShowAccount: Bool
    /// From is headed To (Sent, Drafts).
    var showsRecipients = false
    /// The list's text size (ListText), so the header is drawn again when it changes.
    var textSize = ListText.size
    var onSort: (SortColumn) -> Void
    var onResize: (SortColumn, CGFloat) -> Void
    var onMove: (SortColumn, SortColumn) -> Void
    var onStep: (SortColumn, Int) -> Void
    var onToggleSize: () -> Void
    var onToggleAccount: () -> Void
    var onReset: () -> Void

    @State private var dragging: SortColumn?
    @State private var dragOffset: CGFloat = 0
    @State private var totalWidth: CGFloat = 0

    private var frames: [(column: SortColumn, x: CGFloat, width: CGFloat)] {
        ListLayout.frames(columns: columns, widths: widths, totalWidth: totalWidth)
    }

    var body: some View {
        HStack(spacing: ListLayout.gap) {
            Color.clear.frame(width: ListLayout.statusWidth, height: 1)
            Color.clear.frame(width: ListLayout.conversationWidth, height: 1)
            ForEach(columns, id: \.self) { column in
                cell(column)
            }
        }
        .font(Brand.mono(size: (12 * textSize / ListText.standardSize).rounded()))
        .padding(.horizontal, ListLayout.padding)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.paperSunken)
        .coordinateSpace(name: "columnHeader")
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { totalWidth = $0 }
        .contextMenu { commonMenuItems }
    }

    @ViewBuilder
    private var commonMenuItems: some View {
        Toggle("Size Column", isOn: Binding(get: { showsSize }, set: { _ in onToggleSize() }))
        if canShowAccount {
            Toggle("Account Column", isOn: Binding(get: { showsAccount }, set: { _ in onToggleAccount() }))
        }
        Divider()
        Button("Reset Columns") { onReset() }
    }

    @ViewBuilder
    private func cell(_ column: SortColumn) -> some View {
        let isSorted = sort.column == column
        let isDragging = dragging == column
        let alignment: Alignment = column == .size ? .trailing : .leading
        let label = HStack(spacing: 3) {
            Text(column == .from && showsRecipients ? String(localized: "To") : column.title)
                .font(Brand.mono(.callout, weight: isSorted ? .semibold : .regular))
                .foregroundStyle(isSorted ? Color.primary : Color.secondary)
            if isSorted {
                Image(systemName: sort.ascending ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: alignment)
        .contentShape(Rectangle())
        .background(isDragging ? Color.accentColor.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
        // Drag sideways to move the column; a click (no drag) sorts by it.
        .gesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .named("columnHeader"))
                .onChanged { drag in
                    dragging = column
                    dragOffset = drag.translation.width
                }
                .onEnded { drag in
                    if let target = ListLayout.dropTarget(dragging: column, offset: drag.translation.width, frames: frames) {
                        onMove(column, target)
                    }
                    dragging = nil
                    dragOffset = 0
                }
                .exclusively(before: TapGesture().onEnded { onSort(column) })
        )
        .help("Click to sort by \(column.title.lowercased()) (again to reverse); drag sideways to move the column")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isSorted ? (sort.ascending ? String(localized: "\(column.title) column, sorted ascending") : String(localized: "\(column.title) column, sorted descending"))
                            : String(localized: "\(column.title) column"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSort(column) }
        .contextMenu {
            Button("Sort by \(column.title)") { onSort(column) }
            Button("Move Left") { onStep(column, -1) }
                .disabled(columns.first == column)
            Button("Move Right") { onStep(column, 1) }
                .disabled(columns.last == column)
            Divider()
            commonMenuItems
        }

        Group {
            if column.isFlexible {
                label.frame(maxWidth: .infinity, alignment: alignment)
            } else {
                let width = widths[column] ?? 60
                label
                    .frame(width: width, alignment: alignment)
                    .overlay(alignment: .trailing) {
                        // Centered in the gap between this column and the next.
                        ResizeHandle(width: width) { onResize(column, $0) }
                            .offset(x: (ListLayout.gap + 9) / 2)
                    }
            }
        }
        .offset(x: isDragging ? dragOffset : 0)
        .zIndex(isDragging ? 1 : 0)
    }
}

/// The drag handle at a column header's right edge. The drag is measured in the window's
/// coordinates, not the handle's own (the handle moves as the column grows, which made a
/// handle-relative drag feed back on itself and shiver).
private struct ResizeHandle: View {
    let width: CGFloat
    let onChange: (CGFloat) -> Void
    @State private var startWidth: CGFloat?
    @State private var isHovering = false

    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(isHovering || startWidth != nil ? 0.8 : 0.35))
            .frame(width: 1, height: 14)
            .frame(width: 9)
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside != isHovering else { return }
                isHovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        if startWidth == nil { startWidth = width }
                        onChange((startWidth ?? width) + drag.translation.width)
                    }
                    .onEnded { _ in startWidth = nil }
            )
            .accessibilityHidden(true)
    }
}

// MARK: - In the main window

extension ContentView {
    var listSort: ListSort {
        ListSort(column: SortColumn(rawValue: sortColumnName) ?? .date, ascending: sortAscending)
    }

    /// The saved column layout (order, widths, Size).
    var listLayout: ListLayout {
        guard let data = listLayoutJSON.data(using: .utf8),
              let layout = try? JSONDecoder().decode(ListLayout.self, from: data) else { return ListLayout() }
        return layout.repaired
    }

    func changeListLayout(_ change: (inout ListLayout) -> Void) {
        var layout = listLayout
        change(&layout)
        if let data = try? JSONEncoder().encode(layout), let text = String(data: data, encoding: .utf8) {
            listLayoutJSON = text
        }
    }

    /// The columns shown here, in order: Account only in All Inboxes (if on), Folder only in
    /// search results, Size if turned on.
    var shownColumns: [SortColumn] {
        let layout = listLayout
        return layout.order.filter { column in
            switch column {
            case .account: return isAllInboxes && showAccountColumn
            case .folder: return isSearching
            case .size: return layout.showsSize
            case .date, .from, .subject: return true
            }
        }
    }

    /// A column's width when it hasn't been dragged.
    func automaticWidth(_ column: SortColumn) -> CGFloat {
        ListLayout.standardWidth(column) ?? (column == .account ? accountColumnWidth : 100)
    }

    /// The width of each shown column but Subject: as dragged, else standard, else worked out
    /// (Date: room for the time when the list is wide enough; Account: the longest address).
    var columnWidths: [SortColumn: CGFloat] {
        let layout = listLayout
        var widths: [SortColumn: CGFloat] = [:]
        for column in shownColumns where !column.isFlexible && column != .date {
            widths[column] = layout.setWidth(column) ?? automaticWidth(column)
        }
        widths[.date] = dateColumn.width
        return widths
    }

    /// The date column's format and width: as dragged (with the time once it fits), or chosen
    /// for the list's width (time when there's room beside the other columns and a readable subject).
    var dateColumn: DateColumn {
        if let set = listLayout.setWidth(.date) {
            return DateColumn(showsTime: set >= DateColumn.dateAndTimeWidth, width: set)
        }
        let layout = listLayout
        var others = ListLayout.padding * 2 + ListLayout.statusWidth + ListLayout.conversationWidth
            + ListLayout.gap * CGFloat(shownColumns.count + 1)
        for column in shownColumns where !column.isFlexible && column != .date {
            others += layout.setWidth(column) ?? automaticWidth(column)
        }
        return DateColumn.fitting(listWidth: indexWidth, otherColumns: others)
    }

    /// Sorts rows for the list (each expanded conversation stays together).
    func sortedRows<Row>(_ rows: [Row], group: (Row) -> String?, message: (Row) -> MessageSummary,
                         place: (String) -> MessageSummary? = { _ in nil }) -> [Row] {
        let labels = Dictionary(accounts.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        return listSort.apply(rows, group: group, message: message, place: place, accountLabel: { labels[$0] ?? "" },
                              from: { shownRecipients(for: $0) ?? $0.from })
    }

    /// Whether a folder holds mail you wrote (its account's Sent or Drafts).
    func isOwnMail(_ folder: Folder, account id: UUID) -> Bool {
        guard let account = accounts.first(where: { $0.id == id }) else { return false }
        return folder.id == account.sentFolder.id || folder.id == account.draftsFolder.id
    }

    /// The list shows Sent and Drafts by who the mail went to: From becomes To.
    var listShowsRecipients: Bool {
        !isSearching && !isAllInboxes && currentAccount.map { isOwnMail(currentFolder, account: $0.id) } == true
    }

    /// Who a message went to, for its From column: in Sent or Drafts, or (marked "To:") in
    /// search results from either. Nil for mail shown by its sender.
    func shownRecipients(for message: MessageSummary) -> String? {
        if listShowsRecipients { return message.recipientNames }
        guard isSearching, isOwnMail(message.folder, account: message.account) else { return nil }
        return String(localized: "To: \(message.recipientNames)")
    }

    /// The header row, wired to the window's settings.
    var columnHeader: some View {
        let shown = shownColumns
        return ColumnHeaderRow(
            columns: shown,
            widths: columnWidths,
            sort: listSort,
            showsSize: listLayout.showsSize,
            showsAccount: showAccountColumn,
            canShowAccount: isAllInboxes,
            showsRecipients: listShowsRecipients,
            textSize: listTextSize,
            onSort: { column in
                let next = listSort.clicking(column)
                sortColumnName = next.column.rawValue
                sortAscending = next.ascending
                resortList()
            },
            onResize: { column, width in changeListLayout { $0.resize(column, to: width) } },
            onMove: { column, target in changeListLayout { $0.move(column, to: target) } },
            onStep: { column, offset in changeListLayout { $0.step(column, by: offset, shown: shown) } },
            onToggleSize: { changeListLayout { $0.showsSize.toggle() } },
            onToggleAccount: { showAccountColumn.toggle() },
            onReset: { listLayoutJSON = "" })
    }

    /// After the sort changes: the same rows in the new order, the cursor where it was.
    /// Choosing a sort lets go of any places held (`holdPlaces`).
    func resortList() {
        settleTask?.cancel()
        settleTask = nil
        heldPlaces = [:]
        if isSearching { runSearch() } else { rebuildRows() }
    }
}
