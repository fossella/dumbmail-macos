#!/bin/zsh
# MakeNickname.swift's model (up to "The sheet") built alone with the real Nickname.swift and
# AddressPatterns.swift: the name it suggests, the addresses written out, a new nickname,
# adding to one that exists (any case, no repeats), and which nicknames name an address.
#   zsh tests/make_nickname/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
APP=$HERE/../../Dumbmail
W=$(mktemp -d); trap 'rm -rf $W' EXIT
sed -n '1,/^\/\/ MARK: - The sheet$/p' $APP/MakeNickname.swift | sed '$d' \
  | sed -e 's/^import SwiftUI$/import Foundation/' > $W/MakeNickname.swift
xcrun swiftc -swift-version 6 -default-isolation MainActor $W/MakeNickname.swift $APP/Nickname.swift $APP/AddressPatterns.swift \
  $HERE/../sender_details/stubs.swift $HERE/main.swift -o $W/nicktest
$W/nicktest
