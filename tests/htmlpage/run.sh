#!/bin/zsh
# HTMLPage.swift: a message with remote content blocked reaches no server (images, CSS, fonts,
# preconnect, prefetch, media, frames, refresh...), and skipping trackers (ImageTrackers.swift)
# loads ordinary pictures but no tracker, however the HTML asks; checked in a real WKWebView.
#   zsh tests/htmlpage/run.sh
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
xcrun swiftc -O $HERE/../../Dumbmail/HTMLPage.swift $HERE/../../Dumbmail/HTMLSanitizer.swift $HERE/../../Dumbmail/ImageTrackers.swift $W/stubs.swift $W/main.swift -o $W/htmlpagetest
$W/htmlpagetest
