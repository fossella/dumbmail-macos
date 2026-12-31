#!/bin/zsh
# ProviderContacts.swift built alone (with stubs.swift) and checked: Google's connections and
# other contacts and Graph's contacts and folders decoded from answers shaped like the real ones,
# merging (one per address, saved over other, names, junk dropped), page tokens and folder ids
# escaped, a missing permission told from a switched-off API. Then sql_test.py runs SQL.swift's
# provider_contacts statements in SQLite. Run: zsh tests/provider_contacts/run.sh
set -e
here=${0:A:h}
out=$(mktemp -d)
DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} xcrun swiftc -swift-version 6 \
  -default-isolation MainActor -o $out/pctest $here/stubs.swift $here/../../Dumbmail/ProviderContacts.swift $here/main.swift
$out/pctest
python3 -I $here/sql_test.py $here/../../Dumbmail/SQL.swift
