import SwiftUI
import AppKit

/// Spelling and grammar in Compose: what counts as your own words (quoted lines and a forwarded
/// message are someone else's, so they're never marked or checked), the check at Send, and the
/// settings it remembers.
enum ComposeText {
    /// Edit ▸ Check Spelling Before Sending (off by default).
    static let checkBeforeSendingKey = "checkSpellingBeforeSending"
    /// Edit ▸ Spelling and Grammar ▸ Check Spelling While Typing / Check Grammar With Spelling,
    /// remembered from one message to the next (both on by default).
    static let spellingWhileTypingKey = "checkSpellingWhileTyping"
    static let grammarKey = "checkGrammarWithSpelling"

    /// The line that starts a forwarded message (MessageComposer.forward writes it).
    static let forwardedMarker = "---------- Forwarded message ----------"

    /// The parts of a body that are someone else's words, in the text view's units (UTF-16, as
    /// NSRange): lines quoted with ">", and everything from a forwarded-message block on.
    static func quotedRanges(in text: String) -> [NSRange] {
        let string = text as NSString
        var ranges: [NSRange] = []
        var location = 0
        while location < string.length {
            let line = string.lineRange(for: NSRange(location: location, length: 0))
            let content = string.substring(with: line)
            if content.trimmingCharacters(in: .whitespaces).hasPrefix(forwardedMarker) {
                ranges.append(NSRange(location: line.location, length: string.length - line.location))
                break
            }
            if content.hasPrefix(">") {
                if let last = ranges.last, NSMaxRange(last) == line.location {
                    ranges[ranges.count - 1] = NSRange(location: last.location, length: last.length + line.length)
                } else {
                    ranges.append(line)
                }
            }
            location = NSMaxRange(line)
        }
        return ranges
    }

    /// Whether a range touches quoted text.
    static func isQuoted(_ range: NSRange, in quoted: [NSRange]) -> Bool {
        quoted.contains { NSIntersectionRange($0, range).length > 0 }
    }

    /// Your own words: the body without its quoted lines and forwarded block.
    static func ownText(_ text: String) -> String {
        let string = NSMutableString(string: text)
        for range in quotedRanges(in: text).reversed() {
            string.replaceCharacters(in: range, with: "\n")
        }
        return string as String
    }

    /// Misspelled words in the subject and your own words in the body, without repeats, in order.
    @MainActor
    static func misspelledWords(subject: String, body: String) -> [String] {
        let text = subject + "\n" + ownText(body)
        let string = text as NSString
        let checker = NSSpellChecker.shared
        var words: [String] = []
        var start = 0
        while start < string.length {
            let range = checker.checkSpelling(of: text, startingAt: start, language: nil, wrap: false,
                                              inSpellDocumentWithTag: 0, wordCount: nil)
            guard range.location != NSNotFound, range.length > 0 else { break }
            let word = string.substring(with: range)
            if !words.contains(word) { words.append(word) }
            start = NSMaxRange(range)
        }
        return words
    }

    /// "fro, recieve, and 3 more" for the Send check.
    static func listed(_ words: [String], showing limit: Int = 8) -> String {
        guard words.count > limit else { return words.formatted(.list(type: .and)) }
        return String(localized: "\(words.prefix(limit).joined(separator: ", ")), and \(words.count - limit) more", comment: "Misspelled words: the first few, then how many more")
    }
}

/// Compose's body: a plain-text NSTextView (rather than SwiftUI's TextEditor) so spelling and
/// grammar can be checked as you type while quoted text is left alone, the standard Edit ▸
/// Spelling and Grammar menu works, and the choices made there are remembered.
struct ComposeTextView: NSViewRepresentable {
    @Binding var text: String
    /// Where typing starts when the window opens (UTF-16 offset): under the quote in a
    /// Pine-style reply, at the top otherwise.
    var startAt: Int? = nil
    /// Lets Compose put text in at the insertion point (canned responses).
    var inserter: ComposeTextInserter? = nil
    /// ⇧Tab: back up to the fields above (a text view would otherwise ignore it).
    var onBacktab: () -> Void = {}
    /// The keyboard starts here when Compose opens (a reply, say), rather than in To.
    var takesFocus = false

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textView = QuoteAwareTextView(frame: .zero)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = Brand.nsMono(size: NSFont.systemFontSize, weight: .regular)
        textView.textColor = Brand.NS.ink
        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        // Plain-text mail: straight quotes and plain hyphens, as typed.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        // Edit ▸ Find (⌘F, ⌘G, ⌘E, Find and Replace): the find bar at the top of the body.
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        let defaults = UserDefaults.standard
        textView.isContinuousSpellCheckingEnabled = defaults.object(forKey: ComposeText.spellingWhileTypingKey) as? Bool ?? true
        textView.isGrammarCheckingEnabled = defaults.object(forKey: ComposeText.grammarKey) as? Bool ?? true
        textView.string = text
        textView.delegate = context.coordinator
        context.coordinator.onBacktab = onBacktab
        inserter?.textView = textView

        scrollView.documentView = textView
        let start = min(max(startAt ?? 0, 0), (text as NSString).length)
        textView.setSelectedRange(NSRange(location: start, length: 0))
        let takesFocus = takesFocus
        DispatchQueue.main.async {
            textView.scrollRangeToVisible(NSRange(location: start, length: 0))
            if takesFocus { textView.window?.makeFirstResponder(textView) }
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else { return }
        // Changed from outside (a new From's signature, say): keep the insertion point where it was.
        let selection = textView.selectedRange()
        textView.string = text
        let length = (text as NSString).length
        textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var onBacktab: () -> Void = {}
        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertBacktab(_:)) else { return false }
            onBacktab()
            return true
        }
    }
}

/// An NSTextView that ignores spelling and grammar findings (and corrections) in quoted text,
/// remembers its spelling settings, and leaves dropped files to Compose (which
/// attaches them) instead of typing their paths.
final class QuoteAwareTextView: NSTextView {
    override func handleTextCheckingResults(_ results: [NSTextCheckingResult], forRange range: NSRange,
                                            types checkingTypes: NSTextCheckingTypes,
                                            options: [NSSpellChecker.OptionKey: Any],
                                            orthography: NSOrthography, wordCount: Int) {
        let quoted = ComposeText.quotedRanges(in: string)
        let kept = quoted.isEmpty ? results : results.filter { !ComposeText.isQuoted($0.range, in: quoted) }
        super.handleTextCheckingResults(kept, forRange: range, types: checkingTypes, options: options,
                                        orthography: orthography, wordCount: wordCount)
    }

    override func toggleContinuousSpellChecking(_ sender: Any?) {
        super.toggleContinuousSpellChecking(sender)
        UserDefaults.standard.set(isContinuousSpellCheckingEnabled, forKey: ComposeText.spellingWhileTypingKey)
    }

    override func toggleGrammarChecking(_ sender: Any?) {
        super.toggleGrammarChecking(sender)
        UserDefaults.standard.set(isGrammarCheckingEnabled, forKey: ComposeText.grammarKey)
    }

    /// Text only: a dropped file goes to Compose, which attaches it.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }
}
