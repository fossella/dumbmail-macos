import Foundation
import StoreKit
import SwiftUI

extension Notification.Name {
    /// The trial's state may have changed: a purchase or restore went through, or a refund
    /// took one back.
    static let trialDidChange = Notification.Name("trialDidChange")
}

/// The free trial, and the purchase that ends it (Mac App Store, StoreKit 2).
///
/// dumbmail is a free download with one in-app purchase, a non-consumable (`productID`). For
/// the first 14 days everything works. After that, until it's bought, **new mail isn't
/// downloaded**: sync stops at the newest message each folder already had (`MailClient.sync`),
/// and searching the server, a sender's refresh, and Move Now leave out what arrived after the
/// trial ended. Everything else carries on: reading, searching, writing and sending, triage,
/// flags and deletions kept in step with the server, Load Older. Buying picks up where sync
/// stopped, so nothing is missed.
///
/// The trial starts at the first launch, kept in the Keychain (which outlives deleting the app).
///
/// Debug builds count as bought, so day-to-day builds keep working. To try the other states:
/// `defaults write app.dumbmail trial.simulate -string over` (or `trying`), and relaunch;
/// `defaults delete app.dumbmail trial.simulate` goes back. A purchase still counts, so
/// buying through Xcode's StoreKit testing ends it. Release builds ignore it.
nonisolated enum Trial {
    /// The switch: false turns the trial off, and every copy downloads mail as it always has.
    static let isEnabled = true
    static let length: TimeInterval = 14 * 24 * 60 * 60
    /// The in-app purchase in App Store Connect: non-consumable, Family Sharing on.
    static let productID = "app.dumbmail.full"

    enum State: Equatable, Sendable {
        case paid
        /// Still trying it out, until `ends`.
        case trying(ends: Date)
        case over(since: Date)
    }

    static func state(now: Date = .now) -> State {
        guard isEnabled else { return .paid }
        if isPaid { return .paid }
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "trial.simulate") {
        case "over": return .over(since: now.addingTimeInterval(-60))
        case "trying": return .trying(ends: now.addingTimeInterval(3 * 24 * 60 * 60))
        default: return .paid
        }
        #else
        let ends = started.addingTimeInterval(length)
        return now < ends ? .trying(ends: ends) : .over(since: ends)
        #endif
    }

    /// False once the trial is over and it hasn't been bought.
    static var mayDownloadNewMail: Bool {
        if case .over = state() { return false }
        return true
    }

    /// Whether a message that arrived at `date` may be added to the cache by anything other
    /// than sync (searching the server, a sender's refresh, Move Now): always, unless the trial
    /// is over and it arrived after that.
    static func mayKeep(arrivedAt date: Date?) -> Bool {
        guard case .over(let since) = state(), let date else { return true }
        return date < since
    }

    // MARK: - What's known

    private static let lock = NSLock()
    /// Last known from StoreKit, kept so a bought copy downloads mail from the moment it opens,
    /// before StoreKit answers again.
    nonisolated(unsafe) private static var paid = UserDefaults.standard.bool(forKey: paidKey)
    nonisolated(unsafe) private static var startDate: Date?
    private static let paidKey = "trial.paid"
    private static let startKey = "dumbmail.trialStarted"

    private static var isPaid: Bool {
        lock.lock()
        defer { lock.unlock() }
        return paid
    }

    /// When the trial began: noted in the Keychain the first time it's asked.
    static var started: Date {
        lock.lock()
        defer { lock.unlock() }
        if let startDate { return startDate }
        let date: Date
        if let saved = Keychain.password(for: startKey), let seconds = TimeInterval(saved) {
            date = Date(timeIntervalSince1970: seconds)
        } else {
            date = .now
            Keychain.setPassword(String(date.timeIntervalSince1970), for: startKey)
        }
        startDate = date
        return date
    }

    private static func setPaid(_ isPaid: Bool) {
        lock.lock()
        let changed = paid != isPaid
        paid = isPaid
        lock.unlock()
        UserDefaults.standard.set(isPaid, forKey: paidKey)
        if changed {
            Task { @MainActor in NotificationCenter.default.post(name: .trialDidChange, object: nil) }
        }
    }

    // MARK: - StoreKit

    @MainActor private static var listener: Task<Void, Never>?

    /// At launch: starts the clock (the first time), asks StoreKit whether it's been bought, and
    /// listens for purchases made elsewhere (another Mac, Family Sharing, Ask to Buy) and refunds.
    @MainActor static func start() {
        guard isEnabled, listener == nil else { return }
        _ = started
        listener = Task.detached(priority: .utility) {
            await refresh()
            for await update in Transaction.updates {
                if case .verified(let transaction) = update { await transaction.finish() }
                await refresh()
            }
        }
    }

    /// Asks StoreKit (from what's on this Mac; no network needed) whether it's been bought.
    static func refresh() async {
        var owned = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.productID == productID,
               transaction.revocationDate == nil {
                owned = true
            }
        }
        setPaid(owned)
    }

    /// The purchase, as the App Store describes it (its price in the buyer's currency).
    static func product() async throws -> Product? {
        try await Product.products(for: [productID]).first
    }

    enum Outcome { case bought, cancelled, pending }

    /// Buys it, with the App Store's own sheet. Pending: waiting on Ask to Buy, or a payment
    /// that needs approving; `Transaction.updates` hears when it goes through.
    @MainActor static func buy(using purchase: PurchaseAction) async throws -> Outcome {
        guard let product = try await product() else { throw TrialError.notInStore }
        switch try await purchase(product) {
        case .success(let result):
            guard case .verified(let transaction) = result else { throw TrialError.unverified }
            await transaction.finish()
            await refresh()
            return .bought
        case .pending: return .pending
        case .userCancelled: return .cancelled
        @unknown default: return .cancelled
        }
    }

    /// Restore Purchase: asks the App Store for this Apple Account's purchases again (it may
    /// ask to sign in). Returns whether it's bought now.
    static func restore() async throws -> Bool {
        try await AppStore.sync()
        await refresh()
        return isPaid
    }

    // MARK: - Words

    /// "3 days left", "Last day".
    static func daysLeft(until ends: Date, now: Date = .now) -> String {
        let days = Int((ends.timeIntervalSince(now) / (24 * 60 * 60)).rounded(.up))
        return days <= 1 ? String(localized: "Last day of your free trial")
                         : String(localized: "\(days) days left in your free trial")
    }
}

