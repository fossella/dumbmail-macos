import SwiftUI

/// Settings ▸ General ▸ Mail on This Mac, for one account: how far back its mail is kept, how
/// long downloads are kept, how much room it takes, and Clear Downloaded Messages and Compact
/// (MailStorage.swift).
struct MailStorageAccountSettings: View {
    let account: AccountSettings
    var width: CGFloat = 300

    @State private var mailMonths = MailStorage.defaultMailMonths
    @State private var downloadMonths = MailStorage.defaultDownloadMonths
    @State private var usage: MailStorage.Usage?
    @State private var working: String?
    @State private var isConfirmingClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Keep mail from the last")
                RetroPicker(selection: $mailMonths,
                            options: MailStorage.mailChoices.map { ($0, $0 == 0 ? String(localized: "Everything") : MailStorage.label(months: $0)) },
                            id: "storage.mail.\(account.id)")
                .help("Older mail stays on the server (searching the server finds it); only the inbox, Drafts, and flagged and snoozed mail are kept here whatever their age")
            }
            HStack(spacing: 6) {
                Text("Keep downloaded messages for")
                RetroPicker(selection: $downloadMonths,
                            options: MailStorage.downloadChoices.map { ($0, $0 == 0 ? String(localized: "Always") : MailStorage.label(months: $0)) },
                            id: "storage.downloads.\(account.id)")
                .help("Older messages are downloaded again when you open them; search still finds words in them")
            }
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: width + 120, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                RetroButton("Clear Downloaded Messages\u{2026}", id: "storage.clear.\(account.id)") { isConfirmingClear = true }
                    .disabled(working != nil || (usage?.downloaded ?? 0) == 0)
                    .help("Drop every downloaded message (not Drafts); they download again when opened")
                RetroButton("Compact", id: "storage.compact.\(account.id)") { compact() }
                    .disabled(working != nil || (usage?.free ?? 0) < 1_000_000)
                    .help("Give the free space inside the file back to the disk. The mail list waits a few seconds meanwhile.")
                if let working {
                    ProgressView().controlSize(.small)
                    Text(working).font(.callout).foregroundStyle(.secondary)
                }
            }
            .controlSize(.small)
        }
        .onAppear {
            mailMonths = MailStorage.keepMailMonths(for: account.id)
            downloadMonths = MailStorage.keepDownloadMonths(for: account.id)
            measure()
        }
        .onChange(of: mailMonths) { old, new in
            MailStorage.setKeepMailMonths(new, for: account.id)
            if shortens(old, new) { trimNow() }
        }
        .onChange(of: downloadMonths) { old, new in
            MailStorage.setKeepDownloadMonths(new, for: account.id)
            if shortens(old, new) { trimNow() }
        }
        .confirmationDialog(String(localized: "Clear \(account.label)\u{2019}s downloaded messages?"), isPresented: $isConfirmingClear) {
            Button("Clear Downloaded Messages", role: .destructive) { clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Messages are downloaded again when you open them, and the newest are fetched ahead again. Search still finds words in them. Drafts are kept.")
        }
    }

    private var explanation: String {
        var text = usage?.text ?? String(localized: "Measuring\u{2026}")
        if let usage, usage.isWorthCompacting { text += " " + String(localized: "Compact gives it back to the disk.") }
        return text
    }

    /// From a longer time (or everything) to a shorter one.
    private func shortens(_ old: Int, _ new: Int) -> Bool {
        new != 0 && (old == 0 || new < old)
    }

    private func measure() {
        let id = account.id
        Task {
            usage = await Task.detached(priority: .utility) { MailStore.forAccount(id).usage() }.value
        }
    }

    private func trimNow() {
        working = String(localized: "Removing old mail from this Mac\u{2026}")
        Task {
            _ = await MailStorage.trim(account)
            working = nil
            measure()
        }
    }

    private func clear() {
        working = String(localized: "Clearing downloaded messages\u{2026}")
        Task {
            _ = await MailStorage.clearDownloads(account)
            working = nil
            measure()
        }
    }

    private func compact() {
        working = String(localized: "Compacting\u{2026}")
        let id = account.id
        Task {
            await Task.detached(priority: .userInitiated) { MailStore.forAccount(id).compact() }.value
            working = nil
            measure()
        }
    }
}
