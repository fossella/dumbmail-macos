import Combine
import Foundation

/// The Cleaner's Look Through All of Them (Pass 12, step 2): Load Older, batch after batch,
/// until every message in the inbox and archive is on this Mac (summaries only, never the
/// messages themselves), so the Cleaner sees all your old mail, not just the newest thousand.
/// It belongs to the app, not the window: closing the Cleaner leaves it running, and opening it
/// again shows how far it's got. Each batch is one job on the account's connection, so sync
/// carries on between batches.
@MainActor
final class CleanerSweep: ObservableObject {
    static let shared = CleanerSweep()

    /// A folder to go through.
    struct Target: Sendable {
        let account: UUID
        let folder: Folder
        /// "All Mail", or "Work All Mail" with more than one account.
        let label: String
    }

    /// How many summaries each batch fetches (more than the window's Load Older: fewer
    /// round trips, and the walk down the folder carries on where the last batch stopped).
    static let batchSize = 2_000
    /// The Cleaner sorts again at most this often while the sweep runs (each sort reads
    /// everything here), and once at the end.
    static let sortInterval: Duration = .seconds(10)
    /// The last speed measured (summaries a second), for an estimate before starting.
    static let rateKey = "cleanerSweepRate"

    @Published private(set) var isRunning = false
    @Published private(set) var isStopping = false
    /// "Looking through All Mail: 12,000 of 121,544 older messages…", or how it ended.
    @Published private(set) var text = ""
    /// How much of the current folder is done, 0…1, once known.
    @Published private(set) var fraction: Double?
    /// Goes up whenever there's enough new mail here to sort again.
    @Published private(set) var generation = 0

    private var task: Task<Void, Never>?

    func start(_ targets: [Target]) {
        guard !isRunning, !targets.isEmpty else { return }
        isRunning = true
        isStopping = false
        text = String(localized: "Asking the server about older messages\u{2026}")
        fraction = nil
        task = Task { await run(targets) }
    }

    /// Stops once the batch in hand is in. (The batch isn't cancelled part-way: it's a job on
    /// the account's connection, and leaving a command half-read would cost the connection.)
    func stop() {
        guard isRunning else { return }
        isStopping = true
        text = String(localized: "Stopping after this batch\u{2026}")
    }

    // MARK: Time left

    /// When this run started, and how many summaries it's fetched (counting the batch in hand)
    /// out of how many in all its folders.
    private var started = ContinuousClock.now
    private var fetched = 0
    private var allToFetch = 0
    private var doneInEarlierFolders = 0

    /// Summaries a second so far this run, once there's enough to go on; before that, the
    /// last run's.
    private var rate: Double? {
        let seconds = (ContinuousClock.now - started) / .seconds(1)
        if fetched >= 500, seconds >= 10 { return Double(fetched) / seconds }
        let saved = UserDefaults.standard.double(forKey: Self.rateKey)
        return saved > 0 ? saved : nil
    }

    /// "About 25 minutes" for `count` summaries at the last speed measured, or nil if it's
    /// never run.
    static func estimate(_ count: Int) -> String? {
        let saved = UserDefaults.standard.double(forKey: rateKey)
        guard saved > 0 else { return nil }
        return duration(Double(count) / saved)
    }

    /// "under a minute", "about 4 minutes", "about 25 minutes", "about 1½ hours".
    static func duration(_ seconds: Double) -> String {
        let minutes = seconds / 60
        if minutes < 1 { return String(localized: "under a minute") }
        if minutes < 10 { return String(localized: "about \(Int(minutes.rounded())) minutes") }
        if minutes < 75 { return String(localized: "about \(Int((minutes / 5).rounded()) * 5) minutes") }
        let halves = Int((minutes / 30).rounded())
        let hours = halves / 2
        if halves % 2 == 1 { return String(localized: "about \(hours)\u{00BD} hours") }
        return String(localized: "about \(hours) hours")
    }

    private func run(_ targets: [Target]) async {
        var lastSort = ContinuousClock.now
        var added = 0
        var problems: [String] = []
        let totals = targets.map { MailStore.forAccount($0.account).olderOnServer(in: $0.folder, beyondKept: true) ?? 0 }
        started = .now
        fetched = 0
        doneInEarlierFolders = 0
        allToFetch = totals.reduce(0, +)
        for (target, total) in zip(targets, totals) {
            guard total > 0 else { continue }
            var done = 0
            var below: Int?
            while !isStopping {
                show(target, done: done, of: total)
                let doneBefore = done
                do {
                    let result = try await MailClient.loadOlder(target.folder, account: target.account,
                                                                limit: Self.batchSize, below: below,
                                                                beyondKept: true) { progress in
                        guard case .downloading(let batchDone, _) = progress else { return }
                        Task { @MainActor in
                            if self.isRunning, !self.isStopping { self.show(target, done: doneBefore + batchDone, of: total) }
                        }
                    }
                    guard case .loaded(let new, let remaining, let lowest) = result else {
                        // Changed on the server since it was synced: opening it starts it over.
                        problems.append(String(localized: "\(target.label) changed on the server; open it, then try again"))
                        break
                    }
                    done += new
                    added += new
                    fetched = doneInEarlierFolders + done
                    if let rate, added >= 500 { UserDefaults.standard.set(rate, forKey: Self.rateKey) }
                    if ContinuousClock.now - lastSort >= Self.sortInterval {
                        generation += 1
                        lastSort = .now
                    }
                    if lowest == 0 || remaining == 0 { break }
                    below = lowest
                } catch {
                    problems.append(String(localized: "Couldn\u{2019}t finish \(target.label). \(friendlyDescription(of: error))"))
                    break
                }
            }
            // Whatever wasn't there after all (deleted meanwhile) is out of the reckoning.
            allToFetch -= max(0, total - done)
            doneInEarlierFolders += done
            NotificationCenter.default.post(name: .cachedMailDidChange, object: nil,
                                            userInfo: ["account": target.account, "folder": target.folder.id])
            if isStopping { break }
        }
        let stopped = isStopping
        isRunning = false
        isStopping = false
        fraction = nil
        generation += 1
        let summary: String
        switch (added, stopped) {
        case (0, false): summary = String(localized: "No older messages were added.")
        case (0, true): summary = String(localized: "No older messages were added; stopped. Look Through All of Them carries on from there.")
        case (_, false): summary = String(localized: "Added \(added) older messages.")
        case (_, true): summary = String(localized: "Added \(added) older messages; stopped. Look Through All of Them carries on from there.")
        }
        text = ([summary] + problems).joined(separator: " ")
        task = nil
    }

    private func show(_ target: Target, done: Int, of total: Int) {
        fetched = doneInEarlierFolders + done
        var timeLeft = String(localized: "Working out how long it\u{2019}ll take\u{2026}")
        if let rate, rate > 0 {
            let left = Self.duration(Double(max(0, allToFetch - fetched)) / rate)
            timeLeft = String(localized: "\(left) left.", comment: "How long the rest takes, like “About 5 minutes left.”")
            timeLeft = timeLeft.prefix(1).uppercased() + timeLeft.dropFirst()
        }
        text = String(localized: "Looking through \(target.label): \(min(done, total).formatted()) of \(total) older messages\u{2026}") + " " + timeLeft
        fraction = total > 0 ? min(1, Double(done) / Double(total)) : nil
    }


}
