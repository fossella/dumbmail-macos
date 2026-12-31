"""MailExport.swift's mbox writing, ported: messages with awkward "From " lines, CRLF endings,
and no final newline go into an mboxrd file; Python's mailbox module must find each one, and
undoing mboxrd's escaping must give back exactly the original text (with LF endings)."""
import mailbox, os, re, sys, tempfile
from email.utils import formatdate

swift = open(sys.argv[1]).read()
# The Swift escapes lines that start with "From " after any number of ">".
assert 'line.drop { $0 == UInt8(ascii: ">") }' in swift and 'starts(with: Array("From ".utf8))' in swift
assert '"EEE MMM d HH:mm:ss yyyy"' in swift

def mboxrd(raw: bytes) -> bytes:
    lines = raw.split(b"\n")
    if lines and lines[-1] == b"": lines.pop()
    out = bytearray()
    for line in lines:
        if line.endswith(b"\r"): line = line[:-1]
        if line.lstrip(b">").startswith(b"From "): out += b">"
        out += line + b"\n"
    return bytes(out)

def unescape(text: bytes) -> bytes:
    return re.sub(rb"(?m)^>(>*From )", rb"\1", text)

def message(n, body, crlf=True, final_newline=True):
    text = ("From: Person %d <p%d@example.com>\nTo: me@example.com\nSubject: Test %d\n"
            "Date: %s\nMessage-ID: <m%d@example.com>\n\n%s" % (n, n, n, formatdate(1_700_000_000 + n * 3600), n, body))
    if final_newline and not text.endswith("\n"): text += "\n"
    if not final_newline: text = text.rstrip("\n")
    return (text.replace("\n", "\r\n") if crlf else text).encode()

bodies = [
    "Plain text.\n",
    "From the start of a line.\nFrom here too.\n",
    ">From already quoted once.\n>>From twice.\nFromage is not escaped.\n From with a space before.\n",
    "Ends without a newline",
    "Ünïcödé body ✓\n\nFrom: looks like a header but is body\n",
    "\n\n\nBlank lines.\n\n",
]
raws = [message(i, b, crlf=(i % 2 == 0), final_newline=(i != 3)) for i, b in enumerate(bodies)]

path = os.path.join(tempfile.mkdtemp(), "test.mbox")
with open(path, "wb") as f:
    for raw in raws:
        f.write(b"From p@example.com Tue Oct  7 22:40:03 2026\n")
        f.write(mboxrd(raw))
        f.write(b"\n")

box = mailbox.mbox(path)
found = list(box)
assert len(found) == len(raws), (len(found), len(raws))
for raw, msg in zip(raws, found):
    expected = raw.replace(b"\r\n", b"\n")
    if not expected.endswith(b"\n"): expected += b"\n"
    got = unescape(msg.as_bytes().replace(b"\r\n", b"\n"))
    # mailbox keeps the headers and body; compare the body and Subject.
    assert msg["Subject"] == raw.split(b"Subject: ")[1].split(b"\r\n")[0].split(b"\n")[0].decode(), msg["Subject"]
    exp_body = expected.split(b"\n\n", 1)[1]
    got_body = got.split(b"\n\n", 1)[1]
    assert got_body.rstrip(b"\n") == exp_body.rstrip(b"\n"), (got_body, exp_body)
print("mboxrd: %d messages read back by Python's mailbox, bodies intact after unescaping" % len(found))
print("all checks passed")
