import SwiftUI
import QuickLook
import UniformTypeIdentifiers

/// The files attached to the open message, Eudora-style: one line each with its icon, name,
/// and size, plus Quick Look, Open, and Save. Save All when there are several. Double-click a
/// line to open it, or drag it to Finder or another app.
struct AttachmentList: View {
    let attachments: [Attachment]

    /// The file Quick Look is showing, if any.
    @State private var previewURL: URL?
    /// A file that could run code, waiting for "Open Anyway".
    @State private var pendingOpen: Attachment?
    @State private var status = ""

    init(attachments: [Attachment]) {
        self.attachments = attachments
    }

    var summary: String {
        let total = attachments.reduce(0) { $0 + $1.size }
        let count = attachments.count == 1 ? String(localized: "1 attachment") : String(localized: "\(attachments.count) attachments")
        return "\(count), \(formattedSize(total))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(summary, systemImage: "paperclip")
                Spacer()
                if attachments.count > 1 {
                    Button("Save All…") { saveAll() }
                        .help("Save every attachment into a folder you choose")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(attachments) { attachment in
                        row(for: attachment)
                    }
                }
            }
            .frame(maxHeight: attachments.count > 4 ? 120 : nil)
            .fixedSize(horizontal: false, vertical: attachments.count <= 4)
            if !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .font(Brand.mono(.callout))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .quickLookPreview($previewURL)
        .alert(pendingOpen.map { String(localized: "Open \u{201C}\($0.filename)\u{201D}?") } ?? "",
               isPresented: Binding(get: { pendingOpen != nil }, set: { if !$0 { pendingOpen = nil } }),
               presenting: pendingOpen) { attachment in
            Button("Open Anyway", role: .destructive) { openNow(attachment) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This kind of file can run programs on your Mac. Open it only if you were expecting it from someone you trust. Quick Look can show what's in it safely.")
        }
    }

    func row(for attachment: Attachment) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(for: AttachmentFiles.contentType(of: attachment)))
                .resizable()
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            Text(attachment.filename)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(formattedSize(attachment.size))
                .foregroundStyle(.secondary)
            if AttachmentFiles.couldRunCode(attachment) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Brand.amberInk)
                    .help("This kind of file can run programs")
                    .accessibilityLabel("Can run programs")
            }
            Spacer()
            Button { preview(attachment) } label: {
                Label("Quick Look", systemImage: "eye")
                    .labelStyle(.iconOnly)
            }
            .help("Preview \u{201C}\(attachment.filename)\u{201D} with Quick Look, without opening it")
            Button("Open") { open(attachment) }
                .help("Open in the app that handles this kind of file (or double-click the line)")
            Button("Save…") { save(attachment) }
                .help("Save \u{201C}\(attachment.filename)\u{201D} where you choose")
        }
        .buttonStyle(.borderless)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { open(attachment) }
        .onDrag { AttachmentFiles.itemProvider(for: attachment) }
    }

    // MARK: - Actions

    func preview(_ attachment: Attachment) {
        do {
            previewURL = try AttachmentFiles.temporaryCopy(of: attachment)
        } catch {
            status = String(localized: "Couldn't preview \u{201C}\(attachment.filename)\u{201D}: \(friendlyDescription(of: error))")
        }
    }

    func open(_ attachment: Attachment) {
        if AttachmentFiles.couldRunCode(attachment) {
            pendingOpen = attachment
        } else {
            openNow(attachment)
        }
    }

    func openNow(_ attachment: Attachment) {
        do {
            let url = try AttachmentFiles.temporaryCopy(of: attachment)
            if !NSWorkspace.shared.open(url) {
                status = String(localized: "No app on this Mac opens \u{201C}\(attachment.filename)\u{201D}. Try Save or Quick Look.")
            }
        } catch {
            status = String(localized: "Couldn't open \u{201C}\(attachment.filename)\u{201D}: \(friendlyDescription(of: error))")
        }
    }

    func save(_ attachment: Attachment) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = attachment.filename
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try AttachmentFiles.write(attachment, to: url)
            status = String(localized: "Saved \u{201C}\(url.lastPathComponent)\u{201D}.")
        } catch {
            status = String(localized: "Couldn't save \u{201C}\(attachment.filename)\u{201D}: \(friendlyDescription(of: error))")
        }
    }

    func saveAll() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Save Here")
        panel.message = String(localized: "Choose a folder for the \(attachments.count) attachments.")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        var saved = 0
        var failures: [String] = []
        for attachment in attachments {
            do {
                // Never overwrite: "photo.jpg" becomes "photo 2.jpg" if the name is taken.
                try AttachmentFiles.write(attachment, to: AttachmentFiles.uniqueURL(in: folder, for: attachment.filename))
                saved += 1
            } catch {
                failures.append(attachment.filename)
            }
        }
        status = failures.isEmpty
            ? String(localized: "Saved \(saved) attachments to \u{201C}\(folder.lastPathComponent)\u{201D}.")
            : String(localized: "Saved \(saved); couldn\u{2019}t save \(failures.formatted(.list(type: .and))).")
    }
}

/// A calendar invitation, in place of its .ics file: what, when, where, and who's asking, with
/// a link that hands the invitation to the calendar app (which offers to add, update, or
/// remove the event).
struct InviteCard: View {
    let invite: CalendarInvite
    @State private var status = ""

