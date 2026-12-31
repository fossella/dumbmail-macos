#!/bin/zsh
# RedirectRequest.swift on its own: what the sign-in listener accepts as the browser's answer,
# including repeated and conflicting parameters (parameter pollution).
#   zsh tests/oauth/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
W=$(mktemp -d)
trap 'rm -rf $W' EXIT
xcrun swiftc -O $HERE/../../Dumbmail/RedirectRequest.swift $HERE/main.swift -o $W/oauthtest
$W/oauthtest
