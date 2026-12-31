import SwiftUI
import AppKit

/// Shows a plain-text message in a standard Mac text view: selectable, with clickable links that
/// get the pointing-hand cursor, in a readable column (about 100 characters wide at most, with
/// margins) rather than edge to edge. Quoted lines ("> …") are dimmed, mutt-style. The text size
/// and monospaced / proportional font come from the View menu.
struct PlainTextMessageView: NSViewRepresentable {
    let text: AttributedString
    var fontSize: Double = ReaderText.standardSize
    var monospaced = true
    /// Called when a link is clicked; the app decides whether to ask first.
    let onOpenLink: (URL) -> Void
    /// Called once the end of the message has been on screen (right away if it all fits).
    let onReachedEnd: () -> Void
    /// Lets Space scroll the message from anywhere in the window.
    var scroller: ReaderScroller? = nil

    init(text: AttributedString, fontSize: Double = ReaderText.standardSize, monospaced: Bool = true,
         onOpenLink: @escaping (URL) -> Void, onReachedEnd: @escaping () -> Void = {},
         scroller: ReaderScroller? = nil) {
        self.text = text
        self.fontSize = fontSize
        self.monospaced = monospaced
        self.onOpenLink = onOpenLink
        self.onReachedEnd = onReachedEnd
        self.scroller = scroller
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textView = ReadingTextView(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true   // (links and the quote color)
        textView.linkTextAttributes = [.foregroundColor: Brand.NS.link,
                                       .underlineStyle: NSUnderlineStyle.single.rawValue,
                                       .cursor: NSCursor.pointingHand]
        textView.textContainerInset = NSSize(width: 20, height: 14)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.delegate = context.coordinator
        scrollView.documentView = textView

        // Hear about scrolling and resizing, to notice when the end comes into view.
        context.coordinator.scrollView = scrollView
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.visibleAreaChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onOpenLink = onOpenLink
        context.coordinator.onReachedEnd = onReachedEnd
        scroller?.scroll = { [weak scrollView] amount in
            guard let scrollView else { return false }
            return ReaderScroller.scroll(scrollView, by: amount)
        }
        // Only restyle when the text or the font changed (SwiftUI calls this often).
        guard let textView = scrollView.documentView as? ReadingTextView else { return }
        let style = "\(fontSize)-\(monospaced)"
        guard context.coordinator.shownText != text || context.coordinator.shownStyle != style else { return }
        let isNewText = context.coordinator.shownText != text
        context.coordinator.shownText = text
        context.coordinator.shownStyle = style
        if isNewText { context.coordinator.hasReachedEnd = false }

        let size = CGFloat(fontSize)
        let font = monospaced
            ? Brand.nsMono(size: size, weight: .regular)
            : Brand.nsSans(size: size)
        // About 100 characters of monospaced text; a similar measure for proportional text.
        textView.maxLineWidth = monospaced ? size * 0.6 * 100 : size * 38
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = monospaced ? 2 : 3

        let styled = NSMutableAttributedString(attributedString: NSAttributedString(text))
        let everything = NSRange(location: 0, length: styled.length)
        styled.addAttributes([.font: font, .foregroundColor: Brand.NS.ink, .paragraphStyle: paragraph],
                             range: everything)
        for range in Self.quotedLines(in: styled.string) {
            styled.addAttribute(.foregroundColor, value: Brand.NS.inkMuted, range: range)
        }
        textView.textStorage?.setAttributedString(styled)
        textView.fitColumn()

        // Once the text is laid out, a short message may already be showing in full.
        let coordinator = context.coordinator
        Task { @MainActor in
            if let container = textView.textContainer {
                textView.layoutManager?.ensureLayout(for: container)
            }
            coordinator.checkForEnd()
        }
    }

    /// The lines that start with ">" (quoted from an earlier message), as ranges.
    static func quotedLines(in text: String) -> [NSRange] {
        let string = text as NSString
        var ranges: [NSRange] = []
        var location = 0
        while location < string.length {
            let line = string.lineRange(for: NSRange(location: location, length: 0))
            if string.substring(with: line).hasPrefix(">") { ranges.append(line) }
            location = NSMaxRange(line)
        }
        return ranges
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var shownText: AttributedString?
        var shownStyle = ""
        var onOpenLink: (URL) -> Void = { _ in }
        var onReachedEnd: () -> Void = {}
        weak var scrollView: NSScrollView?
        var hasReachedEnd = false

        @objc func visibleAreaChanged(_ notification: Notification) {
            checkForEnd()
        }

        /// Reports (once per message) when the bottom of the text is within the visible area.
        func checkForEnd() {
            guard !hasReachedEnd, shownText != nil,
                  let scrollView, let document = scrollView.documentView else { return }
            let visible = scrollView.contentView.bounds
            if visible.maxY >= document.frame.height - 4 {
                hasReachedEnd = true
                onReachedEnd()
            }
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let url = link as? URL {
                onOpenLink(url)
                return true
            }
            if let string = link as? String, let url = URL(string: string) {
                onOpenLink(url)
                return true
            }
            return false
        }
    }
}

/// A text view whose lines stop at a readable width (the margin on the left stays put; the
/// column doesn't grow past `maxLineWidth` however wide the window is).
final class ReadingTextView: NSTextView {
    var maxLineWidth: CGFloat = .greatestFiniteMagnitude

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitColumn()
    }

