#!/bin/zsh
# SMIME.swift on its own, against messages signed and encrypted here with openssl by a throwaway
# CA: detached and opaque signatures, tampering, another sender, LF endings, encrypted without
# the key, truncated and garbage input, ordinary mail; then signing and encrypting, checked by
# openssl. Nothing touches the Keychain.
#   zsh tests/smime/run.sh
set -e
# Xcode's Swift: the Command Line Tools' may be older than the app's language features.
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HERE=${0:A:h}
W=$(mktemp -d)
trap 'rm -rf $W' EXIT
cd $W
cat > ext.cnf <<'CNF'
[usr]
basicConstraints=CA:FALSE
keyUsage=digitalSignature,keyEncipherment
extendedKeyUsage=emailProtection
subjectAltName=email:ann@example.com
CNF
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 30 -subj "/CN=Test CA" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout ann.key -out ann.csr -subj "/CN=Ann Example/emailAddress=ann@example.com" 2>/dev/null
openssl x509 -req -in ann.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out ann.pem -days 30 -extfile ext.cnf -extensions usr 2>/dev/null
printf 'Content-Type: text/plain; charset=utf-8\r\n\r\nHello Bob,\r\nFrom the start of a line.\r\nCaf\xc3\xa9 at noon?\r\n' > part.eml
openssl smime -sign -signer ann.pem -inkey ann.key -certfile ca.pem -in part.eml -binary -from ann@example.com -to bob@example.com -subject "Signed hello" -out signed.eml
openssl smime -sign -signer ann.pem -inkey ann.key -in part.eml -binary -nodetach -from ann@example.com -to bob@example.com -subject "Opaque hello" -out opaque.eml
# A certificate with a 1024-bit RSA key, too short to encrypt to or sign with.
openssl req -newkey rsa:1024 -nodes -keyout weak.key -out weak.csr -subj "/CN=Weak Example/emailAddress=ann@example.com" 2>/dev/null
openssl x509 -req -in weak.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out weak.pem -outform DER -days 30 -extfile ext.cnf -extensions usr 2>/dev/null
# Elliptic-curve certificates on each curve, to encrypt to (ECDH, RFC 5753).
for curve in P-256 P-384 P-521; do
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:$curve -nodes -keyout ec$curve.key -out ec$curve.csr -subj "/CN=EC Example/emailAddress=ann@example.com" 2>/dev/null
  openssl x509 -req -in ec$curve.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out ec$curve.pem -days 30 -extfile ext.cnf -extensions usr 2>/dev/null
  openssl x509 -in ec$curve.pem -outform DER -out ec$curve.der
done
openssl smime -encrypt -aes256 -in part.eml -binary -from ann@example.com -to bob@example.com -subject "Secret hello" -out encrypted.eml ann.pem
xcrun swiftc -O $HERE/../../Dumbmail/SMIME.swift $HERE/main.swift -o smimetest
./smimetest $W
# Sending: SMIME.secure, checked by openssl and by SMIME.unwrap (an in-memory .p12).
openssl pkcs12 -export -inkey ann.key -in ann.pem -certfile ca.pem -name ann \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -passout pass:test -out ann.p12
mkdir -p send && cp $HERE/send_main.swift send/main.swift   # top-level code lives in main.swift
xcrun swiftc -O $HERE/../../Dumbmail/SMIME.swift send/main.swift -o sendtest
./sendtest $W
