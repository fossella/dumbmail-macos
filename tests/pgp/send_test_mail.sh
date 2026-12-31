#!/bin/zsh
# Sends PGP test mail to the GreenMail test server (localhost:3025, test@localhost) from a
# throwaway "Ann": signed (her key offered in an Autocrypt header), encrypted to your key and
# signed, and inline-encrypted. First, in Dumbmail: Settings ▸ Privacy ▸ PGP ▸ Create Key… for
# test@localhost, then Export… its public key; give that file here:
#   zsh tests/pgp/send_test_mail.sh ~/Desktop/test@localhost\ public\ key.asc
set -e
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
KEY=${1:?give the exported public key file}
FW=$HERE/../../PGPKit/DumbmailPGP.xcframework/macos-arm64_x86_64
W=$(mktemp -d); trap 'rm -rf $W' EXIT
mkdir -p $W/s && cp $HERE/send_main.swift $W/s/main.swift
xcrun swiftc -O -F $FW -framework DumbmailPGP -lresolv $HERE/../../Dumbmail/SMIME.swift $HERE/../../Dumbmail/PGP.swift $HERE/stubs.swift $W/s/main.swift -o $W/send
$W/send $KEY $W
python3 -I - $W <<'PY'
import smtplib, glob, sys
with smtplib.SMTP("localhost", 3025) as s:
    for path in sorted(glob.glob(sys.argv[1] + "/[123]-*.eml")):
        s.sendmail("ann@example.com", ["test@localhost"], open(path, "rb").read())
        print("sent", path.rsplit("/", 1)[-1])
PY
