#!/bin/zsh
# HTMLSanitizer.swift on its own: XSS vectors (OWASP's filter evasion cheat sheet and more) are
# cleaned of everything that could run, and ordinary mail HTML comes through.
#   zsh tests/htmlsanitizer/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
W=$(mktemp -d)
trap 'rm -rf $W' EXIT
xcrun swiftc -O $HERE/../../Dumbmail/HTMLSanitizer.swift $HERE/main.swift -o $W/sanitizertest
$W/sanitizertest
