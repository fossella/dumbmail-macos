#!/bin/zsh
# RichText.swift's formatting commands on an offscreen NSTextView, its HTML and plain text, and
# replies to someone else's HTML quoted with their formatting (HTMLText.swift).
#   zsh tests/richtext/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
W=$(mktemp -d); trap 'rm -rf $W' EXIT
cp $HERE/main_test.swift $W/main.swift
xcrun swiftc -O $HERE/../../Dumbmail/RichText.swift $HERE/../../Dumbmail/HTMLText.swift $HERE/stubs.swift $W/main.swift -o $W/richtest
$W/richtest
