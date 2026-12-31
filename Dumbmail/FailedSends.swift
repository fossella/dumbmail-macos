import SwiftUI

/// Messages that didn't go out, kept until they do. A failed send doesn't reopen in Compose
/// (you may be in the middle of something else); instead a red bar stays at the top of the
/// window, whatever's on screen, with Try Again and Edit, until the message is sent (or its
/// draft is discarded in Compose). Kept as files beside the scheduled ones, so the bar is
/// still there after quitting (sealed when mail saved on this Mac is encrypted,
/// CacheEncryption.swift).
@MainActor
@Observable
final class FailedSends {
    static let shared = FailedSends()

    struct Failure: Codable, Identifiable {
        /// The whole message, as for Send Later, so it can be sent again without Drafts.
        var message: SendLater.Scheduled
        /// Why it didn't go, as last tried.
        var reason: String
        var failedAt: Date
        var id: String { message.key }
    }

    private(set) var failures: [Failure] = []
    /// Being tried again now (Try Again is off meanwhile).
    private(set) var retrying: Set<String> = []

    private init() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder(), includingPropertiesForKeys: nil)) ?? []
        failures = files
            .filter { $0.pathExtension == "json" }
            .compactMap { CacheEncryption.read($0).flatMap { try? JSONDecoder().decode(Failure.self, from: $0) } }
            .sorted { $0.failedAt < $1.failedAt }
    }

    /// A send failed: on the list (or its reason updated, if it was already).
    func add(_ draft: Draft, reason: String) {
        let failure = Failure(message: SendLater.Scheduled(draft: draft, sendAt: .now, waitsForCheck: false),
                              reason: reason, failedAt: .now)
        if let index = failures.firstIndex(where: { $0.id == failure.id }) {
            failures[index] = failure
        } else {
            failures.append(failure)
        }
        try? CacheEncryption.write(JSONEncoder().encode(failure), to: Self.fileURL(failure.id))
    }

    /// The message went out (or its draft was discarded): off the list.
    func remove(_ draft: Draft) {
        guard let messageID = draft.messageID else { return }
        let key = SendLater.key(messageID)
        guard failures.contains(where: { $0.id == key }) else { return }
        failures.removeAll { $0.id == key }
        try? FileManager.default.removeItem(at: Self.fileURL(key))
    }

    func setRetrying(_ key: String, _ isOn: Bool) {
        if isOn { retrying.insert(key) } else { retrying.remove(key) }
    }

    // MARK: - Files

    nonisolated static func folder() -> URL {
        let folder = MailStore.supportFolder().appendingPathComponent("Failed Sends", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    nonisolated private static func fileURL(_ key: String) -> URL {
        let name = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? UUID().uuidString
        return folder().appendingPathComponent(String(name.prefix(200)) + ".json")
    }
}

/// The red bar at the top of the window: one line per message that didn't go out. It can't be
/// dismissed; it goes once the message is sent.
struct FailedSendsBar: View {
    let failures: [FailedSends.Failure]
    let retrying: Set<String>
    /// Edit is off while another message is being written (one at a time in Compose).
    let canEdit: Bool
    let onRetry: (FailedSends.Failure) -> Void
    let onEdit: (FailedSends.Failure) -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 0) {
            ForEach(failures) { failure in
                line(failure)
                Brand.rule.frame(height: 1)
            }
        }
        .background(Brand.paper)
    }

    private func line(_ failure: FailedSends.Failure) -> some View {
        let increased = contrast == .increased
        let isRetrying = retrying.contains(failure.id)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundStyle(Brand.danger)
                .accessibilityHidden(true)
            Text("Not sent: \u{201C}\(failure.message.shownSubject)\u{201D}").font(Brand.mono(.callout, weight: .semibold))
                + Text("  \(failure.reason)")
            Spacer(minLength: 8)
            Button(isRetrying ? "Sending…" : "Try Again") { onRetry(failure) }
                .disabled(isRetrying)
                .help("Send it again as it is")
            Button("Edit") { onEdit(failure) }
                .disabled(isRetrying || !canEdit)
                .help(canEdit ? "Open it in Compose to change it, then send it" : "Finish the message you're writing first")
        }
        .font(Brand.mono(.callout))
        .lineLimit(2)
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.danger.opacity(increased ? 0.25 : 0.12))
        .overlay(alignment: .leading) {
            Rectangle().fill(Brand.danger).frame(width: increased ? 6 : 4)
        }
        .accessibilityElement(children: .contain)
    }
}

extension ContentView {
    /// A send that didn't go: kept, with the bar at the top, until it does. The status line says
    /// so too, and VoiceOver reads it out.
    func sendFailed(_ message: Draft, reason: String) {
        FailedSends.shared.add(message, reason: reason)
        let subject = message.subject.isEmpty ? String(localized: "(no subject)") : message.subject
        status = String(localized: "\u{201C}\(subject)\u{201D} wasn't sent. \(reason)")
        AccessibilityNotification.Announcement(status).post()
    }

    /// Try Again: still on the Send Later schedule (retrying by itself), it goes now that way;
    /// otherwise it's sent as it is.
    func retryFailedSend(_ failure: FailedSends.Failure) {
        let failed = FailedSends.shared
        guard !failed.retrying.contains(failure.id) else { return }
        if let scheduled = SendLater.find(failure.message.key) {
            sendScheduledNow(scheduled)
            return
        }
        failed.setRetrying(failure.id, true)
        Task {
            await deliver(failure.message.draft)
            failed.setRetrying(failure.id, false)
        }
    }

    /// Edit: into Compose, off any schedule; the bar stays until it's sent.
    func editFailedSend(_ failure: FailedSends.Failure) {
        SendLater.remove(failure.message.key)
        draft = failure.message.draft
    }

    @ViewBuilder
    var failedSendsBar: some View {
        let failed = FailedSends.shared
        if !failed.failures.isEmpty {
            FailedSendsBar(failures: failed.failures, retrying: failed.retrying, canEdit: !isComposing,
                           onRetry: { retryFailedSend($0) }, onEdit: { editFailedSend($0) })
        }
    }
}
