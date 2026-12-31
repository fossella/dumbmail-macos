#!/bin/zsh
# Cleaner.swift's rules: which group realistic mail falls in, what's never proposed, ages,
# attachments, Gmail's two copies, and the order of senders. Built with MailBundle.swift's
# guessing (up to BundlePeople) and MessageSummary.swift.
#   zsh tests/cleaner/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
APP=$HERE/../../Dumbmail
W=$(mktemp -d); trap 'rm -rf $W' EXIT
# MailBundle.swift without its main-window parts (from BundlePeople on).
sed -n '1,/^@MainActor$/p' $APP/MailBundle.swift | sed '$d' | sed 's/^import SwiftUI$/import Foundation/' > $W/MailBundle.swift
cp $HERE/main_test.swift $W/main.swift
xcrun swiftc -O $APP/Cleaner.swift $APP/MessageSummary.swift $W/MailBundle.swift $APP/WordLists.swift $HERE/stubs.swift $W/main.swift -o $W/cleanertest
$W/cleanertest
