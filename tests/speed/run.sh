#!/bin/zsh
# The speed pass (October 26): MessageThread.swift (up to "In the main window") and
# MailBundle.swift (up to BundlePeople) built optimized, then (1) the quick paths checked
# against the slow ones on 20,000 subjects (baseSubject, words, whole-word and part matching),
# (2) the kept conversations (ThreadCache) checked to give what working them out again gives,
# after reading, flagging and labeling, and (3) timings printed for 10,000 to 100,000
# messages, failing only if something is far slower than it was when this was written.
#   zsh tests/speed/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
APP=$HERE/../../Dumbmail
W=$(mktemp -d); trap 'rm -rf $W' EXIT
sed -n '1,/^\/\/ MARK: - In the main window$/p' $APP/MessageThread.swift | sed '$d' | sed 's/^import SwiftUI$/import Foundation/' > $W/Thread.swift
sed -n '1,/^\/\/\/ People you.ve written to/p' $APP/MailBundle.swift | sed '$d' | sed 's/^import SwiftUI$/import Foundation/' > $W/Bundle.swift
sed -n '1,/^struct ColumnHeaderRow/p' $APP/ListColumns.swift | sed '$d' | sed 's/^import SwiftUI$/import Foundation/; /^import AppKit$/d' > $W/Columns.swift
xcrun swiftc -O -swift-version 6 -default-isolation MainActor $W/Thread.swift $W/Bundle.swift $W/Columns.swift \
  $APP/MessageSummary.swift $APP/WordLists.swift $HERE/stubs.swift $HERE/main.swift -o $W/speedtest
$W/speedtest
