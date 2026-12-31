import SwiftUI

/// Downloading older messages' text in the background, so search finds words in them (only the
/// newest 50 per folder are downloaded otherwise, plus whatever you open). After each refresh,
/// for each account it walks the folder on screen, then the inbox, Sent, and Archive, newest
/// first, a batch of 10 at a time (each its own job on the account's connection, so a message
/// you open waits for one batch at most), with a pause between batches. Messages over 1 MB
/// (big attachments) are left for when they're opened. Closed times in office hours stop it.
///
/// Settings ▸ General ▸ Search: the last year (the default), everything, or off. The text is
/// kept in the account's cache (not backed up; the cache's folder is excluded).
enum BackgroundText {
    static let settingKey = "backgroundText"
    static let off = "off"
    static let lastYear = "year"
    static let everything = "all"

    /// Messages bigger than this wait until they're opened.
    static let sizeLimit = 1_000_000
    static let batchSize = 10
    static let pause = Duration.seconds(1)

    static var setting: String {
        UserDefaults.standard.string(forKey: settingKey) ?? lastYear
    }

    /// The oldest date downloaded for, or nil for everything.
    static func since(_ setting: String, now: Date = .now) -> Date? {
        setting == everything ? nil : Calendar.current.date(byAdding: .year, value: -1, to: now)
    }

    /// The folders to walk, in order, without repeats: the one on screen, then the inbox, Sent,
    /// and Archive (where the server has said which they are).
    static func folders(first: Folder, account: AccountSettings) -> [Folder] {
        var list = [first, .inbox]
        if account.isTestServer || account.specialFolder(.sent) != nil { list.append(account.sentFolder) }
        if let archive = account.specialFolder(.archive) { list.append(archive) }
        var seen: Set<[UInt8]> = []
        return list.filter { seen.insert($0.id).inserted }
    }

    /// One walk per account at a time.
    @MainActor private static var running: [UUID: Task<Void, Never>] = [:]

    /// Starts a walk for the account unless one is going (or it's off).
    @MainActor
    static func start(_ account: AccountSettings, first folder: Folder) {
        guard setting != off, running[account.id] == nil else { return }
        let id = account.id
        running[id] = Task {
            await walk(account, first: folder)
            running[id] = nil
        }
    }

    /// Stops every walk (the setting was turned off).
    @MainActor
    static func stopAll() {
        for task in running.values { task.cancel() }
        running = [:]
    }

    @MainActor
    private static func walk(_ account: AccountSettings, first: Folder) async {
        let store = MailStore.forAccount(account.id)
        for folder in folders(first: first, account: account) {
            var previous: [UInt32] = []
            while !Task.isCancelled {
                let choice = setting
                guard choice != off, OfficeHours.mayFetch(folder, account: account) else { return }
                let uids = store.uidsMissingBodies(in: folder, since: since(choice), limit: batchSize, maxSize: sizeLimit)
                // Nothing left here, or the server didn't give these (gone, or empty): next folder.
                if uids.isEmpty || uids == previous { break }
                previous = uids
                do {
                    try await MailClient.downloadBodies(uids, in: folder, account: account.id, batchSize: batchSize)
                } catch {
                    return   // offline or refused: the next refresh tries again
                }
                MailSpotlight.update(account.id)   // their text, for Spotlight too
                try? await Task.sleep(for: pause)
            }
        }
    }
}