    func fitColumn() {
        guard let container = textContainer else { return }
        let available = max(120, bounds.width - textContainerInset.width * 2)
        let width = min(available, maxLineWidth)
        if abs(container.size.width - width) > 0.5 {
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
    }
}

/// Space in the main window reads on: the open message scrolls a page at a time (whichever
/// view shows it, plain text or HTML, sets `scroll`), and only at its end does the next message
/// open. The arrows, Page Up / Down, and Home / End scroll it too.
@MainActor
final class ReaderScroller {
    /// How far to scroll: a line, a page, or all the way, down (1) or up (-1).
    enum Amount {
        case line(Int)
        case page(Int)
        case end(Int)
    }

    /// Scrolls the open message; false if it was already at that end.
    var scroll: (@MainActor (Amount) async -> Bool)?

    /// A page down (1) or up (-1).
    func page(_ direction: Int) async -> Bool {
        await scroll?(.page(direction)) ?? false
    }

    /// Scrolls a scroll view, keeping a little of the last page in view when paging.
    static func scroll(_ scrollView: NSScrollView, by amount: Amount) -> Bool {
        guard let document = scrollView.documentView else { return false }
        let clip = scrollView.contentView
        let visible = clip.bounds
        let bottom = max(0, document.frame.height - visible.height)
        let wanted: CGFloat
        switch amount {
        case .line(let direction): wanted = visible.origin.y + CGFloat(direction) * 40
        case .page(let direction): wanted = visible.origin.y + CGFloat(direction) * visible.height * 0.9
        case .end(let direction): wanted = direction > 0 ? bottom : 0
        }
        let target = min(max(wanted, 0), bottom)
        guard abs(target - visible.origin.y) > 1 else { return false }
        clip.scroll(to: NSPoint(x: visible.origin.x, y: target))
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    /// The same for a web page, as a script.
    static func script(for amount: Amount) -> String {
        let move: String
        switch amount {
        case .line(let direction): move = "window.scrollBy(0,\(direction)*40);"
        case .page(let direction): move = "window.scrollBy(0,\(direction)*Math.max(40,window.innerHeight*0.9));"
        case .end(let direction): move = direction > 0 ? "window.scrollTo(0,document.documentElement.scrollHeight);" : "window.scrollTo(0,0);"
        }
        return "(function(){var y=window.scrollY;\(move)return window.scrollY!==y;})()"
    }
}
