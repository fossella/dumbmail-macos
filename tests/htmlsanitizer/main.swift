import Foundation

// HTMLSanitizer.clean against XSS vectors (most from the OWASP XSS Filter Evasion Cheat Sheet):
// after cleaning, no script element, event handler, script address, frame, object, form, base
// or meta may be left in any tag; and ordinary mail HTML must come through.
var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { failures += 1 } }

/// What would let code run or act, anywhere in the cleaned HTML.
func dangers(_ html: String) -> [String] {
    let lower = html.lowercased()
    var found: [String] = []
    for element in ["<script", "<iframe", "<frame", "<object", "<embed", "<applet", "<form", "<base", "<meta", "<input", "<button", "<isindex"]
        where lower.contains(element) { found.append(element) }
    let patterns = [
        #"<[^>]*[\s/"']on[a-z]+\s*="#,                       // an event handler in a tag
        #"<[^>]*(javascript|vbscript|livescript)\s*:"#,       // a script address in a tag
        #"<[^>]*&#"#,                                         // an entity-encoded value surviving in a URL... checked below
        #"<[^>]*srcdoc"#, #"<[^>]*expression\("#, #"<[^>]*data:text/html"#,
    ]
    for pattern in patterns where pattern != #"<[^>]*&#"# && lower.range(of: pattern, options: .regularExpression) != nil {
        found.append(pattern)
    }
    // An address made of entities that decodes to a script scheme. Decoded here independently
    // of the sanitizer, as a browser does: numeric references end at the first non-digit.
    if browserDecoded(lower).range(of: #"<[^>]*(href|src|action|data|poster|background)\s*=\s*["']?\s*[\x00-\x20]*(javascript|vbscript):"#, options: .regularExpression) != nil {
        found.append("decoded script address")
    }
    return found
}

