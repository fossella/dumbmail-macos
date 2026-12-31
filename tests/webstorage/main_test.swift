import AppKit
import WebKit

// Browser storage in the message view (HTMLMessageView, the app's only web view), set up as the
// app sets it up. A message tries to store a token in every browser storage mechanism; then
// each mechanism is asked, from inside the page, what it holds and whether it can be written,
// and the view's data store is asked what it kept. A control page with an ordinary web origin
// shows the same probe does find storage where storage exists.
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless,
                      backing: .buffered, defer: false)

/// Asked of the page in its own script world, as the page's own script would ask.
let probe = """
const out = {};
out.origin = self.origin; out.secureContext = String(self.isSecureContext);
async function tryIt(name, f) { try { out[name] = String(await f()); } catch (e) { out[name] = 'refused (' + e.name + ')'; } }
await tryIt('localStorage', () => { const had = localStorage.length; localStorage.setItem('t', 'x'); return 'writable (held ' + had + ' items before)'; });
await tryIt('sessionStorage', () => { const had = sessionStorage.length; sessionStorage.setItem('t', 'x'); return 'writable (held ' + had + ' items before)'; });
await tryIt('IndexedDB', () => new Promise((ok, no) => {
    if (!self.indexedDB) return ok('not available');
    const r = indexedDB.open('probe'); r.onsuccess = () => ok('writable'); r.onerror = () => no(r.error || {name: 'error'}); }));
await tryIt('cookies (document.cookie)', () => { const had = document.cookie; document.cookie = 't=x'; return document.cookie ? 'writable (held "' + had + '" before)' : 'nothing kept'; });
await tryIt('Cache Storage', () => self.caches ? caches.keys().then(k => 'available, ' + k.length + ' caches') : 'not available');
await tryIt('Web SQL', () => self.openDatabase ? 'available' : 'not available');
await tryIt('Service workers', () => navigator.serviceWorker ? 'available' : 'not available');
await tryIt('Storage buckets / OPFS', () => navigator.storage && navigator.storage.getDirectory ? navigator.storage.getDirectory().then(() => 'available') : 'not available');
return JSON.stringify(out);
"""

/// The message: every way a message could try to store something.
let message = """
<meta http-equiv="set-cookie" content="token=dm-canary; path=/">
<script>localStorage.setItem('token','dm-canary'); sessionStorage.setItem('token','dm-canary');
indexedDB.open('dm').onupgradeneeded = e => e.target.result.createObjectStore('t').put('dm-canary', 'token');
document.cookie = 'token=dm-canary'; caches.open('dm').then(c => c.put('/t', new Response('dm-canary')));
navigator.serviceWorker.register('sw.js');</script>
<img src="x" onerror="localStorage.setItem('token','dm-canary')">
<p>Hello</p>
"""

@MainActor func show(_ page: String, baseURL: URL?, javaScript: Bool) -> (WKWebView, [String: String]) {
    let configuration = WKWebViewConfiguration()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = javaScript
    configuration.websiteDataStore = .nonPersistent()
    let webView = WKWebView(frame: window.frame, configuration: configuration)
    window.contentView = webView
    webView.loadHTMLString(page, baseURL: baseURL)
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    while webView.isLoading { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    var result: [String: String]?
    webView.callAsyncJavaScript(probe, arguments: [:], in: nil, in: .page) { outcome in
        switch outcome {
        case .success(let value): result = (try? JSONSerialization.jsonObject(with: Data((value as? String ?? "{}").utf8))) as? [String: String]
        case .failure(let error): result = ["probe": "failed: \(error)"]
        }
    }
    while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    return (webView, result!)
}

@MainActor func kept(by webView: WKWebView) -> (records: [WKWebsiteDataRecord], cookies: [HTTPCookie]) {
    var records: [WKWebsiteDataRecord]?
    var cookies: [HTTPCookie]?
    let store = webView.configuration.websiteDataStore
    store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records = $0 }
    store.httpCookieStore.getAllCookies { cookies = $0 }
    while records == nil || cookies == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    return (records!, cookies!)
}

let order = ["origin", "secureContext", "localStorage", "sessionStorage", "IndexedDB", "cookies (document.cookie)",
             "Cache Storage", "Web SQL", "Service workers", "Storage buckets / OPFS"]

MainActor.assumeIsolated {
    var failed = false
    func report(_ title: String, _ found: [String: String]) {
        print(title)
        for key in order { print("  \(key.padding(toLength: 26, withPad: " ", startingAt: 0)) \(found[key] ?? "-")") }
        if let problem = found["probe"] { print("  \(problem)") }
    }

    // Control: an ordinary web page with scripts on. The probe must find storage writable here,
    // or it can't tell anything.
    let (control, controlFound) = show("<p>control</p>", baseURL: URL(string: "https://control.test/"), javaScript: true)
    report("Control: an ordinary web page (https origin, scripts on)", controlFound)
    if controlFound["localStorage"]?.hasPrefix("writable") != true || controlFound["sessionStorage"]?.hasPrefix("writable") != true {
        print("FAIL the probe found no storage even in an ordinary page, so it proves nothing"); exit(1)
    }
    _ = control

    // The message view, set up as HTMLMessageView sets it up.
    let (view, found) = show(HTMLPage.make(message, allowRemoteContent: true), baseURL: nil, javaScript: false)
    print("")
    report("dumbmail's message view (a message that tries to store a token everywhere)", found)
    for key in order.dropFirst(2) where found[key]?.hasPrefix("writable") == true || found[key]?.hasPrefix("available, ") == true {
        print("FAIL \(key) can be written"); failed = true
    }
    if let held = found["localStorage"], held.contains("held") && !held.contains("held 0") { print("FAIL localStorage held something"); failed = true }
    if found["cookies (document.cookie)"]?.contains("dm-canary") == true { print("FAIL the cookie was set"); failed = true }

    let store = view.configuration.websiteDataStore
    let (records, cookies) = kept(by: view)
    print("")
    print("The view's data store: persistent = \(store.isPersistent)")
    print("  website data records:  \(records.count)\(records.isEmpty ? "" : " " + records.map { "\($0.displayName): \($0.dataTypes.sorted())" }.joined(separator: ", "))")
    print("  cookies:               \(cookies.count)")
    if store.isPersistent { print("FAIL the store is kept on disk"); failed = true }
    if !records.isEmpty || !cookies.isEmpty { print("FAIL the store holds data"); failed = true }

    print("")
    print(failed ? "FAIL" : "ok   nothing stored in any browser storage, and nothing kept by the view's store")
    exit(failed ? 1 : 0)
}
