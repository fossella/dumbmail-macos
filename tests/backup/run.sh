#!/bin/zsh
# Backup.swift (the backup's layout) built alone: folder and file names (safe, unique, the
# folder hierarchy kept), preferences to JSON and back (JSON settings readable, other data,
# dates, booleans, system keys left out), vCards (escaping, names, folding), and the README.
#   zsh tests/backup/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
APP=$HERE/../../Dumbmail
W=$(mktemp -d); trap 'rm -rf $W' EXIT
xcrun swiftc -swift-version 6 -default-isolation MainActor $APP/Backup.swift $HERE/main.swift -o $W/backuptest
$W/backuptest
