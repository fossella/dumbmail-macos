#!/bin/zsh
# SenderDetails.swift's model (up to "Looking them up") built alone with the real Nickname.swift
# and PrivateAddressBook.swift: yours first,
# whose name wins, other addresses, which address books (nicknames inside nicknames too),
# accounts without mail left out, your own address, and the card's wording.
#   zsh tests/sender_details/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
APP=$HERE/../../Dumbmail
W=$(mktemp -d); trap 'rm -rf $W' EXIT
sed -n '1,/^\/\/ MARK: - Looking them up$/p' $APP/SenderDetails.swift | sed '$d' \
  | sed -e 's/^import SwiftUI$/import Foundation/' -e '/^import Contacts$/d' > $W/SenderDetails.swift
xcrun swiftc -swift-version 6 -default-isolation MainActor $W/SenderDetails.swift $APP/Nickname.swift $APP/PrivateAddressBook.swift $APP/AddressPatterns.swift \
  $HERE/stubs.swift $HERE/main.swift -o $W/sendertest
$W/sendertest
