#!/bin/zsh
# The word lists you can edit (WordLists.swift): terms as typed made into what's matched,
# edited lists kept and restored, and the bundle guesses (MailBundle.swift up to BundlePeople)
# and the tone check (ToneCheck.swift) following edited lists. Stores in a preferences suite
# of its own, removed afterwards; your settings aren't touched.
#   zsh tests/wordlists/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
APP=$HERE/../../Dumbmail
W=$(mktemp -d); trap 'rm -rf $W' EXIT
# MailBundle.swift without its main-window parts (from BundlePeople on).
sed -n '1,/^@MainActor$/p' $APP/MailBundle.swift | sed '$d' | sed 's/^import SwiftUI$/import Foundation/' > $W/MailBundle.swift
cp $HERE/main_test.swift $W/main.swift
xcrun swiftc -O $APP/WordLists.swift $APP/ToneCheck.swift $APP/MessageSummary.swift $W/MailBundle.swift \
  $HERE/../cleaner/stubs.swift $W/main.swift -o $W/wordliststest
$W/wordliststest
