import AppKit
// Just enough of the app for RichText.swift to build on its own.
struct Draft { var rich: RichText?; var body = ""; var cursor: Int?; var richVersion = 0 }
@MainActor final class ComposeTextInserter { weak var textView: NSTextView? }
enum ComposeText { static let spellingWhileTypingKey = "test" }
