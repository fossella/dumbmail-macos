import Foundation

// HTMLText.swift: anyone's HTML mail as clean lines of text.
var failures = 0
func check(_ got: String, _ want: String, _ what: String) {
    let ok = got == want
    print((ok ? "ok   " : "FAIL ") + what + (ok ? "" : "\n---- got\n\(got)\n---- wanted\n\(want)\n----"))
    if !ok { failures += 1 }
}
func plain(_ html: String, links: Bool = false) -> String { HTMLText.plainText(fromHTML: html, links: links) }

// Source indentation and line breaks are not text; paragraphs get one empty line.
check(plain("""
<html><head><title>Hi</title><style>p { color: red }</style></head>
<body>
    <p>
        Hello   there,
        friend.
    </p>
    <p>Second&nbsp;paragraph.</p>
</body></html>
"""), "Hello there, friend.\n\nSecond paragraph.", "whitespace collapsed, head and style dropped")

// Entities: named, numeric, hex, Windows-1252 numbers, and an unknown one left alone.
check(plain("<p>It&#8217;s &ldquo;fine&rdquo; &amp; caf&eacute; &#x2014; 5&#150;6 &bogus; AT&T</p>"),
      "It’s “fine” & café — 5–6 &bogus; AT&T", "entities")

// Newsletter preview text: hidden, padded with zero-width characters.
check(plain("""
<div style="display: none; max-height:0; overflow:hidden">Preview text here&zwnj;&nbsp;&zwnj;&nbsp;&#847;&zwnj;</div>
<div style="max-height:0px;overflow:hidden;mso-hide:all">More preview</div>
<span hidden>gone</span>
<table><tr><td>Big sale&zwnj;&#8203;</td><td>today</td></tr><tr><td>Row two</td></tr></table>
"""), "Big sale today\nRow two", "hidden preview text, zero-width padding, table cells and rows")

// Outlook's conditional comments, a DOCTYPE, scripts, and an <o:p>.
check(plain("""
<!DOCTYPE html><!--[if mso]><table><tr><td>MSO ONLY</td></tr></table><![endif]-->
<p class=MsoNormal>Dear Ann,<o:p></o:p></p><script>alert("x < y")</script>
<p class=MsoNormal>Thanks.<o:p>&nbsp;</o:p></p>
"""), "Dear Ann,\n\nThanks.", "Outlook comments, scripts")

// Gmail-style: divs per line, <div><br></div> for an empty line, a quoted reply.
check(plain("""
<div dir="ltr"><div>First line</div><div><br></div><div>Third <b>line</b></div></div><br>
<div class="gmail_quote"><div class="gmail_attr">On Mon, Bob wrote:<br></div>
<blockquote class="gmail_quote" style="margin:0px 0px 0px 0.8ex;border-left:1px solid rgb(204,204,204)">
<div>Older text</div><div>more<br>and more</div>
<blockquote>Even older</blockquote></blockquote></div>
"""), "First line\n\nThird line\n\nOn Mon, Bob wrote:\n> Older text\n> more\n> and more\n>> Even older", "Gmail divs and nested quotes")

// Lists: bullets, numbers with a start, a line break inside an item, an unclosed <li>.
check(plain("<p>Steps:</p><ol start=3><li>One</li><li>Two<br>still two</ol><ul><li>a<li>b</ul><p>After</p>"),
      "Steps:\n\n3. One\n4. Two\n   still two\n\n- a\n- b\n\nAfter", "lists")

// Links: text only by default; written out with links: true (not when the text is the address).
check(plain("<p>See <a href=\"https://x.example/t?id=1&amp;u=2\">the offer</a> or <a href=\"mailto:a@b.c\">a@b.c</a> <a href=\"javascript:go()\">js</a></p>"),
      "See the offer or a@b.c js", "links left out")
check(plain("<p>See <a href=\"https://x.example/t?id=1&amp;u=2\">the offer</a> or <a href=\"mailto:a@b.c\">a@b.c</a> <a href=\"javascript:go()\">js</a></p>", links: true),
      "See the offer <https://x.example/t?id=1&u=2> or a@b.c js", "links written out")

// <pre> keeps its spacing; a stray "<" and an unterminated tag don't eat the text.
check(plain("<pre>  indented\n    more</pre><p>a < b and 3<4</p>"), "  indented\n    more\n\na < b and 3<4", "pre and stray <")

// Formatting survives into runs (for rich quoting).
let lines = HTMLText.lines(fromHTML: "<p>Plain <b>bold <i>both</i></b> <a href='https://e.x'>link</a></p>")
let runs = lines.first?.runs ?? []
check(runs.map { "\($0.text)|\($0.bold ? "b" : "")\($0.italic ? "i" : "")\($0.link ?? "")" }.joined(separator: " / "),
      "Plain | / bold |b / both|bi /  | / link|https://e.x", "runs keep bold, italic, links")

// Speed: a 2 MB newsletter.
var big = "<html><body>"
for n in 0..<8000 { big += "<table><tr><td style=\"padding:4px\"><a href=\"https://t.example/\(n)\">Item \(n)</a> &mdash; caf&eacute;</td></tr></table>\n" }
big += "</body></html>"
let start = Date()
let out = plain(big)
let seconds = Date().timeIntervalSince(start)
print(String(format: "     %.1f MB in %.2f s", Double(big.utf8.count) / 1e6, seconds))
check(String(out.split(separator: "\n").count), "8000", "big newsletter: one line per item")

print(failures == 0 ? "All passed." : "\(failures) failed.")
exit(failures == 0 ? 0 : 1)
