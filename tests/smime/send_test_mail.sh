#!/bin/zsh
# Sends S/MIME test mail to the GreenMail test server (localhost:3025, test@localhost):
# signed by ann@example.com, encrypted to test@localhost, and both. Leaves test-localhost.p12
# (password: dumbmail) in tests/smime/out: double-click it to put test@localhost's key in your
# Keychain so Dumbmail can decrypt; delete it from Keychain Access afterwards. Throwaway keys,
# made fresh each run by a throwaway CA your Mac doesn't trust (so signatures show as untrusted).
#   zsh tests/smime/send_test_mail.sh
set -e
OUT=${0:A:h}/out
rm -rf $OUT; mkdir -p $OUT; cd $OUT
cat > ext.cnf <<'CNF'
[ann]
basicConstraints=CA:FALSE
keyUsage=digitalSignature,keyEncipherment
extendedKeyUsage=emailProtection
subjectAltName=email:ann@example.com
[test]
basicConstraints=CA:FALSE
keyUsage=digitalSignature,keyEncipherment
extendedKeyUsage=emailProtection
subjectAltName=email:test@localhost
CNF
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 30 -subj "/CN=Dumbmail Test CA" 2>/dev/null
for who in ann test; do
  [ $who = ann ] && subj="/CN=Ann Example/emailAddress=ann@example.com" || subj="/CN=Test User/emailAddress=test@localhost"
  openssl req -newkey rsa:2048 -nodes -keyout $who.key -out $who.csr -subj "$subj" 2>/dev/null
  openssl x509 -req -in $who.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out $who.pem -days 30 -extfile ext.cnf -extensions $who 2>/dev/null
done
# Keychain-friendly .p12 (older algorithms macOS imports).
openssl pkcs12 -export -inkey test.key -in test.pem -certfile ca.pem -name "Dumbmail test (test@localhost)" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -passout pass:dumbmail -out test-localhost.p12
printf 'Content-Type: text/plain; charset=utf-8\r\n\r\nHello,\r\nThis is an S/MIME test from Ann.\r\nCaf\xc3\xa9 at noon?\r\n' > part.eml
openssl smime -sign -signer ann.pem -inkey ann.key -certfile ca.pem -in part.eml -binary \
  -from "Ann Example <ann@example.com>" -to test@localhost -subject "S/MIME test: signed" -out 1-signed.eml
openssl smime -encrypt -aes256 -in part.eml -binary \
  -from "Ann Example <ann@example.com>" -to test@localhost -subject "S/MIME test: encrypted" -out 2-encrypted.eml test.pem
openssl smime -sign -signer ann.pem -inkey ann.key -certfile ca.pem -in part.eml -binary -out inner.eml
openssl smime -encrypt -aes256 -in inner.eml -binary \
  -from "Ann Example <ann@example.com>" -to test@localhost -subject "S/MIME test: signed and encrypted" -out 3-both.eml test.pem
python3 -I - <<'PY'
import smtplib, glob
with smtplib.SMTP("localhost", 3025) as s:
    for path in sorted(glob.glob("[123]-*.eml")):
        data = open(path, "rb").read().replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")
        s.sendmail("ann@example.com", ["test@localhost"], data)
        print("sent", path)
PY
rm -f *.key *.csr *.srl
echo "Now double-click $OUT/test-localhost.p12 (password: dumbmail) to add test@localhost's key to your Keychain."
