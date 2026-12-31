import SwiftUI

/// Settings ▸ Labs ▸ Keep mail on this Mac only: for each account, which mail moves to this
/// Mac (none, the inbox's, or every folder's), with what that means, and Move Now for what's
/// already on the server (LocalMail.swift).
struct LocalMailSettings: View {
    @State private var accounts = Accounts.all
    @State private var scopes: [UUID: LocalMail.Scope] = [:]
    @State private var localCounts: [UUID: Int] = [:]
    /// A scope chosen and waiting for "Turn On" (it deletes from the server from then on).
    @State private var pendingScope: (account: UUID, scope: LocalMail.Scope)?
    /// Move Now: counting, then the question, then the work.
    @State private var counting: UUID?
    @State private var pendingMove: (account: UUID, count: Int)?
    @State private var moving: UUID?
    @State private var progress: (done: Int, total: Int) = (0, 0)
    @State private var notes: [UUID: String] = [:]
    @State private var moveTask: Task<Void, Never>?
    @Environment(RetroFocus.self) private var focus: RetroFocus?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(accounts) { account in
                accountRow(account)
            }
            Text("Mail moved here is in each account\u{2019}s On This Mac mailboxes (Go to Folder, l), and in All Inboxes. It\u{2019}s never trimmed by Mail on This Mac, and Back Up Everything saves it. Other devices and webmail won\u{2019}t see it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 8)
        .onAppear(perform: load)
        .alert(turnOnTitle, isPresented: Binding(get: { pendingScope != nil }, set: { if !$0 { pendingScope = nil } })) {
            Button("Turn On", role: .destructive) {
                if let pending = pendingScope { apply(pending.scope, for: pending.account) }
                pendingScope = nil
            }
            Button("Cancel", role: .cancel) { pendingScope = nil }
        } message: {
            Text(turnOnMessage)
        }
        .alert(moveTitle, isPresented: Binding(get: { pendingMove != nil }, set: { if !$0 { pendingMove = nil } })) {
            Button("Move and Delete from Server", role: .destructive) {
                if let pending = pendingMove { moveNow(pending.account) }
                pendingMove = nil
            }
            Button("Cancel", role: .cancel) { pendingMove = nil }
        } message: {
            Text("Each message is downloaded and checked before it\u{2019}s deleted from the server; one that can\u{2019}t be downloaded whole stays there. This can take a while, and can be stopped. Afterwards the mail is only on this Mac: make a backup (File \u{25B8} Back Up Everything).")
        }
    }