enum TrialError: Error, CustomStringConvertible {
    /// The App Store didn't offer the purchase (offline, or not set up in App Store Connect).
    case notInStore
    /// StoreKit couldn't vouch for the purchase.
    case unverified

    var description: String {
        switch self {
        case .notInStore: return String(localized: "The App Store didn\u{2019}t answer. Check that you\u{2019}re online, and try again.")
        case .unverified: return String(localized: "The App Store couldn\u{2019}t confirm the purchase. Try Restore Purchase.")
        }
    }
}

// MARK: - The location bar's line

/// Under the location bar: the last three days of the trial, quietly; once it's over, in amber,
/// with a way to buy. Nothing once it's bought.
struct TrialLine: View {
    let state: Trial.State
    @Environment(\.purchase) private var purchase
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isBuying = false
    @State private var problem: String?

    /// Whether there's anything to say.
    static func shows(_ state: Trial.State, now: Date = .now) -> Bool {
        switch state {
        case .paid: return false
        case .trying(let ends): return ends.timeIntervalSince(now) <= 3 * 24 * 60 * 60
        case .over: return true
        }
    }

    private var isOver: Bool { if case .over = state { true } else { false } }
    private var increased: Bool { contrast == .increased }
    private var color: Color { isOver ? Brand.amber : Brand.inkMuted }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isOver ? "pause.circle.fill" : "hourglass")
                .foregroundStyle(isOver ? Brand.amberInk : Brand.inkMuted)
                .accessibilityHidden(true)
            Text(problem ?? text)
            Spacer(minLength: 8)
            Button(isBuying ? String(localized: "Buying\u{2026}") : String(localized: "Buy dumbmail\u{2026}")) { buy() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBuying)
                .help("Buy dumbmail from the App Store. Already bought it? Settings ▸ Purchase ▸ Restore Purchase.")
        }
        .font(Brand.mono(.callout))
        .lineLimit(2)
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(increased ? 0.3 : (isOver ? 0.18 : 0.06)))
        .overlay(alignment: .leading) {
            Rectangle().fill(color).frame(width: increased ? 6 : 4)
        }
    }

    private var text: String {
        switch state {
        case .paid: return ""
        case .trying(let ends): return Trial.daysLeft(until: ends) + "."
        case .over: return String(localized: "Your free trial is over, so new mail isn\u{2019}t being downloaded. Everything already here still works.")
        }
    }

    private func buy() {
        isBuying = true
        problem = nil
        Task {
            defer { isBuying = false }
            do {
                if try await Trial.buy(using: purchase) == .pending {
                    problem = String(localized: "Waiting for the purchase to be approved.")
                }
            } catch {
                problem = (error as? TrialError)?.description ?? friendlyDescription(of: error)
            }
        }
    }
}

