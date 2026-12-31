#!/bin/zsh
# MailSession.swift (the real one, with stubs.swift for the rest of the app) against a fake
# server whose first connection never greets and whose second never answers the login: each
# attempt is given up after the connect limit (shortened to 2 s) and a fresh one takes over, a
# job queued meanwhile runs on the connection that works, and the abandoned ones never claim
# to be connected.
#   zsh tests/session_connect/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
W=$(mktemp -d)
trap 'rm -rf $W' EXIT
swift build --package-path $HERE --scratch-path $W/build -c release -Xswiftc -suppress-warnings 2>&1 | grep -E "error:" || true
$W/build/release/sessiontest
