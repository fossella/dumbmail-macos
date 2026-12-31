#!/bin/zsh
# Brings the string catalogs up to date with the code, as building in Xcode does, for builds
# made on the command line: builds into a scratch folder, then merges what the compiler found
# into Dumbmail/Localizable.xcstrings, Dumbmail/AppShortcuts.xcstrings (Siri phrases) and
# DumbmailWidgets/Localizable.xcstrings (strings no
# longer in the code are marked stale, not deleted).
#   zsh scripts/sync_strings.sh [scratch build folder]
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
ROOT=${0:A:h:h}
BUILD=${1:-$(mktemp -d)/build}
cd $ROOT
xcodebuild -project Dumbmail.xcodeproj -scheme Dumbmail -configuration Debug -derivedDataPath $BUILD build -quiet
INTER=$BUILD/Build/Intermediates.noindex/Dumbmail.build/Debug
sync() {   # catalog, target build folder
  local args=()
  for f in $2/Objects-normal/*/*.stringsdata(N); do
    args+=(--stringsdata $f)
  done
  xcrun xcstringstool sync $1 $args
  print "$1: $(python3 -c "import json,sys; print(len(json.load(open(sys.argv[1]))['strings']))" $1) strings"
}
sync Dumbmail/Localizable.xcstrings $INTER/Dumbmail.build
sync DumbmailWidgets/Localizable.xcstrings $INTER/DumbmailExtension.build
sync Dumbmail/AppShortcuts.xcstrings $INTER/Dumbmail.build