/// Character references as a browser reads them (the ones these vectors use).
func browserDecoded(_ text: String) -> String {
    var out = text
    for (pattern, radix) in [(#"&#x([0-9a-f]+);?"#, 16), (#"&#([0-9]+);?"#, 10)] {
        let regex = try! NSRegularExpression(pattern: pattern)
        while let match = regex.firstMatch(in: out, range: NSRange(out.startIndex..., in: out)) {
            let digits = String(out[Range(match.range(at: 1), in: out)!])
            let scalar = UInt32(digits, radix: radix).flatMap(Unicode.Scalar.init).map { String($0) } ?? "?"
            out.replaceSubrange(Range(match.range, in: out)!, with: scalar)
        }
    }
    return out.replacingOccurrences(of: "&colon;", with: ":").replacingOccurrences(of: "&tab;", with: "\t")
        .replacingOccurrences(of: "&newline;", with: "\n")
}

let vectors: [(String, String)] = [
    ("script element", "<script>alert(1)</script>"),
    ("script with src, capitals", "<SCRIPT SRC=http://xss.example/xss.js></SCRIPT>"),
    ("javascript: in img src", "<IMG SRC=\"javascript:alert('XSS');\">"),
    ("mixed-case scheme, no quotes", "<IMG SRC=JaVaScRiPt:alert('XSS')>"),
    ("decimal entities", "<IMG SRC=&#106;&#97;&#118;&#97;&#115;&#99;&#114;&#105;&#112;&#116;&#58;alert(1)>"),
    ("padded decimal entities, no semicolons", "<IMG SRC=&#0000106&#0000097&#0000118&#0000097&#0000115&#0000099&#0000114&#0000105&#0000112&#0000116&#0000058alert(1)>"),
    ("hex entities, no semicolons", "<IMG SRC=&#x6A&#x61&#x76&#x61&#x73&#x63&#x72&#x69&#x70&#x74&#x3A;alert(1)>"),
    ("encoded tab in the scheme", "<IMG SRC=\"jav&#x09;ascript:alert(1);\">"),
    ("literal tab in the scheme", "<IMG SRC=\"jav\tascript:alert(1);\">"),
    ("leading control characters", "<IMG SRC=\" &#14;  javascript:alert(1);\">"),
    ("&colon; for the colon", "<a href=\"javascript&colon;alert(1)\">x</a>"),
    ("onerror", "<img src=x onerror=alert(1)>"),
    ("handler right after a quote", "<img src=\"x\"onerror=\"alert(1)\">"),
    ("slashes instead of spaces", "<img/src='x'/onerror=alert(1)>"),
    ("'>' inside a quoted value", "<img src=\"x\" alt=\">\" onerror=alert(1)>"),
    ("body onload", "<BODY ONLOAD=alert(1)>"),
    ("svg onload", "<svg/onload=alert(1)>"),
    ("script inside svg", "<svg><script>alert(1)</script></svg>"),
    ("details ontoggle", "<details open ontoggle=alert(1)>"),
    ("source onerror", "<video><source onerror=alert(1)></video>"),
    ("javascript: link", "<a href=\"javascript:alert(1)\">x</a>"),
    ("vbscript: link", "<a href=\"vbscript:msgbox(1)\">x</a>"),
    ("xlink:href in svg", "<svg><a xlink:href=\"javascript:alert(1)\"><text>x</text></a></svg>"),
    ("xlink:href in math", "<math><a xlink:href=\"javascript:alert(1)\">x</a></math>"),
    ("javascript: in srcset", "<img srcset=\"javascript:alert(1) 1x\">"),
    ("iframe javascript:", "<iframe src=\"javascript:alert(1)\"></iframe>"),
    ("iframe srcdoc", "<iframe srcdoc=\"<script>alert(1)</script>\"></iframe>"),
    ("srcdoc on another tag", "<div srcdoc=\"<script>alert(1)</script>\">x</div>"),
    ("object with data: HTML", "<object data=\"data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==\"></object>"),
    ("embed with data: HTML", "<embed src=\"data:text/html,<script>alert(1)</script>\">"),
    ("data: HTML link", "<a href=\"data:text/html,<script>alert(1)</script>\">x</a>"),
    ("form action", "<form action=\"javascript:alert(1)\"><input type=submit value=go></form>"),
    ("button formaction", "<button formaction=\"javascript:alert(1)\">x</button>"),
    ("isindex", "<isindex action=javascript:alert(1) type=image>"),
    ("meta refresh to javascript:", "<meta http-equiv=\"refresh\" content=\"0;url=javascript:alert(1)\">"),
    ("base href", "<base href=\"javascript:alert(1)//\">"),
    ("style url(javascript:)", "<div style=\"background:url(javascript:alert(1))\">x</div>"),
    ("style expression()", "<div style=\"width:expression(alert(1))\">x</div>"),
    ("tag split by a tag", "<scr<script>ipt>alert(1)</scr</script>ipt>"),
    ("nested angle brackets", "<<script>script>alert(1)<</script>/script>"),
    ("quotes confusing a filter", "<img \"\"\"><script>alert(1)</script>\">"),
    ("unclosed tag at the end", "<p>hi</p><img src=x onerror=alert(1)//"),
    ("unclosed script", "<p>hi</p><script>alert(1)"),
]
for (name, vector) in vectors {
    let cleaned = HTMLSanitizer.clean(vector)
    let found = dangers(cleaned)
    check(found.isEmpty, "\(name)\(found.isEmpty ? "" : ": left \(found) in \(cleaned)")")
}

// Ordinary mail HTML comes through.
let ordinary = """
<html><head><style>p { color: #333 } a:hover { color: red }</style></head><body>
<table width="600" cellpadding="0"><tr><td style="font-family: Helvetica; color: #111">Hello &amp; welcome, 5 &lt; 6</td></tr></table>
<p>See <a href="https://example.com/?a=1&amp;b=2" title="It's here">the page</a> or <a href="mailto:help@example.com">write</a>.</p>
<img src="cid:logo@example.com" alt="Logo" width="120"><img src="data:image/png;base64,iVBORw0KGgo=" alt="">
<ul><li><b>Bold</b></li><li><i>Italic</i></li></ul><blockquote type="cite">Quoted</blockquote>
</body></html>
"""
let kept = HTMLSanitizer.clean(ordinary)
for piece in ["<style>p { color: #333 } a:hover { color: red }</style>", "<table width=\"600\" cellpadding=\"0\">",
              "style=\"font-family: Helvetica; color: #111\"", "Hello &amp; welcome, 5 &lt; 6",
              "href=\"https://example.com/?a=1&amp;b=2\"", "title=\"It's here\"", "href=\"mailto:help@example.com\"",
              "src=\"cid:logo@example.com\"", "src=\"data:image/png;base64,iVBORw0KGgo=\"", "<blockquote type=\"cite\">Quoted</blockquote>",
              "<b>Bold</b>"] {
    check(kept.contains(piece), "ordinary mail keeps \(piece)")
}
check(HTMLSanitizer.clean("Plain text with no tags, 1 < 2.") == "Plain text with no tags, 1 < 2.", "text without tags is unchanged")

// No slow input: a long unclosed tag, and thousands of attributes, finish quickly.
let started = Date()
_ = HTMLSanitizer.clean("<a " + String(repeating: "b ", count: 50_000))
_ = HTMLSanitizer.clean("<a " + String(repeating: "x=\"1\" ", count: 20_000) + ">")
_ = HTMLSanitizer.clean(String(repeating: "<script>", count: 5_000))
check(Date().timeIntervalSince(started) < 5, "crafted long tags finish quickly (\(String(format: "%.2f", Date().timeIntervalSince(started))) s)")

print(failures == 0 ? "all checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
