import AppKit

// RichText.swift's commands on a real (offscreen) NSTextView, then its HTML and plain text.
var failures = 0
func check(_ ok: Bool, _ what: String, _ detail: String = "") { print((ok ? "ok   " : "FAIL ") + what + (ok || detail.isEmpty ? "" : "\n     " + detail)); if !ok { failures += 1 } }

@MainActor func run() {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
    view.isRichText = true
    view.allowsUndo = true
    window.contentView = view
    window.undoManager?.groupsByEvent = false   // no event loop here: group by hand
    let controller = RichTextController()
    controller.textView = view
    let text = "Hello bold world\nfirst item\nsecond item\nstep one\nstep two\nA quoted line\nSee the site & <tags>\nlast"
    view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: RichMail.baseAttributes))
    func select(_ word: String) { view.setSelectedRange((view.string as NSString).range(of: word)) }
    /// One command as one undo step, as an event would make it.
    func step(_ command: () -> Void) {
        window.undoManager?.beginUndoGrouping(); command(); window.undoManager?.endUndoGrouping()
    }

    select("bold"); step { controller.toggleBold() }
    select("world"); step { controller.toggleItalic() }; step { controller.toggleUnderline() }
    select("first item\nsecond"); step { controller.toggleList(ordered: false) }
    select("step one\nstep two"); step { controller.toggleList(ordered: true) }
    select("A quoted line"); step { controller.toggleQuote() }
    select("the site"); step { controller.setLink("example.com/page") }

    let storage = view.textStorage!
    let html = RichMail.html(from: storage)
    let plain = RichMail.plainText(from: storage)
    print("---- html\n" + html + "---- plain\n" + plain + "\n----")
    check(html.contains("Hello <b>bold</b> <u><i>world</i></u>") || html.contains("<i><u>world</u></i>") || html.contains("<u><i>world</i></u>"), "bold, italic, underline", html)
    check(html.contains("<ul>\n<li>first item</li>\n<li>second item</li>\n</ul>"), "bulleted list, markers left out")
    check(html.contains("<ol>\n<li>step one</li>\n<li>step two</li>\n</ol>"), "numbered list")
    check(html.contains("<blockquote") && html.contains("<div>A quoted line</div>\n</blockquote>"), "quoted block")
    check(html.contains("<a href=\"https://example.com/page\">the site</a>"), "link, https:// added")
    check(html.contains("&amp; &lt;tags&gt;"), "escaped & < >")
    check(plain == "Hello bold world\n- first item\n- second item\n1. step one\n2. step two\n> A quoted line\nSee the site <https://example.com/page> & <tags>\nlast",
          "plain version: lists, quote, link spelled out", plain)

    // Toggling again takes them off.
    select("first item"); step { controller.toggleList(ordered: false) }
    check(!RichMail.plainText(from: storage).contains("- first item") && RichMail.plainText(from: storage).contains("\nfirst item\n- second item"),
          "list off again for one item", RichMail.plainText(from: storage))
    select("bold")
    step { controller.toggleBold() }
    check(!RichMail.html(from: storage).contains("<b>bold</b>"), "bold off again")

    // Undo puts it back as one step.
    check(view.undoManager != nil, "the editor has an undo manager in a window")
    view.undoManager?.undo()
    check(RichMail.html(from: storage).contains("<b>bold</b>"), "undo")

    // AppKit reads our HTML back (for reopening drafts): lists and links survive.
    let back = NSAttributedString(html: Data(html.utf8), documentAttributes: nil)!
    var lists = 0, links = 0
    back.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: back.length)) { v, _, _ in if !((v as? NSParagraphStyle)?.textLists.isEmpty ?? true) { lists += 1 } }
    back.enumerateAttribute(.link, in: NSRange(location: 0, length: back.length)) { v, _, _ in if v != nil { links += 1 } }
    check(lists > 0 && links > 0, "AppKit reads our HTML back with its lists and link (\(lists) list runs, \(links) link)")

    // A Pine-style reply as rich text: quotes become blocks, as deep as they were.
    let reply = "Thanks!\n\nOn Tue, Ann wrote:\n> Lunch?\n> > Earlier: noon works.\n>> Or one.\n>\n> Ann\n\n-- \nMe"
    let cursorInPlain = (reply as NSString).range(of: "Thanks!").location + 3   // after "Tha"
    let converted = RichMail.fromPlain(reply, cursor: cursorInPlain)
    let quoted = RichMail.paragraphs(of: converted.text).map { ($0.content.string, $0.quoteLevel) }
    check(quoted.contains { $0 == ("Lunch?", 1) } && quoted.contains { $0 == ("Earlier: noon works.", 2) }
          && quoted.contains { $0 == ("Or one.", 2) } && quoted.contains { $0 == ("", 1) } && quoted.contains { $0 == ("Thanks!", 0) },
          "quoted reply: levels 1 and 2, blank quoted line kept, own text unquoted", "\(quoted)")
    check(converted.cursor == 3, "quoted reply: cursor kept in place", "\(String(describing: converted.cursor))")
    check(RichMail.plainText(from: converted.text) == "Thanks!\n\nOn Tue, Ann wrote:\n> Lunch?\n>> Earlier: noon works.\n>> Or one.\n>\n> Ann\n\n-- \nMe",
          "quoted reply: plain version as Pine writes it", RichMail.plainText(from: converted.text))
    let nestedHTML = RichMail.html(from: converted.text)
    check(nestedHTML.components(separatedBy: "<blockquote").count - 1 == 2, "quoted reply: nested blockquotes in the HTML")

    // Our HTML read back exactly (reopened drafts).
    let ourHTML = RichMail.html(from: storage)
    let reread = RichMail.fromOurHTML(ourHTML)
    check(reread != nil, "our HTML is recognized (generator tag)")
    if let reread {
        check(RichMail.html(from: reread) == ourHTML, "round trip: the same HTML again", RichMail.html(from: reread))
        check(RichMail.plainText(from: reread) == RichMail.plainText(from: storage), "round trip: the same plain text")
    }
    let rereadQuotes = RichMail.fromOurHTML(nestedHTML)!
    check(RichMail.html(from: rereadQuotes) == nestedHTML, "round trip: nested quotes")
    check(RichMail.fromOurHTML("<html><body><p>Someone else's</p></body></html>") == nil, "someone else's HTML: left to AppKit")

    // Empty and plain-only text.
    check(RichMail.plainText(from: NSAttributedString(string: "")) == "", "empty")
    let plainOnly = NSAttributedString(string: "Just text\n\nTwo lines\n", attributes: RichMail.baseAttributes)
    check(RichMail.plainText(from: plainOnly) == "Just text\n\nTwo lines\n", "plain text unchanged, blank line and final newline kept", RichMail.plainText(from: plainOnly))
    check(RichMail.html(from: plainOnly).contains("<div>Just text</div>\n<div><br></div>\n<div>Two lines</div>"), "blank line is <div><br></div>")

    // Replying in rich text to someone else's HTML: quoted from the HTML, formatting kept.
    let theirs = """
    <html><head><style>p{margin:0}</style></head><body>
      <div style="display:none">preview&zwnj;&nbsp;</div>
      <p>Hi &amp; <b>welcome</b>, see <a href="https://e.example/x">the page</a>.</p>
      <ul><li>one</li><li>two</li></ul>
      <blockquote>Earlier</blockquote>
    </body></html>
    """
    let quotedPlain = "> Hi & welcome, see the page.\n>\n> - one\n> - two\n>\n>> Earlier"
    let body = "\n\nOn Tue, Ann wrote:\n" + quotedPlain + "\n\n-- \nMe"
    let rich = RichMail.fromPlain(body, cursor: 0, replacing: quotedPlain, with: RichMail.fromHTML(theirs, quoteLevel: 1))
    let richHTML = RichMail.html(from: rich.text)
    let richPlain = RichMail.plainText(from: rich.text)
    print("---- reply to HTML, html\n" + richHTML + "---- plain\n" + richPlain + "\n----")
    check(richHTML.contains("<b>welcome</b>") && richHTML.contains("<a href=\"https://e.example/x\">the page</a>"), "HTML reply: bold and link kept", richHTML)
    check(richHTML.contains("<ul>\n<li>one</li>\n<li>two</li>\n</ul>"), "HTML reply: list kept", richHTML)
    check(richHTML.components(separatedBy: "<blockquote").count - 1 == 2, "HTML reply: quoted, its own quote one deeper", richHTML)
    check(!richHTML.contains("preview") && !richHTML.contains("margin:0}"), "HTML reply: hidden text and styles left out", richHTML)
    check(richPlain == "\n\nOn Tue, Ann wrote:\n> Hi & welcome, see the page <https://e.example/x>.\n>\n> - one\n> - two\n>\n>> Earlier\n\n-- \nMe",
          "HTML reply: plain version", richPlain)
    check(rich.cursor == 0, "HTML reply: cursor at the top", "\(String(describing: rich.cursor))")
    let edited = RichMail.fromPlain(body.replacingOccurrences(of: "two", with: "TWO"), cursor: nil, replacing: quotedPlain, with: RichMail.fromHTML(theirs, quoteLevel: 1))
    check(RichMail.plainText(from: edited.text).contains("> - TWO"), "HTML reply: quote edited since, so converted from its plain text")
    let after = RichMail.fromPlain(body, cursor: (body as NSString).length, replacing: quotedPlain, with: RichMail.fromHTML(theirs, quoteLevel: 1))
    check(after.cursor == rich.text.length, "HTML reply: cursor after the quote moves with it", "\(String(describing: after.cursor)) vs \(rich.text.length)")
}
MainActor.assumeIsolated { run() }
print(failures == 0 ? "all checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
