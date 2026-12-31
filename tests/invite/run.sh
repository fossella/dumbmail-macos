#!/bin/zsh
# CalendarInvite.swift: invitations read from Google- and Outlook-style mail; the .ics leaves the attachments.
#   zsh tests/invite/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
D=$HERE/../../Dumbmail
W=$(mktemp -d); trap 'rm -rf $W' EXIT
cp $HERE/main_test.swift $W/main.swift
xcrun swiftc -O $D/MessageParser.swift $D/CalendarInvite.swift $D/HTMLText.swift $D/MailingList.swift $D/Brand.swift \
    $HERE/stubs.swift $W/main.swift -o $W/invitetest
$W/invitetest
