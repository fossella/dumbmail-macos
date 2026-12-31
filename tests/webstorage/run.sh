#!/bin/zsh
# The message view (HTMLMessageView) stores nothing in any browser storage: localStorage,
# sessionStorage, IndexedDB, cookies, Cache Storage, Web SQL, service workers, OPFS; and its
# data store keeps nothing. Checked in a real WKWebView, set up as the app sets it up.
#   zsh tests/webstorage/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
W=$(mktemp -d); trap 'rm -rf $W' EXIT
cp $HERE/main_test.swift $W/main.swift
cat > $W/stubs.swift <<'STUB'
import AppKit
@MainActor final class ReaderScroller {
    enum Amount { case line(Int), page(Int), end(Int) }
    var scroll: (@MainActor (Amount) async -> Bool)?
    static func script(for amount: Amount) -> String { "" }
}
STUB
xcrun swiftc -O $HERE/../../Dumbmail/HTMLPage.swift $HERE/../../Dumbmail/HTMLSanitizer.swift $HERE/../../Dumbmail/ImageTrackers.swift $W/stubs.swift $W/main.swift -o $W/webstoragetest
$W/webstoragetest
