#!/bin/zsh
# TLS 1.2 or later for IMAP, SMTP and ManageSieve, never older, against local openssl servers
# offering only 1.0, only 1.1, only 1.2, then only 1.3. Needs Homebrew's openssl (which can still
# serve TLS 1.0 and 1.1).
#   zsh tests/tls/run.sh
# To see it fail without the patch (upstream swift-nio-imap's checkout):
#   IMAP_PACKAGE=<path to an upstream swift-nio-imap checkout> zsh tests/tls/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
W=$(mktemp -d)
trap 'rm -rf $W' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -keyout $W/key.pem -out $W/cert.pem -days 2 -subj "/CN=localhost" 2>/dev/null
swift build --package-path $HERE --scratch-path $W/build -c release 2>&1 | grep -E "error|warning: unre" || true
$W/build/release/tlstest $W/cert.pem $W/key.pem $W
