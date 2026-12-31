#!/bin/zsh
# PGP.swift and SMIME.swift with the real GopenPGP framework (PGPKit; build it with PGP/build.sh)
# and an in-memory Keychain: learning keys from Autocrypt, PGP/MIME signed and encrypted mail,
# inline PGP (signed in the clear by GnuPG, if it's installed), tampering, unknown signers, no
# key here; and sending (PGPSend.swift): PGP/MIME signed and encrypted, Autocrypt, Web Key
# Directory names. Uses this user's preferences domain for the test's key lists, and clears
# them after.
#   zsh tests/pgp/run.sh
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
FW=$HERE/../../PGPKit/DumbmailPGP.xcframework/macos-arm64_x86_64
W=$(mktemp -d); trap 'rm -rf $W' EXIT
cp $HERE/main_test.swift $W/main.swift
xcrun swiftc -O -F $FW -framework DumbmailPGP -lresolv $HERE/../../Dumbmail/SMIME.swift $HERE/../../Dumbmail/PGP.swift $HERE/../../Dumbmail/PGPSend.swift $HERE/stubs.swift $W/main.swift -o $W/pgptest
$W/pgptest
# Interop with PGPy (pip install pgpy standard-imghdr; skipped if it isn't there).
PY=${PGPY_PYTHON:-python3}
if $PY -c "import pgpy" 2>/dev/null; then
  mkdir -p $W/interop $W/i && cp $HERE/interop_main.swift $W/i/main.swift
  xcrun swiftc -O -F $FW -framework DumbmailPGP -lresolv $HERE/../../Dumbmail/SMIME.swift $HERE/../../Dumbmail/PGP.swift $HERE/../../Dumbmail/PGPSend.swift $HERE/stubs.swift $W/i/main.swift -o $W/interop-test
  $W/interop-test emit $W/interop >/dev/null
  $PY $HERE/interop.py $W/interop
  $W/interop-test check $W/interop
else
  echo "(PGPy not installed: interop checks skipped)"
fi
