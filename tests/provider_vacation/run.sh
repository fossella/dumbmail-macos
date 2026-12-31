#!/bin/zsh
# ProviderVacation.swift built alone (with stubs.swift) and checked: Gmail's and Outlook's
# request bodies (start and end days, UTC for Graph, HTML escaping, on / off / scheduled /
# always), and reading their dates back. Run: zsh tests/provider_vacation/run.sh
set -e
here=${0:A:h}
out=$(mktemp -d)
DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} xcrun swiftc -swift-version 6 \
  -default-isolation MainActor -o $out/pvtest $here/stubs.swift $here/../../Dumbmail/ProviderVacation.swift $here/main.swift
$out/pvtest
