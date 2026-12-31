"""PGPy's side: check what Dumbmail made, then make our own for Dumbmail to check."""
import sys, warnings
warnings.filterwarnings("ignore")
import pgpy
from pgpy.constants import PubKeyAlgorithm, KeyFlags, HashAlgorithm, SymmetricKeyAlgorithm, CompressionAlgorithm, EllipticCurveOID
d = sys.argv[1]
def key(name): return pgpy.PGPKey.from_file(f"{d}/{name}")[0]
ann_pub, bob_sec, bob_pub = key("ann.pub.asc"), key("bob.sec.asc"), key("bob.pub.asc")
data = open(f"{d}/data.txt", "rb").read()
sig = pgpy.PGPSignature.from_file(f"{d}/data.sig.asc")
ok = 0; failed = 0
def check(cond, what):
    global ok, failed
    print(("ok   " if cond else "FAIL ") + what); ok += cond; failed += (not cond)
check(bool(ann_pub.verify(data, sig)), "PGPy verifies our detached signature")
msg = pgpy.PGPMessage.from_file(f"{d}/msg.asc")
dec = bob_sec.decrypt(msg)
plain = bytes(dec.message) if isinstance(dec.message, (bytes, bytearray)) else dec.message.encode()
check(plain == data, "PGPy decrypts our message to Bob, byte for byte")
check(bool(ann_pub.verify(dec)), "PGPy verifies our signature inside it")
# Dumbmail's whole PGP/MIME messages (RFC 3156), taken apart by hand so the bytes are exact.
import re
def parts(raw):
    boundary = re.search(rb'boundary="([^"]+)"', raw).group(1)
    body = raw.split(b"\r\n\r\n", 1)[1]
    pieces = body.split(b"--" + boundary)
    # Between "--b" lines; the CRLF before each boundary belongs to the boundary.
    return [p[2:-2] if p.endswith(b"\r\n") else p[2:] for p in pieces[1:-1]]
signed = open(f"{d}/signed.eml", "rb").read()
first, second = parts(signed)
check(b"protocol=\"application/pgp-signature\"" in signed and b"micalg=\"pgp-sha" in signed, "signed mail: multipart/signed, pgp-signature, micalg")
sig_mime = pgpy.PGPSignature.from_blob(second.split(b"\r\n\r\n", 1)[1].decode())
check(bool(ann_pub.verify(first, sig_mime)), "PGPy verifies our PGP/MIME signature over the part, byte for byte")
check(not ann_pub.verify(first.replace(b"fine", b"FINE"), sig_mime), "and not when the part is changed")
encrypted = open(f"{d}/encrypted.eml", "rb").read()
version, payload = parts(encrypted)
check(b"application/pgp-encrypted" in version and b"Version: 1" in version, "encrypted mail: the version part")
inner = bob_sec.decrypt(pgpy.PGPMessage.from_blob(payload.split(b"\r\n\r\n", 1)[1].decode()))
inner_bytes = bytes(inner.message) if isinstance(inner.message, (bytes, bytearray)) else inner.message.encode()
check(inner_bytes.startswith(b"Content-Type: text/plain") and b"Interop mail =3D fine" in inner_bytes and b"Subject" not in inner_bytes,
      "PGPy decrypts our PGP/MIME mail: the content inside, the headers outside")
check(bool(ann_pub.verify(inner)), "and verifies the signature inside it")
# Ours for Dumbmail: an EdDSA key with an ECDH Curve25519 subkey.
py = pgpy.PGPKey.new(PubKeyAlgorithm.EdDSA, EllipticCurveOID.Ed25519)
uid = pgpy.PGPUID.new("Py", email="py@example.com")
py.add_uid(uid, usage={KeyFlags.Sign, KeyFlags.Certify}, hashes=[HashAlgorithm.SHA256],
           ciphers=[SymmetricKeyAlgorithm.AES256], compression=[CompressionAlgorithm.Uncompressed])
sub = pgpy.PGPKey.new(PubKeyAlgorithm.ECDH, EllipticCurveOID.Curve25519)
py.add_subkey(sub, usage={KeyFlags.EncryptCommunications, KeyFlags.EncryptStorage})
open(f"{d}/py.pub.asc", "w").write(str(py.pubkey))
theirs = b"Content-Type: text/plain\r\n\r\nFrom PGPy\r\n"
open(f"{d}/py-data.txt", "wb").write(theirs)
open(f"{d}/py.sig.asc", "w").write(str(py.sign(theirs)))
m = pgpy.PGPMessage.new(theirs)
m |= py.sign(m)
open(f"{d}/py-msg.asc", "w").write(str(bob_pub.encrypt(m)))
# A cleartext-signed mail (dash-escaped), sent quoted-printable as many mail apps do.
import quopri
c = pgpy.PGPMessage.new("Hello from PGPy,\n- a line starting with a dash\n5 = five\n", cleartext=True)
c |= py.sign(c)
armored = str(c).replace("\r\n", "\n").replace("\n", "\r\n")
body = quopri.encodestring(armored.encode()).decode()
open(f"{d}/py-cleartext.eml", "w", newline="").write(
    "From: Py <py@example.com>\r\nTo: bob@example.com\r\nSubject: Clear\r\nMIME-Version: 1.0\r\n"
    "Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n" + body)
check("- - a line" in str(c), "PGPy dash-escapes its cleartext")
sys.exit(1 if failed else 0)