    /// The app that opens .ics files here ("Fantastical"), if any. Apple's own handler is a
    /// helper (CalendarFileHandler) that passes the file to Calendar: that's just "Calendar".
    var calendarApp: String? {
        guard let type = UTType(filenameExtension: "ics"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: type) else { return nil }
        if Bundle(url: app)?.bundleIdentifier?.hasPrefix("com.apple.") ?? true { return nil }
        return FileManager.default.displayName(atPath: app.path)
            .replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards])
    }

    var heading: String {
        if invite.isCanceled { return String(localized: "Canceled event") }
        switch invite.method {
        case "REQUEST": return String(localized: "Invitation")
        case "REPLY": return String(localized: "Reply to an invitation")
        default: return String(localized: "Event")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(heading)
                .foregroundStyle(.secondary)
            Text(invite.title.isEmpty ? String(localized: "(no title)") : invite.title)
                .fontWeight(.semibold)
                .strikethrough(invite.isCanceled)
            if !invite.when.isEmpty {
                Text(invite.repeats ? String(localized: "\(invite.when), repeating") : invite.when)
            }
            if !invite.location.isEmpty {
                Text(invite.location)
                    .lineLimit(2)
            }
            if !invite.organizer.isEmpty {
                Text("From \(invite.organizer)")
                    .foregroundStyle(.secondary)
            }
            Button(calendarApp.map { String(localized: "Open in \($0)") } ?? String(localized: "Open in Calendar")) {
                open()
            }
            .buttonStyle(.link)
            .help(invite.isCanceled
                  ? "Hand the cancellation to your calendar app, which offers to remove the event"
                  : "Hand the invitation to your calendar app, which offers to add the event")
            .padding(.top, 2)
            if !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    func open() {
        do {
            let url = try AttachmentFiles.temporaryCopy(of: invite.file)
            if !NSWorkspace.shared.open(url) {
                status = String(localized: "No calendar app on this Mac opens invitations.")
            }
        } catch {
            status = String(localized: "Couldn't open the invitation: \(friendlyDescription(of: error))")
        }
    }
}

/// Writing attachments to disk for previewing, opening, dragging, and saving.
enum AttachmentFiles {

    /// Kinds of file that can run code or change the system when opened. Checked by extension
    /// as well as by type, since a sender controls both the name and the declared type.
    static let riskyExtensions: Set<String> = [
        "app", "command", "tool", "terminal", "sh", "zsh", "bash", "csh", "ksh", "fish",
        "pl", "py", "rb", "php", "js", "jse", "jar", "scpt", "scptd", "applescript",
        "workflow", "action", "pkg", "mpkg", "dmg", "prefpane", "kext", "plugin", "saver",
        "mobileconfig", "inetloc", "fileloc", "exe", "msi", "bat", "cmd", "com", "vbs", "ps1",
    ]

    static func couldRunCode(_ attachment: Attachment) -> Bool {
        let ext = (attachment.filename as NSString).pathExtension.lowercased()
        if riskyExtensions.contains(ext) { return true }
        let type = contentType(of: attachment)
        return type.conforms(to: .executable) || type.conforms(to: .script)
            || type.conforms(to: .application) || type.conforms(to: .applicationBundle)
    }

    /// The file's type, from its name if that's recognized, otherwise from what the sender declared.
    static func contentType(of attachment: Attachment) -> UTType {
        let ext = (attachment.filename as NSString).pathExtension
        return (ext.isEmpty ? nil : UTType(filenameExtension: ext))
            ?? UTType(mimeType: attachment.mimeType)
            ?? .data
    }

    /// Copies from earlier launches are cleared once, the first time a copy is needed (in case
    /// the app didn't get to clear them when it last quit). Not later than that: a copy from this
    /// launch may still be open in another app.
    private static let clearedOldCopies: Bool = {
        try? FileManager.default.removeItem(at: temporaryFolder)
        return true
    }()

    /// Deletes every temporary copy. Called as the app quits, so opened attachments don't
    /// linger on disk.
    static func removeTemporaryCopies() {
        try? FileManager.default.removeItem(at: temporaryFolder)
    }

    private static var temporaryFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Attachments", isDirectory: true)
    }

    /// Writes the attachment into a folder of its own in the app's temporary folder, so two files
    /// with the same name never collide, and returns its location.
    static func temporaryCopy(of attachment: Attachment) throws -> URL {
        _ = clearedOldCopies
        let folder = temporaryFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(attachment.filename)
        try write(attachment, to: url)
        return url
    }

    /// Writes the file and marks it as downloaded from the internet.
    static func write(_ attachment: Attachment, to url: URL) throws {
        try attachment.data.write(to: url, options: .atomic)
        markAsDownloaded(url)
    }

    /// Marks a file as downloaded (the "quarantine" attribute), as Mail and Safari do, so macOS
    /// checks apps and scripts with Gatekeeper and asks before running them.
    static func markAsDownloaded(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineAgentNameKey as String: "dumbmail",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
        ]
        try? url.setResourceValues(values)
    }

    /// `name` in `folder`, or "name 2", "name 3", … if that's taken.
    static func uniqueURL(in folder: URL, for name: String) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var url = folder.appendingPathComponent(name)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return url
    }

    /// For dragging an attachment out to Finder or another app.
    static func itemProvider(for attachment: Attachment) -> NSItemProvider {
        guard let url = try? temporaryCopy(of: attachment),
              let provider = NSItemProvider(contentsOf: url) else { return NSItemProvider() }
        provider.suggestedName = attachment.filename
        return provider
    }
}