    private func accountRow(_ account: AccountSettings) -> some View {
        let scope = scopes[account.id] ?? .off
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(account.label).fontWeight(.semibold)
                RetroPicker(selection: Binding(get: { scope }, set: { choose($0, for: account.id) }),
                            options: [(LocalMail.Scope.off, String(localized: "Off")),
                                      (.inbox, String(localized: "Inbox only")),
                                      (.everything, String(localized: "Every folder"))],
                            id: "localMail.scope.\(account.id)")
            }
            Text(explanation(scope))
                .font(.callout)
                .foregroundStyle(scope == .off ? Color.secondary : Brand.amberInk)
                .fixedSize(horizontal: false, vertical: true)
            if scope != .off {
                HStack(spacing: 8) {
                    if moving == account.id {
                        ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                            .frame(width: 160)
                        Text("\(progress.done.formatted()) of \(progress.total.formatted())")
                            .foregroundStyle(.secondary)
                        RetroButton("Stop", id: "localMail.stop.\(account.id)") { moveTask?.cancel() }
                    } else {
                        RetroButton(verbatim: counting == account.id ? String(localized: "Counting\u{2026}") : String(localized: "Move Now\u{2026}"),
                                    id: "localMail.move.\(account.id)") { count(account) }
                            .disabled(counting != nil || moving != nil)
                            .help("Move the mail already on the server too (asks first)")
                    }
                }
            }
            if let note = notes[account.id] {
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
            if let local = localCounts[account.id], local > 0 {
                Text(local == 1 ? String(localized: "1 message kept on this Mac only.")
                     : String(localized: "\(local.formatted()) messages kept on this Mac only."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func explanation(_ scope: LocalMail.Scope) -> String {
        switch scope {
        case .off:
            return String(localized: "Mail stays on the server, as usual.")
        case .inbox:
            return String(localized: "New mail arriving in the inbox is downloaded to On This Mac and deleted from the server, as POP3 did. Sent mail, Drafts, and other folders stay on the server.")
        case .everything:
            return String(localized: "New mail in every folder (Sent and Trash too, all but Drafts and the snooze folder) is downloaded to On This Mac and deleted from the server. The server ends up nearly empty; webmail and other devices see almost nothing.")
        }
    }

    // MARK: Turning on

    private var turnOnTitle: String {
        guard let pending = pendingScope else { return "" }
        let label = accounts.first { $0.id == pending.account }?.label ?? ""
        return pending.scope == .everything
            ? String(localized: "Move every folder\u{2019}s new mail in \(label) to this Mac?")
            : String(localized: "Move \(label)\u{2019}s new inbox mail to this Mac?")
    }

    private var turnOnMessage: String {
        String(localized: "From now on, new mail is downloaded and then deleted from the server. It\u{2019}s then only on this Mac: if this Mac is lost or its disk fails and there\u{2019}s no backup, it\u{2019}s gone, and other devices won\u{2019}t see it. Mail already on the server stays there until you choose Move Now.")
    }

    private func choose(_ scope: LocalMail.Scope, for account: UUID) {
        let current = scopes[account] ?? .off
        guard scope != current else { return }
        // Off, or narrower: nothing more leaves the server, so no question.
        if scope == .off || (current == .everything && scope == .inbox) {
            apply(scope, for: account)
        } else {
            pendingScope = (account, scope)
        }
    }

    private func apply(_ scope: LocalMail.Scope, for account: UUID) {
        LocalMail.setScope(scope, for: account)
        scopes[account] = scope
        notes[account] = nil
        focus?.confirm(scope == .off ? String(localized: "\u{2713} Saved: mail stays on the server.")
                                     : String(localized: "\u{2713} Saved: new mail will be kept on this Mac only."))
        NotificationCenter.default.post(name: .accountListDidChange, object: nil)   // On This Mac in the folder lists
    }

    // MARK: Move Now

    private var moveTitle: String {
        guard let pending = pendingMove else { return "" }
        let label = accounts.first { $0.id == pending.account }?.label ?? ""
        return pending.count == 1
            ? String(localized: "Move 1 message from \(label)\u{2019}s server to this Mac and delete it there?")
            : String(localized: "Move \(pending.count.formatted()) messages from \(label)\u{2019}s server to this Mac and delete them there?")
    }

    private func count(_ account: AccountSettings) {
        counting = account.id
        notes[account.id] = nil
        Task {
            defer { counting = nil }
            do {
                let total = try await LocalMail.countOnServer(account: account)
                if total == 0 {
                    notes[account.id] = String(localized: "Nothing on the server to move.")
                } else {
                    pendingMove = (account.id, total)
                }
            } catch {
                notes[account.id] = String(localized: "Couldn\u{2019}t reach the server. \(friendlyDescription(of: error))")
            }
        }
    }

    private func moveNow(_ id: UUID) {
        guard let account = accounts.first(where: { $0.id == id }) else { return }
        moving = id
        progress = (0, 0)
        moveTask = Task {
            defer {
                moving = nil
                moveTask = nil
                localCounts[id] = MailStore.forAccount(id).localMessageCount()
            }
            do {
                let moved = try await LocalMail.moveEverythingNow(account: account) { done, total in
                    Task { @MainActor in progress = (done, total) }
                }
                notes[id] = moved == 1 ? String(localized: "Moved 1 message to this Mac.") : String(localized: "Moved \(moved.formatted()) messages to this Mac.")
                focus?.confirm(String(localized: "\u{2713} \(notes[id] ?? "")"))
            } catch is CancellationError {
                notes[id] = String(localized: "Stopped. What was moved is on this Mac; the rest is still on the server.")
            } catch {
                notes[id] = String(localized: "Stopped: \(friendlyDescription(of: error)) What was moved is on this Mac; the rest is still on the server.")
            }
        }
    }

    private func load() {
        accounts = Accounts.all
        for account in accounts {
            scopes[account.id] = LocalMail.settings(for: account.id).scope
            localCounts[account.id] = MailStore.forAccount(account.id).localMessageCount()
        }
    }
}
