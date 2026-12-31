import SwiftUI

/// Load Older: mail older than what a folder's first sync fetched (the newest 1,000), a batch at
/// a time. A row at the bottom of the message list, `o`, and Mailbox ▸ Load Older Messages.
nonisolated enum OlderMail {
    /// Settings ▸ General: load older mail by itself when the list is scrolled to its end.
    static let onScrollKey = "loadOlderOnScroll"

    /// How many older messages one Load Older fetches.
    static let batchSize = 1_000

    /// How many positions each step of the walk down the folder asks UIDs for. Each answer is
    /// its own short line, so this only sets how many round trips the walk takes.
    static let walkPageSize = 5_000

    /// From one page of the walk (position, UID), the positions of messages not cached and at or
    /// below the highest UID synced, newest first, at most `limit`.
    static func uncached(_ page: [(seq: UInt32, uid: UInt32)], cached: Set<UInt32>, highestUID: UInt32,
                         limit: Int) -> [UInt32] {
        let missing = page.filter { $0.uid <= highestUID && !cached.contains($0.uid) }
            .sorted { $0.seq > $1.seq }
        return Array(missing.prefix(max(0, limit)).map(\.seq))
    }

    /// Positions grouped into runs (500, 499, 498 → 498...500) and split into chunks of at most
    /// `maxRanges` runs and `maxMessages` messages, so each FETCH command stays short and each
    /// reply modest.
    static func sequenceRanges(_ positions: [UInt32], maxRanges: Int = 100,
                               maxMessages: Int = 250) -> [[ClosedRange<UInt32>]] {
        var runs: [ClosedRange<UInt32>] = []
        for position in Set(positions).sorted() {
            if let last = runs.last, last.upperBound + 1 == position {
                runs[runs.count - 1] = last.lowerBound...position
            } else {
                runs.append(position...position)
            }
        }
        var chunks: [[ClosedRange<UInt32>]] = []
        var chunk: [ClosedRange<UInt32>] = []
        var inChunk = 0
        for var run in runs {
            while true {
                if chunk.count == maxRanges || inChunk == maxMessages {
                    chunks.append(chunk); chunk = []; inChunk = 0
                }
                let room = UInt32(maxMessages - inChunk)
                let take = min(UInt32(run.count), room)
                chunk.append(run.lowerBound...(run.lowerBound + take - 1))
                inChunk += Int(take)
                if take == UInt32(run.count) { break }
                run = (run.lowerBound + take)...run.upperBound
            }
        }
        if !chunk.isEmpty { chunks.append(chunk) }
        return chunks
    }

    /// Where a Load Older has got to.
    enum Progress: Equatable, Sendable {
        /// Asking the server which messages are older than the ones here.
        case finding
        /// Fetching their summaries.
        case downloading(done: Int, of: Int)
        /// Adding them to the list.
        case adding
    }

    /// What's happening, in words: "Downloading 250 of 1,000 older messages…".
    static func progressLabel(_ progress: Progress?) -> String {
        switch progress {
        case .downloading(let done, let total) where total > 0:
            return String(localized: "Downloading \(done.formatted()) of \(total) older messages…")
        case .adding: return String(localized: "Adding older messages to the list…")
        default: return String(localized: "Finding older messages on the server…")
        }
    }

    /// How much of it is done, 0…1, once that's known.
    static func fraction(_ progress: Progress?) -> Double? {
        switch progress {
        case .downloading(let done, let total) where total > 0: return Double(done) / Double(total)
        case .adding: return 1
        default: return nil
        }
    }

    /// The row's text: "o  Load 1,000 older messages  (12,345 on the server)".
    static func rowLabel(older: Int, isLoading: Bool) -> String {
        if isLoading { return String(localized: "Loading older messages…") }
        let next = min(older, batchSize)
        return older > next ? String(localized: "o  Load \(next) older messages  (\(older.formatted()) on the server)")
            : String(localized: "o  Load \(next) older messages")
    }

    /// The status line after loading.
    static func doneStatus(added: Int, remaining: Int, folder: String) -> String {
        switch (added, remaining) {
        case (0, 0): return String(localized: "No older messages to load; that\u{2019}s everything in \(folder).")
        case (0, _): return String(localized: "No older messages to load; \(remaining.formatted()) more on the server.")
        case (_, 0): return String(localized: "Loaded \(added) older messages; that\u{2019}s everything in \(folder).")
        default: return String(localized: "Loaded \(added) older messages; \(remaining.formatted()) more on the server.")
        }
    }

}

