#!/bin/zsh
# Builds PGPKit/DumbmailPGP.xcframework: the Go wrapper (dumbmailpgp) around GopenPGP v2.11.1,
# for macOS (Apple Silicon and Intel), with gomobile pinned in go.mod (the gobind tool line).
# Needs Go (brew install go) and gomobile:
#   go install golang.org/x/mobile/cmd/gomobile@v0.0.0-20260908204917-8b95e45f8d3e
#   go install golang.org/x/mobile/cmd/gobind@v0.0.0-20260908204917-8b95e45f8d3e
#   zsh PGP/build.sh
set -e
cd ${0:A:h}
export PATH="$PATH:$(go env GOPATH)/bin"
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
# The app's minimum macOS, or the objects target the Mac building them (and won't load on older ones).
# After changing it, `go clean -cache` first, so nothing cached for the newer macOS is reused.
export MACOSX_DEPLOYMENT_TARGET=15.0
export CGO_CFLAGS="-mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
export CGO_LDFLAGS="-mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
go test ./...
rm -rf ../PGPKit/DumbmailPGP.xcframework
gomobile bind -target=macos -o ../PGPKit/DumbmailPGP.xcframework ./dumbmailpgp
echo "Built PGPKit/DumbmailPGP.xcframework"
