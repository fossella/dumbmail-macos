import Observation
import SwiftUI

/// What each account's connection (MailSession.swift) is doing now and what's waiting its turn,
/// for Window ▸ Connections: so "checking for new mail…" can be seen to be connecting, waiting
/// behind a download, or slow to answer.
nonisolated enum Connections {
    /// What a connection is doing now.
    enum Doing: Sendable, Equatable {
        case connecting(host: String)
        case loggingIn(host: String)
        /// IDLE on a folder: the server says when something arrives.
        case watching(folder: String)
        /// No IDLE on this server: checking a folder every couple of minutes.
        case polling(folder: String)
        case working(String)
        /// The connection failed; another try at `retry`.
        case offline(reason: String, retry: Date)
    }

    static func now(_ account: UUID, _ doing: Doing) {
        let since = Date.now
        onMain { $0.set(doing, since: since, for: account) }
    }

    /// What's queued behind the job running now, first first.
    static func waiting(_ account: UUID, _ labels: [String]) {
        onMain { $0.waiting[account] = labels }
    }

    /// The account was removed: its connection is gone.
    static func forget(_ account: UUID) {
        onMain { activity in
            activity.states[account] = nil
            activity.waiting[account] = nil
        }
    }

    /// "0.4 s", "12 s", "3 min".
    static func describe(_ duration: Duration) -> String {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        if seconds < 10 { return String(localized: "\(seconds.formatted(.number.precision(.fractionLength(1)))) s") }
        if seconds < 120 { return String(localized: "\(Int(seconds.rounded())) s") }
        return String(localized: "\(Int((seconds / 60).rounded())) min")
    }

    /// In order: the main queue runs these first in, first out, which Tasks don't promise.
    private static func onMain(_ change: @escaping @MainActor (ConnectionActivity) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { change(ConnectionActivity.shared) }
        }
    }
}

/// The window's model: what Connections hears, kept on the main actor.
@MainActor
@Observable
final class ConnectionActivity {
    static let shared = ConnectionActivity()

    fileprivate(set) var states: [UUID: (doing: Connections.Doing, since: Date)] = [:]
    fileprivate(set) var waiting: [UUID: [String]] = [:]

    fileprivate func set(_ doing: Connections.Doing, since: Date, for account: UUID) {
        // The same again (IDLE renewed) keeps its first "since".
        if states[account]?.doing == doing { return }
        states[account] = (doing, since)
    }
}

/// Window ▸ Connections: every account's connection, what it's doing now and what's waiting.
struct ConnectionsWindow: View {
    static let id = "connections"

    @State private var activity = ConnectionActivity.shared
    @State private var accounts = Accounts.all

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Brand.Space.s4) {
                ForEach(accounts) { account in
                    summary(of: account)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Brand.Space.s4)
        }
        .font(Brand.mono(.body))
        .frame(minWidth: 520, minHeight: 200)
        // A new account connects, a removed one doesn't: either way the list may have changed.
        .onAppear { accounts = Accounts.all }
        .onReceive(NotificationCenter.default.publisher(for: .connectionStatusDidChange)) { _ in accounts = Accounts.all }
    }

    // MARK: - Now

    private func summary(of account: AccountSettings) -> some View {
        let state = activity.states[account.id]
        let waiting = activity.waiting[account.id] ?? []
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor(state?.doing))
                    .frame(width: 7, height: 7)
                Text(account.label)
                    .fontWeight(.semibold)
                Text(account.imapHost)
                    .foregroundStyle(.secondary)
            }
            // Ticks each second, for "12 s so far" and "in 30 s".
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(state.map { describe($0.doing, since: $0.since, now: context.date) } ?? String(localized: "Not connected yet"))
            }
            .padding(.leading, 13)
            if !waiting.isEmpty {
                Text("Waiting their turn:")
                    .foregroundStyle(.secondary)
                    .padding(.leading, 13)
                ForEach(Array(waiting.prefix(5).enumerated()), id: \.offset) { _, what in
                    Text("\u{2022} \(what)")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.leading, 26)
                }
                if waiting.count > 5 {
                    Text("and \(waiting.count - 5) more")
                        .foregroundStyle(.secondary)
                        .padding(.leading, 26)
                }
            }
        }
        .font(Brand.mono(.callout))
    }

    private func dotColor(_ doing: Connections.Doing?) -> Color {
        switch doing {
        case .watching, .polling: Brand.success
        case .working, .connecting, .loggingIn: Brand.amber
        case .offline: Brand.danger
        case nil: Color.secondary
        }
    }

    private func describe(_ doing: Connections.Doing, since: Date, now: Date) -> String {
        let elapsed = Connections.describe(.seconds(max(0, now.timeIntervalSince(since))))
        switch doing {
        case .connecting(let host):
            return String(localized: "Connecting to \(host)\u{2026} (\(elapsed))")
        case .loggingIn(let host):
            return String(localized: "Logging in to \(host)\u{2026} (\(elapsed))")
        case .watching(let folder):
            return String(localized: "Connected, waiting for news of \(folder) from the server (since \(since.formatted(date: .omitted, time: .shortened)))")
        case .polling(let folder):
            return String(localized: "Connected; the server can\u{2019}t announce new mail, so \(folder) is checked every 2 minutes")
        case .working(let what):
            return String(localized: "\(what) (\(elapsed) so far)")
        case .offline(let reason, let retry):
            let wait = Connections.describe(.seconds(max(0, retry.timeIntervalSince(now))))
            return retry > now
                ? String(localized: "Offline: \(reason) Trying again in \(wait).")
                : String(localized: "Offline: \(reason) Trying again now.")
        }
    }
}