/// What Load Older found.
nonisolated enum LoadOlderResult: Sendable {
    /// `lowest`: the position to carry on below (`loadOlder`'s `below`); 0 at the bottom.
    case loaded(added: Int, remaining: Int, lowest: Int)
    /// The folder's UIDVALIDITY changed on the server: it needs syncing from scratch.
    case folderChanged
    /// The folder hasn't been synced yet, so there's nothing to be older than.
    case notSynced
}

extension ContentView {
    /// Older mail can be loaded here now (a single folder, not search results or All Inboxes).
    var canLoadOlder: Bool {
        !isAllInboxes && !isSearching && !isLoadingOlder && (olderOnServer ?? 0) > 0
    }

    /// Whether the list ends with the Load Older row.
    var showsLoadOlderRow: Bool {
        !isAllInboxes && !isSearching && (isLoadingOlder || (olderOnServer ?? 0) > 0)
    }

    /// The last row of the list. While loading: a spinner, what's happening, and a bar once
    /// the number of messages is known.
    var loadOlderRow: some View {
        let older = olderOnServer ?? 0
        return Button {
            Task { await loadOlder() }
        } label: {
            Group {
                if isLoadingOlder {
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(OlderMail.progressLabel(olderProgress))
                        }
                        if let fraction = OlderMail.fraction(olderProgress) {
                            ProgressView(value: fraction).frame(maxWidth: 320)
                        }
                    }
                    .padding(.vertical, 16)
                } else {
                    Text(OlderMail.rowLabel(older: older, isLoading: false))
                        .padding(.vertical, 8)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(Brand.mono(size: ListText.size))
        .foregroundStyle(isLoadingOlder ? Color.secondary : Brand.amberInk)
        .disabled(isLoadingOlder || isBusy)
        .help("Fetch the next \(min(older, OlderMail.batchSize).formatted()) older messages in this folder from the server (o)")
        .accessibilityLabel(isLoadingOlder ? String(localized: "Loading older messages")
                            : String(localized: "Load \(min(older, OlderMail.batchSize)) older messages, \(older.formatted()) on the server"))
        // Scrolled into view: load by itself, if that's the setting (not while a sheet is up).
        .onAppear {
            if loadsOlderOnScroll, canLoadOlder, !isBusy { Task { await loadOlder() } }
        }
    }

    /// Floats over the bottom of the list while Load Older runs, so it shows wherever the list
    /// is scrolled to (`o` from the top, say).
    var loadingOlderBanner: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(OlderMail.progressLabel(olderProgress))
                .font(Brand.mono(.callout))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color(nsColor: .separatorColor)))
        .shadow(radius: 3, y: 1)
        .padding(.bottom, 12)
        .transition(.opacity)
        .accessibilityElement(children: .combine)
    }

    /// Fetches the next batch of older messages in the folder on screen and adds them to the
    /// list. The cursor, selection, and open message stay where they are.
    func loadOlder() async {
        guard canLoadOlder else { return }
        let folder = currentFolder
        let account = accountID
        isLoadingOlder = true
        olderProgress = .finding
        defer {
            isLoadingOlder = false
            olderProgress = nil
        }
        status = String(localized: "\(folderSummary)  ·  loading older messages…")
        do {
            let started = ContinuousClock.now
            let result = try await MailClient.loadOlder(folder, account: account) { progress in
                Task { @MainActor in
                    if isLoadingOlder { olderProgress = progress }
                }
            }
            print("Loading older messages in \(folder.displayName) took \(ContinuousClock.now - started)")
            guard isShowing(folder, of: account) else { return }
            switch result {
            case .loaded(let added, let remaining, _):
                showCached(folder)
                status = "\(folderSummary)  ·  " + OlderMail.doneStatus(added: added, remaining: remaining,
                                                                        folder: folder.displayName)
            case .folderChanged, .notSynced:
                status = String(localized: "\(folder.displayName) changed on the server; getting it again…")
                await refresh()
            }
        } catch {
            guard isShowing(folder, of: account) else { return }
            postNotice(String(localized: "Couldn't load older messages. \(friendlyDescription(of: error))"), account: account)
        }
    }
}
