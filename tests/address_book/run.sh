#!/bin/zsh
# PrivateAddressBook.swift built alone with SenderDetails.swift's model and the real
# Nickname.swift: what counts as an address, cleaning, adding a message's people (repeats,
# names, addresses already in), JSON, and the Address Book window's list (your contacts with
# every address, names by source, counts across accounts, you left out, not suggested).
#   zsh tests/address_book/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
APP=$HERE/../../Dumbmail
W=$(mktemp -d); trap 'rm -rf $W' EXIT
sed -n '1,/^\/\/ MARK: - Looking them up$/p' $APP/SenderDetails.swift | sed '$d' \
  | sed -e 's/^import SwiftUI$/import Foundation/' -e '/^import Contacts$/d' > $W/SenderDetails.swift
xcrun swiftc -swift-version 6 -default-isolation MainActor $W/SenderDetails.swift $APP/PrivateAddressBook.swift \
  $APP/Nickname.swift $APP/AddressPatterns.swift $HERE/../sender_details/stubs.swift $HERE/main.swift -o $W/abtest
$W/abtest
