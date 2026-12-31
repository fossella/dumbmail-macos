import SwiftUI
import AppKit
import UniformTypeIdentifiers
import IMAPCommands
import NIOIMAP
import NIOCore

/// Export (Mailbox ▸ Export Folder…, Message ▸ Export Messages…): mail out as standard files,
/// so it's yours whatever happens to this app. One mbox file (the mboxrd kind Apple Mail,
/// Thunderbird, and mutt all import), or a folder of .eml files (one message each, exactly as
/// the server has it).
///
/// A folder's export can take everything on the server, not just what's on this Mac: it walks
/// the folder on a connection of its own (so syncing carries on meanwhile), read-only (EXAMINE:
/// nothing gets marked read), and downloads what isn't here without adding it to the cache.
nonisolated enum MailExport {
    enum Format: String, CaseIterable, Identifiable, Sendable {
        case mbox, eml
        var id: String { rawValue }
        var title: String { self == .mbox ? String(localized: "One mbox file") : String(localized: "A folder of .eml files") }
    }

    struct Job: Sendable {
        let account: UUID
        let folder: Folder
        /// Specific messages (Export Messages…); nil for the whole folder.
        let uids: [UInt32]?
        /// The whole folder as it is on the server (else only what's on this Mac).
        let everything: Bool
        let format: Format
        /// The mbox file, or the folder to put .eml files in.
        let destination: URL
    }

    struct Outcome: Sendable {
        var exported = 0
        /// Messages the server wouldn't give (deleted meanwhile, say).
        var skipped = 0
    }

    /// Messages fetched per command.
    static let batchSize = 25

    // MARK: Running

    static func run(_ job: Job, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> Outcome {
        guard let account = Accounts.account(job.account) else { throw ExportError.accountRemoved }
        let store = MailStore.forAccount(job.account)
        let writer = try Writer(format: job.format, destination: job.destination)
        do {
            let outcome: Outcome
            if job.folder.isLocal {
                // Kept on this Mac only: it's all here, and the server hasn't got it.
                let uids = (job.uids ?? Array(store.cachedUIDs(in: job.folder))).sorted()
                outcome = try write(uids, job: job, writer: writer, store: store, connection: nil, progress: progress)
            } else if let uids = job.uids, uids.allSatisfy({ store.raw(uid: $0, in: job.folder) != nil }) {
                // All here already: no connection needed.
                outcome = try write(uids.sorted(), job: job, writer: writer, store: store, connection: nil, progress: progress)
            } else if job.everything || job.uids != nil {
                do {
                    outcome = try await IMAPConnection.withConnection(configuration: MailClient.configuration(for: account)) { (_, connection) in
                        try await MailClient.login(connection, as: account)
                        let count = try await examine(job.folder, connection).count
                        let uids: [UInt32]
                        if let chosen = job.uids { uids = chosen.sorted() } else { uids = try await allUIDs(count: count, connection) }
                        return try await writeFetching(uids, job: job, writer: writer, store: store, connection: connection, progress: progress)
                    }
                } catch {
                    throw ConnectionProblem.tagging(error, with: account)
                }
            } else {
                let uids = store.cachedUIDs(in: job.folder).sorted().filter { store.raw(uid: $0, in: job.folder) != nil }
                outcome = try write(uids, job: job, writer: writer, store: store, connection: nil, progress: progress)
            }
            try writer.finish()
            return outcome
        } catch {
            writer.discard()   // cancelled or failed: no half export left behind
            throw error
        }
    }

    /// Without a connection: from the cache only.
    private static func write(_ uids: [UInt32], job: Job, writer: Writer, store: MailStore, connection: IMAPConnection?,
                              progress: @escaping @Sendable (Int, Int) -> Void) throws -> Outcome {
        var outcome = Outcome()
        for (index, uid) in uids.enumerated() {
            if index.isMultiple(of: 50) { try Task.checkCancellation(); progress(index, uids.count) }
            if let raw = store.raw(uid: uid, in: job.folder) {
                try writer.add(raw)
                outcome.exported += 1
            } else {
                outcome.skipped += 1
            }
        }
        progress(uids.count, uids.count)
        return outcome
    }

    /// With the connection: cached text where there is some, the server's for the rest, in order.
    private static func writeFetching(_ uids: [UInt32], job: Job, writer: Writer, store: MailStore, connection: IMAPConnection,
                                      progress: @escaping @Sendable (Int, Int) -> Void) async throws -> Outcome {
        var outcome = Outcome()
        progress(0, uids.count)
        for start in stride(from: 0, to: uids.count, by: batchSize) {
            try Task.checkCancellation()
            let batch = Array(uids[start..<min(start + batchSize, uids.count)])
            let missing = batch.filter { store.raw(uid: $0, in: job.folder) == nil }
            let fetched = missing.isEmpty ? [:] : try await fetchRaw(missing, connection)
            for uid in batch {
                if let raw = store.raw(uid: uid, in: job.folder) ?? fetched[uid] {
                    try writer.add(raw)
                    outcome.exported += 1
                } else {
                    outcome.skipped += 1
                }
            }
            progress(min(start + batchSize, uids.count), uids.count)
        }
        return outcome
    }

    // MARK: Month by month (automatic backups)

    /// One month of a folder (Backup.swift's "Month by month").
    struct Month: Sendable {
        /// Its place among the folder's months, from 1.
        let number: Int
        let month: String
        let uids: [UInt32]
        let fingerprint: String
    }

    enum Placement: Sendable {
        /// Already in the backup (from the one before): nothing is read or downloaded.
        case done
        /// To be written to this mbox file.
        case write(URL)
    }

    /// A folder's mail a month at a time, off the main thread: lists what's there and the
    /// server's date for each message (on the server for `everything`, else what's downloaded
    /// here), asks `place` where each month goes, writes those it isn't already, and hands each
    /// written file to `written`. Returns every month with what was written (nil: already there).
    @concurrent
    static func runByMonth(account accountID: UUID, folder: Folder, everything: Bool,
                           place: @escaping @Sendable (Month) throws -> Placement,
                           written: @escaping @Sendable (Month, URL) throws -> Void,
                           progress: @escaping @Sendable (Int, Int) -> Void) async throws -> [(Month, Outcome?)] {
        guard let account = Accounts.account(accountID) else { throw ExportError.accountRemoved }
        let store = MailStore.forAccount(accountID)
        guard everything, !folder.isLocal else {
            return try await writeMonths(store.downloadedDates(in: folder), uidValidity: store.folderState(folder).uidValidity,
                                         account: accountID, folder: folder, store: store, connection: nil,
                                         place: place, written: written, progress: progress)
        }
        do {
            return try await IMAPConnection.withConnection(configuration: MailClient.configuration(for: account)) { (_, connection) in
                try await MailClient.login(connection, as: account)
                let (uidValidity, count) = try await examine(folder, connection)
                let messages = try await allUIDsAndDates(count: count, connection)
                return try await writeMonths(messages, uidValidity: uidValidity, account: accountID, folder: folder, store: store,
                                             connection: connection, place: place, written: written, progress: progress)
            }
        } catch {
            throw ConnectionProblem.tagging(error, with: account)
        }
    }

    private static func writeMonths(_ messages: [(uid: UInt32, date: Date?)], uidValidity: Int64?, account: UUID,
                                     folder: Folder, store: MailStore, connection: IMAPConnection?,
                                     place: @Sendable (Month) throws -> Placement,
                                     written: @Sendable (Month, URL) throws -> Void,
                                     progress: @escaping @Sendable (Int, Int) -> Void) async throws -> [(Month, Outcome?)] {
        let total = messages.count
        var done = 0
        var results: [(Month, Outcome?)] = []
        progress(0, total)
        for (index, (name, uids)) in Backup.byMonth(messages).enumerated() {
            try Task.checkCancellation()
            let month = Month(number: index + 1, month: name, uids: uids,
                              fingerprint: Backup.fingerprint(uidValidity: uidValidity, uids: uids))
            var outcome: Outcome?
            if case .write(let url) = try place(month) {
                let job = Job(account: account, folder: folder, uids: uids, everything: connection != nil, format: .mbox, destination: url)
                let writer = try Writer(format: .mbox, destination: url)
                let before = done
                let shown: @Sendable (Int, Int) -> Void = { count, _ in progress(before + count, total) }
                do {
                    if let connection {
                        outcome = try await writeFetching(uids, job: job, writer: writer, store: store, connection: connection, progress: shown)
                    } else {
                        outcome = try write(uids, job: job, writer: writer, store: store, connection: nil, progress: shown)
                    }
                    try writer.finish()
                    try written(month, url)
                } catch {
                    writer.discard()
                    throw error
                }
            }
            results.append((month, outcome))
            done += uids.count
            progress(done, total)
        }
        return results
    }

    // MARK: The server

    /// Opens the folder read-only, returning its UIDVALIDITY and how many messages it holds.
    private static func examine(_ folder: Folder, _ connection: IMAPConnection) async throws -> (uidValidity: Int64?, count: Int) {
        var uidValidity: Int64?
        var count = 0
        try await connection.send(.examine(folder.mailboxName)) { _, responses in
            try await responses.forEach { response in
                switch response {
                case .untagged(.conditionalState(.ok(let text))):
                    if case .uidValidity(let validity)? = text.code { uidValidity = Int64(validity) }
                case .untagged(.mailboxData(.exists(let exists))):
                    count = exists
                default:
                    break
                }
            }.checkOK()
        }
        return (uidValidity, count)
    }

    /// Every message's UID, oldest first. A page of positions at a time, so every reply line is
    /// short (the library drops lines over 8,192 bytes: no UID SEARCH ALL).
    private static func allUIDs(count: Int, _ connection: IMAPConnection) async throws -> [UInt32] {
        var uids: [UInt32] = []
        uids.reserveCapacity(count)
        var bottom = 1
        while bottom <= count {
            try Task.checkCancellation()
            let top = min(count, bottom + OlderMail.walkPageSize - 1)
            guard let page = MailClient.sequenceSet([UInt32(bottom)...UInt32(top)]) else { break }
            uids += try await MailClient.fetchUIDs(.fetch(page, [.uid], []), connection).map(\.uid)
            bottom = top + 1
        }
        return Array(Set(uids)).sorted()
    }

    /// Every message's UID and the server's date for it (INTERNALDATE), a page at a time like
    /// `allUIDs`.
    private static func allUIDsAndDates(count: Int, _ connection: IMAPConnection) async throws -> [(uid: UInt32, date: Date?)] {
        var found: [UInt32: Date?] = [:]
        found.reserveCapacity(count)
        var bottom = 1
        while bottom <= count {
            try Task.checkCancellation()
            let top = min(count, bottom + OlderMail.walkPageSize - 1)
            guard let page = MailClient.sequenceSet([UInt32(bottom)...UInt32(top)]) else { break }
            var uid: UInt32?
            var date: Date?
            try await connection.send(.fetch(page, [.uid, .internalDate], [])) { _, responses in
                try await responses.forEach { response in
                    guard case .fetch(let part) = response else { return }
                    switch part {
                    case .start: uid = nil; date = nil
                    case .startUID(let u): uid = u.rawValue; date = nil
                    case .simpleAttribute(.uid(let u)): uid = u.rawValue
                    case .simpleAttribute(.internalDate(let d)): date = MailClient.makeDate(d)
                    case .finish: if let uid { found[uid] = date }
                    default: break
                    }
                }.checkOK()
            }
            bottom = top + 1
        }
        return found.map { (uid: $0.key, date: $0.value) }
    }

    /// The sources of these messages (BODY.PEEK: nothing is marked read).
    private static func fetchRaw(_ uids: [UInt32], _ connection: IMAPConnection) async throws -> [UInt32: Data] {
        guard let set = MailClient.uidSet(uids) else { return [:] }
        var result: [UInt32: Data] = [:]
        var uid: UInt32?
        var bytes = Data()
        try await connection.send(.uidFetch(set, [.uid, .bodySection(peek: true, .complete, nil)], [])) { _, responses in
            try await responses.forEach { response in
                guard case .fetch(let part) = response else { return }
                switch part {
                case .start: uid = nil; bytes = Data()
                case .startUID(let u): uid = u.rawValue; bytes = Data()
                case .simpleAttribute(.uid(let u)): uid = u.rawValue
                case .streamingBytes(let chunk): bytes.append(contentsOf: chunk.readableBytesView)
                case .finish: if let uid, !bytes.isEmpty { result[uid] = bytes }
                default: break
                }
            }.checkOK()
        }
        return result
    }

    // MARK: The files

    /// mbox's separator line: "From sender@example.com Tue Oct  7 22:40:03 2026", from the
    /// message's own From and Date (or now).
    static func separator(for raw: Data) -> String {
        let head = String(decoding: raw.prefix(16_384), as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        let headers = head.components(separatedBy: "\n\n").first ?? ""
        let unfolded = headers.replacingOccurrences(of: "\n ", with: " ").replacingOccurrences(of: "\n\t", with: " ")
        func header(_ name: String) -> String? {
            unfolded.split(separator: "\n").first { $0.lowercased().hasPrefix(name + ":") }
                .map { String($0.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces) }
        }
        let sender = header("from").flatMap { MessageComposer.addresses(in: $0).first } ?? "MAILER-DAEMON"
        let date = header("date").flatMap(parseDate) ?? Date()
        return "From \(sender.replacingOccurrences(of: " ", with: "")) \(asctime.string(from: date))"
    }

    private static let asctime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter
    }()

    /// An RFC 5322 date, with or without the weekday, with a numeric or named zone.
    static func parseDate(_ text: String) -> Date? {
        let cleaned = text.replacingOccurrences(of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        for format in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z",
                       "EEE, d MMM yyyy HH:mm:ss zzz", "d MMM yyyy HH:mm:ss zzz"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            if let date = formatter.date(from: cleaned) { return date }
        }
        return nil
    }

    /// A message for mboxrd: line endings as LF, and any line that starts with "From " (after
    /// any number of ">") gets one more ">", so readers can undo it exactly.
    static func mboxrd(_ raw: Data) -> Data {
        var out = Data()
        out.reserveCapacity(raw.count + 64)
        var lines = raw.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        for var line in lines {
            if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
            let body = line.drop { $0 == UInt8(ascii: ">") }
            if body.starts(with: Array("From ".utf8)) { out.append(UInt8(ascii: ">")) }
            out.append(contentsOf: line)
            out.append(UInt8(ascii: "\n"))
        }
        return out
    }

    /// A file name for an .eml: "0042 2026-10-07 Lunch on Friday.eml".
    static func emlName(_ raw: Data, number: Int) -> String {
        let head = String(decoding: raw.prefix(16_384), as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        let headers = (head.components(separatedBy: "\n\n").first ?? "")
            .replacingOccurrences(of: "\n ", with: " ").replacingOccurrences(of: "\n\t", with: " ")
        let subjectLine = headers.split(separator: "\n").first { $0.lowercased().hasPrefix("subject:") }
        let subject = subjectLine.map { MessageParser.decodeEncodedWords(String($0.dropFirst(8)).trimmingCharacters(in: .whitespaces)) } ?? ""
        let dateLine = headers.split(separator: "\n").first { $0.lowercased().hasPrefix("date:") }
        let date = dateLine.flatMap { parseDate(String($0.dropFirst(5))) }
        let day = date.map { ISO8601DateFormatter.string(from: $0, timeZone: .current, formatOptions: [.withFullDate]) } ?? "undated"
        var safe = subject.map { "/:\\\0\n\r".contains($0) ? "-" : $0 }.reduce("") { $0 + String($1) }
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if safe.isEmpty { safe = String(localized: "(no subject)") }
        if safe.count > 80 { safe = String(safe.prefix(80)).trimmingCharacters(in: .whitespaces) }
        return String(format: "%04d", number) + " \(day) \(safe).eml"
    }

    /// Writes messages as they come, so a big export never sits in memory.
    final class Writer {
        let format: Format
        let destination: URL
        private var handle: FileHandle?
        private var count = 0

        init(format: Format, destination: URL) throws {
            self.format = format
            self.destination = destination
            let manager = FileManager.default
            switch format {
            case .mbox:
                manager.createFile(atPath: destination.path, contents: nil)
                handle = try FileHandle(forWritingTo: destination)
                try handle?.truncate(atOffset: 0)
            case .eml:
                try manager.createDirectory(at: destination, withIntermediateDirectories: true)
            }
        }

        func add(_ raw: Data) throws {
            count += 1
            switch format {
            case .mbox:
                var entry = Data((MailExport.separator(for: raw) + "\n").utf8)
                entry.append(MailExport.mboxrd(raw))
                entry.append(UInt8(ascii: "\n"))   // the blank line between messages
                try handle?.write(contentsOf: entry)
            case .eml:
                var url = destination.appendingPathComponent(MailExport.emlName(raw, number: count))
                if FileManager.default.fileExists(atPath: url.path) {
                    url = destination.appendingPathComponent(UUID().uuidString.prefix(8) + " " + url.lastPathComponent)
                }
                try raw.write(to: url)
            }
        }

        func finish() throws {
            try handle?.close()
            handle = nil
        }

        func discard() {
            try? handle?.close()
            handle = nil
            try? FileManager.default.removeItem(at: destination)
        }
    }
}

nonisolated enum ExportError: Error, CustomStringConvertible {
    case accountRemoved

    var description: String {
        switch self {
        case .accountRemoved: return "That account isn't in dumbmail any more."
        }
    }
}

// MARK: - In the main window

/// Export Folder… / Export Messages…, waiting for the sheet's choices.
struct ExportRequest: Identifiable {
    let id = UUID()
    let account: UUID
    let folder: Folder
    let folderTitle: String
    let uids: [UInt32]?
    /// Messages here (with their text) and on the server, for the sheet's choices.
    let here: Int
    let onServer: Int?
}

/// An export under way: how far, and how to stop it.
struct ExportProgress {
    let name: String
    var done = 0
    var total = 0
    var task: Task<Void, Never>?
}

extension ContentView {
    /// Mailbox ▸ Export Folder…: the folder on screen.
    func requestExportFolder() {
        guard !isAllInboxes, !isSearching, let account = currentAccount else { return }
        let store = MailStore.forAccount(account.id)
        let here = store.cachedUIDs(in: currentFolder).count
        let older = store.olderOnServer(in: currentFolder) ?? 0
        pendingExport = ExportRequest(account: account.id, folder: currentFolder,
                                      folderTitle: account.title(for: currentFolder), uids: nil,
                                      here: here, onServer: here + older)
    }

    /// Message ▸ Export Messages…: the selection (whole conversations for collapsed rows), from
    /// one folder at a time.
    func requestExportMessages() {
        let ids = expandingThreads(targets)
        guard let first = ids.first else { return }
        let same = ids.filter { $0.account == first.account && $0.folder == first.folder }
        if same.count < ids.count {
            postNotice(String(localized: "Export works on one folder at a time; exporting the \(same.count) from \(first.folder.displayName)."), account: first.account)
        }
        let title = Accounts.account(first.account)?.title(for: first.folder) ?? first.folder.displayName
        pendingExport = ExportRequest(account: first.account, folder: first.folder, folderTitle: title,
                                      uids: same.map(\.uid), here: same.count, onServer: nil)
    }

    /// The sheet's Export…: asks where, then runs it in the background.
    func startExport(_ request: ExportRequest, format: MailExport.Format, everything: Bool) {
        let folderName = request.folderTitle.replacingOccurrences(of: "/", with: "-")
        let base = request.uids == nil ? folderName : String(localized: "\(folderName) (\(request.uids?.count ?? 0) messages)")
        let destination: URL
        switch format {
        case .mbox:
            let panel = NSSavePanel()
            panel.nameFieldStringValue = base + ".mbox"
            panel.allowedContentTypes = [.init(filenameExtension: "mbox") ?? .data]
            panel.title = "Export \(request.folderTitle)"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            destination = url
        case .eml:
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = String(localized: "Export Here")
            panel.message = String(localized: "A folder named \u{201C}\(base)\u{201D} will be made inside the one you choose.")
            guard panel.runModal() == .OK, let url = panel.url else { return }
            var folder = url.appendingPathComponent(base, isDirectory: true)
            var n = 2
            while FileManager.default.fileExists(atPath: folder.path) {
                folder = url.appendingPathComponent("\(base) \(n)", isDirectory: true)
                n += 1
            }
            destination = folder
        }

        let job = MailExport.Job(account: request.account, folder: request.folder, uids: request.uids,
                                 everything: everything, format: format, destination: destination)
        let started = ContinuousClock.now
        exportProgress = ExportProgress(name: request.folderTitle)
        let task = Task {
            do {
                let outcome = try await MailExport.run(job) { done, total in
                    Task { @MainActor in
                        exportProgress?.done = done
                        exportProgress?.total = total
                    }
                }
                print("Exporting \(request.folderTitle) took \(ContinuousClock.now - started)")
                exportProgress = nil
                let name = destination.lastPathComponent
                postNotice(outcome.skipped > 0
                           ? String(localized: "Exported \(outcome.exported) messages to \u{201C}\(name)\u{201D} (\(outcome.skipped) the server wouldn\u{2019}t give).")
                           : String(localized: "Exported \(outcome.exported) messages to \u{201C}\(name)\u{201D}."),
                           account: request.account)
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch is CancellationError {
                exportProgress = nil
                postNotice(String(localized: "Export stopped; nothing was kept."), account: request.account)
            } catch {
                exportProgress = nil
                postNotice(String(localized: "Couldn\u{2019}t export \(request.folderTitle). \(friendlyDescription(of: error))"), account: request.account)
            }
        }
        exportProgress?.task = task
    }

    /// Floats over the list while an export runs, with Stop.
    var exportBanner: some View {
        let progress = exportProgress
        let total = progress?.total ?? 0
        let done = progress?.done ?? 0
        return HStack(spacing: 10) {
            ProgressView(value: total > 0 ? Double(done) / Double(total) : nil)
                .frame(width: 120)
            Text(total > 0 ? String(localized: "Exporting \(progress?.name ?? ""): \(done.formatted()) of \(total.formatted())")
                 : String(localized: "Exporting \(progress?.name ?? ""): finding messages\u{2026}"))
                .font(Brand.mono(.callout))
            Button("Stop") { exportProgress?.task?.cancel() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color(nsColor: .separatorColor)))
        .shadow(radius: 3, y: 1)
        .padding(.bottom, 12)
    }
}

/// Export's choices: the format, and (for a folder) everything on the server or only what's here.
struct ExportSheet: View {
    let request: ExportRequest
    let onExport: (MailExport.Format, Bool) -> Void
    @AppStorage("exportFormat") private var format = MailExport.Format.mbox
    @State private var everything = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(request.uids == nil ? "Export \(request.folderTitle)"
                 : String(localized: "Export \(request.uids?.count ?? 0) messages"))
                .font(.headline)
            Picker("As:", selection: $format) {
                ForEach(MailExport.Format.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)
            Text(format == .mbox
                 ? "Apple Mail (File ▸ Import Mailboxes), Thunderbird, and mutt read it."
                 : "Each message exactly as the server has it; any mail app opens them.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if request.uids == nil {
                Picker("Messages:", selection: $everything) {
                    Text(serverChoice).tag(true)
                    Text("Only what\u{2019}s downloaded to this Mac (\(request.here.formatted()))").tag(false)
                }
                .pickerStyle(.radioGroup)
                Text(everything
                     ? String(localized: "Messages not here yet are downloaded for the export only (they aren\u{2019}t added to this Mac\u{2019}s copy). A big folder takes a while; you can keep working.")
                     : String(localized: "Quick, but leaves out mail never loaded here and messages whose text isn\u{2019}t downloaded."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Export\u{2026}") {
                    dismiss()
                    let format = format
                    let everything = everything
                    DispatchQueue.main.async { onExport(format, everything) }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private var serverChoice: String {
        guard let count = request.onServer else { return String(localized: "Everything in it on the server") }
        return String(localized: "Everything in it on the server (about \(count.formatted()))")
    }
}
