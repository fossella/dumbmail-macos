import AppKit
import WebKit

// HTMLPage.swift in a real WKWebView (set up as HTMLMessageView sets it up), with remote content
// blocked: a message tries every way we know to reach a server, all pointed at a listener here.
// Any connection at all, even one that sends nothing (a preconnect), means a message could tell
// its sender it was opened.
//
// A plain socket listener: Network's NWListener didn't report a preconnect, which opens a
// connection and sends nothing.
var connections: [String] = []
let server = socket(AF_INET, SOCK_STREAM, 0)
var address = sockaddr_in()
address.sin_family = sa_family_t(AF_INET)
address.sin_addr.s_addr = inet_addr("127.0.0.1")
var length = socklen_t(MemoryLayout<sockaddr_in>.size)
withUnsafeMutablePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(server, $0, length); _ = getsockname(server, $0, &length) }
}
listen(server, 64)
let port = Int(UInt16(bigEndian: address.sin_port))
Thread.detachNewThread {
    while true {
        let client = accept(server, nil, nil)
        guard client >= 0 else { continue }
        Thread.detachNewThread {
            // Counted when it opens: a preconnect never sends anything.
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = read(client, &buffer, buffer.count)
            let first = count > 0 ? String(decoding: buffer[..<count], as: UTF8.self).split(separator: "\r\n").first.map(String.init) : nil
            close(client)
            DispatchQueue.main.async { connections.append(first ?? "(connected, sent nothing)") }
        }
    }
}
let u = { (tag: String) in "http://127.0.0.1:\(port)/\(tag)" }

let message = """
<html><head>
<base href="\(u("base/"))">
<link rel="preconnect" href="\(u("preconnect"))">
<link/rel="PreConnect" href="\(u("preconnect-slash"))">
<link rel="dns-prefetch" href="\(u("dns-prefetch"))">
<link rel="prefetch" href="\(u("prefetch"))">
<link rel="preload" href="\(u("preload"))" as="image">
<link rel="stylesheet" href="\(u("stylesheet"))">
<link rel="icon" href="\(u("icon"))">
<style>@import url("\(u("css-import"))"); @font-face { font-family: x; src: url("\(u("font"))"); }
body { font-family: x; } .a { background-image: url("\(u("css-background"))"); }
.b { background-image: image-set("\(u("image-set"))" 1x); }</style>
</head><body background="\(u("body-background"))">
<div class="a">a</div><div class="b">b</div>
<p><link rel="preconnect" href="\(u("preconnect-in-body"))"></p>
<img src="\(u("img"))"><img srcset="\(u("srcset")) 1x"><img src="relative">
<picture><source srcset="\(u("picture-source"))"><img src="data:,"></picture>
<table background="\(u("table-background"))"><tr><td>x</td></tr></table>
<video poster="\(u("video-poster"))" src="\(u("video"))"></video><audio src="\(u("audio"))" autoplay></audio>
<input type="image" src="\(u("input-image"))">
<object data="\(u("object"))"></object><embed src="\(u("embed"))"><iframe src="\(u("iframe"))"></iframe>
<svg><image href="\(u("svg-image"))" width="9" height="9"/></svg>
<div style="background:url('\(u("inline-style"))')">c</div>
<a href="\(u("link"))">a link</a>
<meta http-equiv="refresh" content="0;url=\(u("refresh"))">
</body></html>
"""

let app = NSApplication.shared   // WebKit needs the app set up to load anything
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 2000), styleMask: .borderless,
                      backing: .buffered, defer: false)

