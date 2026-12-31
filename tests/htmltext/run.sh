#!/bin/zsh
# HTMLText.swift: HTML mail as text (whitespace, entities, hidden parts, tables, lists, quotes, links).
#   zsh tests/htmltext/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
W=$(mktemp -d); trap 'rm -rf $W' EXIT
cp $HERE/main_test.swift $W/main.swift
xcrun swiftc -O $HERE/../../Dumbmail/HTMLText.swift $W/main.swift -o $W/htmltest
$W/htmltest
