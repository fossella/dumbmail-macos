#!/bin/zsh
# Identity.swift's choice of who answers a message (exactMatch, replying, deliveredTo) built
# alone with stand-in accounts: To and Cc first, then the delivery headers, the arriving
# account before the others, and the arriving account's own identity when nothing matches.
#   zsh tests/reply_identity/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
APP=$HERE/../../Dumbmail
W=$(mktemp -d); trap 'rm -rf $W' EXIT
{ echo 'import Foundation'; echo 'nonisolated enum Identities {'
  sed -n '/static func exactMatch(for/,/^    \/\/\/ The identity a saved draft/p' $APP/Identity.swift | sed '$d'
  echo '}'; } > $W/Identities.swift
xcrun swiftc -swift-version 6 -default-isolation MainActor $W/Identities.swift $HERE/stubs.swift $HERE/main.swift -o $W/replytest
$W/replytest