// MARK: - Settings ▸ Purchase

struct PurchaseSettingsView: View {
    @State private var state = Trial.state()
    @State private var price: String?
    @State private var status = ""
    @State private var isWorking = false
    @Environment(\.purchase) private var purchase

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            RetroHeading(Text("dumbmail"))
            Text(summary)
                .fixedSize(horizontal: false, vertical: true)
            if state != .paid {
                Text("Buying it once unlocks it for good, on every Mac signed in to your Apple Account, and for your family with Family Sharing.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 16) {
                    RetroButton(verbatim: price.map { String(localized: "Buy dumbmail \u{2014} \($0)") } ?? String(localized: "Buy dumbmail"),
                                id: "purchase.buy") { buy() }
                    RetroButton("Restore Purchase", id: "purchase.restore") { restore() }
                }
                .disabled(isWorking)
            }
            if !status.isEmpty {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(28)
        .frame(width: 640, alignment: .topLeading)
        .task {
            await Trial.refresh()
            state = Trial.state()
            price = try? await Trial.product()?.displayPrice
        }
        .onReceive(NotificationCenter.default.publisher(for: .trialDidChange)) { _ in state = Trial.state() }
    }

    private var summary: String {
        switch state {
        case .paid:
            return String(localized: "Bought. Thank you!")
        case .trying(let ends):
            return String(localized: "\(Trial.daysLeft(until: ends)), until \(ends.formatted(date: .long, time: .shortened)). After that, new mail stops being downloaded until you buy it; everything already here keeps working.")
        case .over(let since):
            return String(localized: "Your free trial ended \(since.formatted(date: .long, time: .omitted)). New mail isn\u{2019}t being downloaded; everything already here still works. Buy it, and mail picks up where it left off.")
        }
    }

    private func buy() {
        isWorking = true
        status = ""
        Task {
            defer { isWorking = false }
            do {
                switch try await Trial.buy(using: purchase) {
                case .bought: status = ""
                case .pending: status = String(localized: "Waiting for the purchase to be approved.")
                case .cancelled: break
                }
            } catch {
                status = (error as? TrialError)?.description ?? friendlyDescription(of: error)
            }
            state = Trial.state()
        }
    }

    private func restore() {
        isWorking = true
        status = String(localized: "Asking the App Store\u{2026}")
        Task {
            defer { isWorking = false }
            do {
                status = try await Trial.restore() ? "" : String(localized: "This Apple Account hasn\u{2019}t bought dumbmail yet.")
            } catch {
                status = friendlyDescription(of: error)
            }
            state = Trial.state()
        }
    }
}

// MARK: - The window

extension ContentView {
    /// Every 30 seconds, and when a purchase goes through: the location bar's trial line kept
    /// current, and once it's bought, the mail held back since the trial ended, in every inbox.
    func trialTick() {
        let now = Trial.state()
        guard now != trialState else { return }
        let wasOver = if case .over = trialState { true } else { false }
        trialState = now
        guard wasOver, Trial.mayDownloadNewMail else { return }
        Task { await refresh() }
        guard !isAllInboxes else { return }   // (refresh did every account)
        for account in accounts where account.id != accountID {
            Task { await syncInboxInBackground(account.id) }
        }
    }
}