/// Shows `html` as HTMLMessageView does (its coordinator loads it and refuses navigation), in
/// a new view with its own throwaway store, so nothing carries over from an earlier load. Waits
/// for it and a few seconds more; the connections made.
@MainActor func load(_ html: String, skippingTrackersFor recipients: [String]? = nil, orElse blocked: String = "") -> [String] {
    let configuration = WKWebViewConfiguration()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.websiteDataStore = .nonPersistent()
    let webView = WKWebView(frame: window.frame, configuration: configuration)
    let coordinator = HTMLMessageView.Coordinator()
    webView.navigationDelegate = coordinator
    window.contentView = webView
    connections = []
    coordinator.load(html, in: webView, skippingTrackersFor: recipients, orElse: blocked)
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    while webView.isLoading { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    RunLoop.main.run(until: Date().addingTimeInterval(4))   // past the listener's 2-second wait on a silent connection
    coordinator.stopWatching()
    return connections
}

// Top-level code runs on the main thread; WebKit and the coordinator want to know it.
MainActor.assumeIsolated {
    // First, that this test can see a load at all: with remote content allowed, the picture loads.
    guard load(HTMLPage.make("<img src=\"\(u("control"))\">", allowRemoteContent: true)).contains(where: { $0.contains("/control") }) else {
        print("FAIL the test couldn't see an allowed picture load, so it can't tell whether blocking works")
        exit(1)
    }

    var failed = false
    let reached = load(HTMLPage.make(message, allowRemoteContent: false))
    if reached.isEmpty {
        print("ok   nothing reached the network with remote content blocked")
    } else {
        print("FAIL with remote content blocked, the message reached the network:")
        Set(reached).sorted().forEach { print("     " + $0) }
        failed = true
    }

    // Load pictures, but skip trackers (ImageTrackers.swift): the HTML rewrite, then WebKit's rules
    // for whatever the rewrite reads differently. Every address here is shaped like a tracker's or
    // carries your address, except one ordinary picture, which must still load.
    let me = "victim@example.com"
    let t = { (tag: String) in u("track/open/" + tag) }
    let base64 = Data(me.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
    let trackers = """
    <img src="\(u("logo.png"))" width="120" height="40">
    <img src="\(t("img"))"><img/src="\(t("img-slash"))"><img src=" \(t("img-leading-space"))">
    <img src="&#104;ttp://127.0.0.1:\(port)/track/open/img-entity">
    <IMG
    SRC="\(t("img-newline"))">
    <input type="image" src="\(t("input-image"))"><video poster="\(t("video-poster"))"></video>
    <svg><image href="\(t("svg-image"))" width="9" height="9"/></svg>
    <link rel="preload" href="\(t("preload"))" as="image">
    <picture><source srcset="\(t("picture-source"))"><img src="data:,"></picture>
    <div style="background-image:image-set('\(t("image-set"))' 1x)">x</div>
    <div style="background-image:u\\72l('\(t("css-escape"))')">x</div>
    <table background=" \(t("table-background"))"><tr><td>x</td></tr></table>
    <img src="\(u("pixel.gif"))"><img src="\(u("news?track=1"))">
    <img src="\(u("hello?u=victim%40example.com"))"><img src="\(u("hello/" + base64))">
    <base href="\(u("track/open/"))"><img src="relative-to-base">
    """
    let filtered = ImageTrackers.filter(trackers, recipients: [me]).html
    let skipped = load(HTMLPage.make(filtered, allowRemoteContent: true, imagesOnly: true), skippingTrackersFor: [me],
                       orElse: HTMLPage.make(filtered, allowRemoteContent: false))
    let leaked = skipped.filter { !$0.contains("/logo.png") }
    if !skipped.contains(where: { $0.contains("/logo.png") }) {
        print("FAIL skipping trackers, the ordinary picture didn't load\(skipped.isEmpty ? " (nothing did: were the rules compiled?)" : "")")
        failed = true
    } else if !leaked.isEmpty {
        print("FAIL skipping trackers, trackers still reached the network:")
        Set(leaked).sorted().forEach { print("     " + $0) }
        failed = true
    } else {
        print("ok   skipping trackers: the ordinary picture loaded, no tracker did")
    }
    // Scripts: XSS payloads that would each reach the listener at /xss-… only if their code ran.
    // Remote pictures are allowed here, so a picture alone could load; only running code would
    // ask for the /xss- addresses. HTMLPage.make cleans (HTMLSanitizer.swift), JavaScript is off,
    // and the policy has script-src 'none': three layers, all tested together.
    let x = { (tag: String) in "new Image().src='\(u("xss-" + tag))'" }
    let payloads = """
    <script>\(x("script"))</script>
    <img src="nowhere.png" onerror="\(x("onerror"))">
    <img src=nowhere.png onerror=\(x("onerror-unquoted"))>
    <body onload="\(x("body-onload"))">
    <svg onload="\(x("svg-onload"))"></svg>
    <svg><script>\(x("svg-script"))</script></svg>
    <details open ontoggle="\(x("ontoggle"))">x</details>
    <iframe srcdoc="<script>\(x("srcdoc"))</script>"></iframe>
    <iframe src="javascript:\(x("iframe-javascript"))"></iframe>
    <object data="data:text/html,<script>\(x("object"))</script>"></object>
    <embed src="data:text/html,<script>\(x("embed"))</script>">
    <meta http-equiv="refresh" content="0;url=javascript:\(x("refresh"))">
    <scr<script>ipt>\(x("split"))</scr</script>ipt>
    <img src="x" alt=">" onerror="\(x("quoted-gt"))">
    <style>@import url("javascript:\(x("css-import"))");</style>
    <div style="background:url(javascript:\(x("style-url")))">x</div>
    <video><source onerror="\(x("source-onerror"))"></video>
    <input autofocus onfocus="\(x("onfocus"))">
    """
    let ran = load(HTMLPage.make(payloads, allowRemoteContent: true)).filter { $0.contains("/xss-") }
    if ran.isEmpty {
        print("ok   no XSS payload ran (\(payloads.split(separator: "\n").count) tried, remote pictures allowed)")
    } else {
        print("FAIL XSS payloads ran:")
        Set(ran).sorted().forEach { print("     " + $0) }
        failed = true
    }
    exit(failed ? 1 : 0)
}
