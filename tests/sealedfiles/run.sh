#!/bin/zsh
# SealedFiles.swift on its own (stubs.swift stands in for the setting, the Keychain, and the
# folders): Send Later's and failed sends' files sealed when mail on this Mac is encrypted.
#   zsh tests/sealedfiles/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
W=$(mktemp -d)
trap 'rm -rf $W' EXIT
xcrun swiftc $HERE/../../Dumbmail/SealedFiles.swift $HERE/stubs.swift $HERE/main.swift -o $W/sealedtest
$W/sealedtest $W
