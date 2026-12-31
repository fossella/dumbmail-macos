"""A line-by-line port of the attachment code in MessageParser.swift (finding attached files,
decoding their names, making names safe) and of the BODYSTRUCTURE check in MailClient.swift,
tested against messages built with Python's own email package and by hand."""
import base64, quopri, re
from email.message import EmailMessage
from email.mime.multipart import MIMEMultipart
from email.mime.text import MIMEText
from email.mime.base import MIMEBase
from email.mime.image import MIMEImage
from email.mime.message import MIMEMessage
from email import encoders, policy

# ---------------- port of MessageParser ----------------
def parse_entity(text):
    if text.startswith("\n"): return {}, text[1:]
    i = text.find("\n\n")
    if i >= 0: header_block, body = text[:i], text[i+2:]
    else: header_block, body = text, ""
    unfolded = header_block.replace("\n ", " ").replace("\n\t", " ")
    headers = {}
    for line in unfolded.split("\n"):
        if ":" not in line: continue
        name, value = line.split(":", 1)
        name = name.strip().lower()
        if name not in headers: headers[name] = value.strip()
    return headers, body

def parse_content_type(value):
    if value is None: return "text/plain", {}
    pieces, cur, in_quotes, escaped = [], "", False, False
    for ch in value:
        if escaped: cur += ch; escaped = False; continue
        if ch == "\\" and in_quotes: cur += ch; escaped = True; continue
        if ch == '"': in_quotes = not in_quotes
        if ch == ";" and not in_quotes: pieces.append(cur); cur = ""
        else: cur += ch
    pieces.append(cur)
    typ = pieces[0].strip().lower()
    params = {}
    for piece in pieces[1:]:
        if "=" not in piece: continue
        k, v = piece.split("=", 1)
        k = k.strip().lower(); v = v.strip()
        if len(v) >= 2 and v.startswith('"') and v.endswith('"'): v = unescape_quoted(v[1:-1])
        params[k] = v
    return (typ or "text/plain"), params

def unescape_quoted(text):
    out, escaped = "", False
    for ch in text:
        if escaped: out += ch; escaped = False
        elif ch == "\\": escaped = True
        else: out += ch
    return out

def split_multipart(body, boundary):
    sections = ("\n" + body).split("\n--" + boundary)
    parts = []
    for section in sections[1:]:
        if section.startswith("--"): break
        nl = section.find("\n")
        if nl >= 0: parts.append(section[nl+1:])
    return parts

def decode_transfer_encoding(text, encoding):
    name = (encoding or "").strip().lower()
    if name == "base64":
        return base64.b64decode(re.sub(r"[^A-Za-z0-9+/=]", "", text) + "===")
    if name == "quoted-printable": return bytes(decode_qp(text))
    return text.encode("latin-1")

def decode_qp(text):
    out, i = [], 0
    while i < len(text):
        c = text[i]
        if c == "=":
            if i + 1 < len(text) and text[i+1] == "\n": i += 2; continue
            if i + 2 < len(text):
                try: out.append(int(text[i+1:i+3], 16)); i += 3; continue
                except ValueError: pass
        out.append(ord(c) & 0xFF); i += 1
    return out

def decode_charset(data, charset):
    name = (charset or "utf-8").strip().lower()
    for enc in (name, "utf-8", "latin-1"):
        try: return data.decode(enc)
        except (LookupError, UnicodeDecodeError): pass
    return ""

def decode_encoded_words(text):
    if "=?" not in text: return text
    collapsed = re.sub(r"\?=\s+=\?", "?==?", text)
    def repl(m):
        charset, mode, payload = m.group(1), m.group(2).lower(), m.group(3)
        data = base64.b64decode(payload + "===") if mode == "b" else bytes(decode_qp(payload.replace("_", " ")))
        return decode_charset(data, charset)
    return re.sub(r"=\?([^?]+)\?([bBqQ])\?([^?]*)\?=", repl, collapsed)

def is_attachment_disposition(headers):
    d = headers.get("content-disposition")
    return d is not None and parse_content_type(d)[0] == "attachment"

SIGNATURES = {"application/pkcs7-signature", "application/x-pkcs7-signature", "application/pgp-signature"}

def percent_decode(text):
    out, i = [], 0
    while i < len(text):
        if text[i] == "%" and i + 2 < len(text):
            try: out.append(int(text[i+1:i+3], 16)); i += 3; continue
            except ValueError: pass
        out.append(ord(text[i]) & 0xFF); i += 1
    return out

def decode_extended_value(value):
    parts = value.split("'", 2)
    if len(parts) != 3: return value
    return decode_charset(bytes(percent_decode(parts[2])), parts[0] or "us-ascii")

def parameter(name, params):
    if name + "*" in params: return decode_extended_value(params[name + "*"])
    pieces, index = [], 0
    while True:
        if f"{name}*{index}*" in params: pieces.append((params[f"{name}*{index}*"], True))
        elif f"{name}*{index}" in params: pieces.append((params[f"{name}*{index}"], False))
        else: break
        index += 1
    if pieces:
        charset, data = "utf-8", []
        for pos, (value, encoded) in enumerate(pieces):
            if encoded:
                if pos == 0:
                    parts = value.split("'", 2)
                    if len(parts) == 3:
                        if parts[0]: charset = parts[0]
                        value = parts[2]
                data += percent_decode(value)
            else:
                data += list(value.encode("latin-1"))
        return decode_charset(bytes(data), charset)
    if name in params:
        value = params[name]
        try: value = value.encode("latin-1").decode("utf-8")
        except UnicodeError: pass
        return decode_encoded_words(value)
    return None

EXT = {"application/pdf": "pdf", "image/png": "png", "application/octet-stream": None}
def safe_filename(name, mime, number):
    cleaned = re.sub(r"[/\\:\x00-\x1f\x7f]", "-", name or "").strip()
    while cleaned.startswith("."): cleaned = cleaned[1:]
    if len(cleaned) > 200:
        ext = cleaned.rsplit(".", 1)[1] if "." in cleaned else ""
        keep = 200 - (len(ext) + 1 if ext else 0)
        cleaned = cleaned[:keep] + ("." + ext if ext else "")
    if not cleaned:
        ext = EXT.get(mime)
        cleaned = f"Attachment {number}" + ("." + ext if ext else "")
    return cleaned

def find_part(headers, body, wanting):
    typ, params = parse_content_type(headers.get("content-type"))
    if typ.startswith("multipart/"):
        b = params.get("boundary")
        if not b: return None
        for part in split_multipart(body, b):
            h, pb = parse_entity(part)
            found = find_part(h, pb, wanting)
            if found is not None: return found
        return None
    if typ != wanting or is_attachment_disposition(headers): return None
    return decode_charset(decode_transfer_encoding(body, headers.get("content-transfer-encoding")), params.get("charset"))

def attachments(headers, body, html):
    found = []; state = {"plain": False, "html": False}
    def visit(headers, body):
        typ, params = parse_content_type(headers.get("content-type"))
        if typ.startswith("multipart/"):
            b = params.get("boundary")
            if not b: return
            for part in split_multipart(body, b):
                h, pb = parse_entity(part); visit(h, pb)
            return
        marked = is_attachment_disposition(headers)
        dparams = parse_content_type(headers.get("content-disposition") or "inline")[1]
        name = parameter("filename", dparams) or parameter("name", params)
        if not marked:
            if typ == "text/plain" and not state["plain"]: state["plain"] = True; return
            if typ == "text/html" and not state["html"]: state["html"] = True; return
            if typ.startswith("text/") and name is None: return
            if typ.startswith("image/") and "content-id" in headers and html is not None:
                cid = headers["content-id"].strip("<> \t")
                if cid and ("cid:" + cid).lower() in html.lower(): return
            if typ in SIGNATURES: return
        data = decode_transfer_encoding(body, headers.get("content-transfer-encoding"))
        suggested = name
        if suggested is None and typ == "message/rfc822":
            inner = parse_entity(data.decode("latin-1"))[0]
            subject = decode_encoded_words(inner.get("subject", ""))
            suggested = (subject or "Forwarded message") + ".eml"
        found.append((safe_filename(suggested, typ, len(found) + 1), typ, data))
    visit(headers, body)
    return found

def parse(raw: bytes):
    text = raw.decode("latin-1").replace("\r\n", "\n")
    headers, body = parse_entity(text)
    html = find_part(headers, body, "text/html")
    return find_part(headers, body, "text/plain"), html, attachments(headers, body, html)

def wire(msg):           # what an IMAP server hands over: CRLF line endings
    return msg.as_bytes(policy=policy.SMTP)

# ---------------- scenarios ----------------
PDF = b"%PDF-1.4\n" + bytes(range(256)) * 40
PNG = b"\x89PNG\r\n\x1a\n" + bytes(range(256)) * 3

# 1. plain text + a PDF, as most mail apps send it
m = EmailMessage(); m["Subject"] = "Report"; m.set_content("See attached.")
m.add_attachment(PDF, maintype="application", subtype="pdf", filename="Q3 report.pdf")
plain, html, att = parse(wire(m))
assert plain.strip() == "See attached." and [a[:2] for a in att] == [("Q3 report.pdf", "application/pdf")]
assert att[0][2] == PDF
print("1 ok: plain text plus a PDF, bytes intact")

# 2. HTML with a picture shown in place (cid) plus a real attachment: only the attachment is listed
m = EmailMessage(); m.set_content("text version")
m.add_alternative('<p>Hi <img src="cid:logo123@x"></p>', subtype="html")
m.get_payload()[1].add_related(PNG, "image", "png", cid="<logo123@x>")
m.add_attachment(PNG, maintype="image", subtype="png", filename="photo.png")
plain, html, att = parse(wire(m))
assert [a[0] for a in att] == ["photo.png"] and att[0][2] == PNG, [a[0] for a in att]
print("2 ok: pictures the HTML shows in place aren't listed; a real image attachment is")

# 3. international names: RFC 2231 (what Python, Apple Mail and Thunderbird send)
m = EmailMessage(); m.set_content("x")
m.add_attachment(b"data", maintype="application", subtype="octet-stream", filename="Café résumé ✓.txt")
att = parse(wire(m))[2]
assert att[0][0] == "Café résumé ✓.txt", att[0][0]
print("3 ok: RFC 2231 file name")

# 4. a long international name split into continuations (filename*0*=, filename*1*=)
raw = ("Content-Type: multipart/mixed; boundary=B\n\n--B\nContent-Type: text/plain\n\nhi\n--B\n"
       "Content-Type: application/pdf\n"
       "Content-Disposition: attachment;\n filename*0*=utf-8''%E6%97%A5%E6%9C%AC;\n filename*1*=%E8%AA%9E;\n filename*2=\" notes.pdf\"\n"
       "Content-Transfer-Encoding: base64\n\n" + base64.b64encode(b"pdfbytes").decode() + "\n--B--\n").encode()
att = parse(raw)[2]
assert att[0][0] == "日本語 notes.pdf" and att[0][2] == b"pdfbytes", att[0][0]
print("4 ok: RFC 2231 continuations")

# 5. RFC 2047 in name= (Outlook-style), and raw UTF-8 in filename=
raw = ("Content-Type: multipart/mixed; boundary=B\n\n--B\nContent-Type: text/plain\n\nhi\n--B\n"
       "Content-Type: application/pdf; name=\"=?UTF-8?B?" + base64.b64encode("Überweisung.pdf".encode()).decode() + "?=\"\n"
       "Content-Transfer-Encoding: base64\n\n" + base64.b64encode(b"x").decode() + "\n--B\n"
       "Content-Type: text/plain\nContent-Disposition: attachment; filename=\"Ñandú.txt\"\n\nraw utf8 name\n--B--\n").encode("utf-8")
att = parse(raw)[2]
assert [a[0] for a in att] == ["Überweisung.pdf", "Ñandú.txt"], [a[0] for a in att]
assert att[1][2] == b"raw utf8 name"   # the newline before the boundary belongs to the boundary
print("5 ok: encoded-word names and raw UTF-8 names; text marked as attachment is listed")

# 6. a forwarded message is listed, named after its subject
inner = EmailMessage(); inner["Subject"] = "Lunch plans"; inner.set_content("noon?")
outer = MIMEMultipart(); outer.attach(MIMEText("fyi")); outer.attach(MIMEMessage(inner))
att = parse(wire(outer))[2]
assert att[0][0] == "Lunch plans.eml" and att[0][1] == "message/rfc822" and b"noon?" in att[0][2]
print("6 ok: forwarded message as an .eml attachment")

# 7. signed mail: the signature isn't an attachment
signed = MIMEMultipart("signed", protocol="application/pkcs7-signature")
signed.attach(MIMEText("signed text"))
sig = MIMEBase("application", "pkcs7-signature"); sig.set_payload(b"sigbytes"); encoders.encode_base64(sig)
sig.add_header("Content-Disposition", "attachment", filename="smime.p7s")
signed.attach(sig)
att = parse(wire(signed))[2]
# It's marked as an attachment, so it IS listed (as Apple Mail does), but an unmarked one isn't:
assert [a[0] for a in att] == ["smime.p7s"]
signed2 = MIMEMultipart("signed"); signed2.attach(MIMEText("signed text"))
sig2 = MIMEBase("application", "pgp-signature"); sig2.set_payload("-----BEGIN PGP SIGNATURE-----"); signed2.attach(sig2)
assert parse(wire(signed2))[2] == []
print("7 ok: unmarked signatures aren't attachments")

# 8. plain-text-only message with an inline picture that has a Content-ID: nothing shows it, so list it
m = MIMEMultipart(); m.attach(MIMEText("look"))
img = MIMEImage(PNG, "png"); img.add_header("Content-ID", "<pic1>"); img.add_header("Content-Disposition", "inline", filename="pic.png")
m.attach(img)
att = parse(wire(m))[2]
assert [a[0] for a in att] == ["pic.png"]
print("8 ok: an inline picture with no HTML to show it is listed")

# 9. unsafe and missing names
raw = ("Content-Type: multipart/mixed; boundary=B\n\n--B\nContent-Type: text/plain\n\nhi\n--B\n"
       "Content-Type: application/pdf\nContent-Disposition: attachment; filename=\"../../.ssh/authorized_keys\"\n\nx\n--B\n"
       "Content-Type: application/pdf\nContent-Disposition: attachment\n\ny\n--B\n"
       "Content-Type: application/octet-stream\n\nz\n--B\n"
       "Content-Type: application/pdf\nContent-Disposition: attachment; filename=\"..hidden\"\n\nw\n--B--\n").encode()
names = [a[0] for a in parse(raw)[2]]
assert names == ["-..-.ssh-authorized_keys", "Attachment 2.pdf", "Attachment 3", "hidden"], names
assert all("/" not in n and not n.startswith(".") for n in names)
long = "a" * 300 + ".pdf"
assert len(safe_filename(long, "application/pdf", 1)) == 200 and safe_filename(long, "x", 1).endswith(".pdf")
print("9 ok: names can't escape a folder or hide; missing names get one from the type")

# 10. the message text is unchanged by all this (plain + HTML picked as before)
m = EmailMessage(); m.set_content("plain body"); m.add_alternative("<b>html body</b>", subtype="html")
m.add_attachment(b"a", maintype="text", subtype="plain", filename="notes.txt")
plain, html, att = parse(wire(m))
assert plain.strip() == "plain body" and "html body" in html and [a[0] for a in att] == ["notes.txt"]
print("10 ok: message text still found; a named text file is an attachment")

# ---------------- port of MailClient.hasAttachments(BodyStructure) ----------------
# singlepart: dict(kind="basic"|"text"|"message", top=..., sub=..., id=..., disposition=...)
# multipart: list of parts
def has_attachments(body):
    if isinstance(body, list): return any(has_attachments(p) for p in body)
    if body.get("disposition") == "attachment": return True
    kind = body["kind"]
    if kind == "message": return True
    if kind == "text": return False
    if body["top"] == "image" and body.get("id") is not None: return False
    if body["top"] == "application" and body["sub"] in ("pkcs7-signature", "x-pkcs7-signature", "pgp-signature"): return False
    return True

text = dict(kind="text"); html_ = dict(kind="text")
assert not has_attachments([text, html_])
assert not has_attachments([[text, [html_, dict(kind="basic", top="image", sub="png", id="<x>")]]])
assert has_attachments([text, dict(kind="basic", top="application", sub="pdf")])
assert has_attachments([text, dict(kind="text", disposition="attachment")])
assert has_attachments([text, dict(kind="message")])
assert not has_attachments([text, dict(kind="basic", top="application", sub="pgp-signature")])
assert has_attachments([text, dict(kind="basic", top="image", sub="png", id="<x>", disposition="attachment")])
print("11 ok: paperclip decision from the server's BODYSTRUCTURE")

raw = ("Content-Type: multipart/mixed; boundary=B\n\n--B\nContent-Type: text/plain\n\nhi\n--B\n"
       "Content-Type: application/pdf\nContent-Disposition: attachment; filename=\"minutes; final \\\"v2\\\".pdf\"; size=10\n\nx\n--B--\n").encode()
assert [a[0] for a in parse(raw)[2]] == ['minutes; final "v2".pdf'], [a[0] for a in parse(raw)[2]]
print("11b ok: quoted names keep semicolons and escaped quotes")
print("all attachment scenarios passed")

# ---------------- port of MessageComposer's multipart rendering (sending) ----------------
import email, uuid as _uuid
def is_ascii(t): return all(ord(c) < 128 for c in t)

def encode_header_text(text):
    if is_ascii(text): return text
    words, chunk = [], ""
    for ch in text:
        if len((chunk).encode()) + len(ch.encode()) > 39: words.append(chunk); chunk = ""
        chunk += ch
    if chunk: words.append(chunk)
    return "\r\n ".join("=?utf-8?B?" + base64.b64encode(w.encode()).decode() + "?=" for w in words)

def quoted_printable(text):
    out = []
    for line in text.replace("\r\n", "\n").split("\n"):
        enc, cur = "", ""
        b = line.encode()
        for i, byte in enumerate(b):
            last = i == len(b) - 1
            printable = 33 <= byte <= 126 and byte != ord("=")
            space = byte in (32, 9)
            piece = chr(byte) if printable or (space and not last) else "=%02X" % byte
            if len(cur) + len(piece) > 75: enc += cur + "=\r\n"; cur = ""
            cur += piece
        out.append(enc + cur)
    return "\r\n".join(out)

SAFE = set(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$&+-.^_`|~")
def percent_encode(t): return "".join(chr(b) if b in SAFE else "%%%02X" % b for b in t.encode())
def split_percent_encoded(t, n):
    pieces, cur, i = [], "", 0
    while i < len(t):
        unit = t[i:i+3] if t[i] == "%" else t[i]
        if len(cur) + len(unit) > n: pieces.append(cur); cur = ""
        cur += unit; i += len(unit)
    if cur: pieces.append(cur)
    return pieces
def quoted(t): return '"' + t.replace("\\", "\\\\").replace('"', '\\"') + '"'
def filename_parameter(name):
    if is_ascii(name) and "\n" not in name: return "filename=" + quoted(name)
    enc = percent_encode(name)
    if len(enc) <= 60: return "filename*=utf-8''" + enc
    return ";\r\n ".join(f"filename*{i}*=" + ("utf-8''" if i == 0 else "") + p for i, p in enumerate(split_percent_encoded(enc, 50)))
def name_parameter(name): return quoted(name) if is_ascii(name) else '"' + encode_header_text(name) + '"'
def b64_lines(data):
    s = base64.b64encode(data).decode()
    return "\r\n".join(s[i:i+76] for i in range(0, len(s), 76))

def render(body, attachments, subject="Test"):
    headers = ["Date: Wed, 07 Oct 2026 12:00:00 -0700", 'From: "Me" <me@x.com>', "To: you@y.com",
               "Subject: " + encode_header_text(subject), "Message-ID: <1@x.com>", "MIME-Version: 1.0"]
    text_part = ("Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
                 + quoted_printable(body) + "\r\n")
    if not attachments: return ("\r\n".join(headers) + "\r\n" + text_part).encode()
    boundary = "=_dumbmail_" + str(_uuid.uuid4()).upper()
    headers.append(f'Content-Type: multipart/mixed; boundary="{boundary}"')
    msg = "\r\n".join(headers) + "\r\n\r\nThis is a multi-part message in MIME format.\r\n" + f"--{boundary}\r\n" + text_part
    for (name, mime, data) in attachments:
        msg += f"--{boundary}\r\n" + attachment_part(name, mime, data)
    msg += f"--{boundary}--\r\n"
    return msg.encode()

def attachment_part(name, mime, data):            # port of MessageComposer.attachmentPart
    disposition = f"Content-Disposition: attachment;\r\n {filename_parameter(name)}\r\n"
    typ = mime.lower()
    if typ == "message/rfc822" and all(b < 128 for b in data):
        text = data.decode().replace("\r\n", "\n").replace("\n", "\r\n")
        if max(len(l.encode()) for l in text.split("\r\n")) <= 998:
            return (f"Content-Type: message/rfc822; name={name_parameter(name)}\r\n" + disposition
                    + "Content-Transfer-Encoding: 7bit\r\n\r\n" + text + ("" if text.endswith("\r\n") else "\r\n"))
    sent = "application/octet-stream" if typ.startswith("message/") else mime
    return (f"Content-Type: {sent}; name={name_parameter(name)}\r\n" + disposition
            + "Content-Transfer-Encoding: base64\r\n\r\n" + b64_lines(data) + "\r\n")

FORWARD_MARKER = "---------- Forwarded message ----------"
def mentions_attachment(body):
    mine = body.split(FORWARD_MARKER)[0]
    own = "\n".join(l for l in mine.split("\n") if not l.startswith(">"))
    return re.search(r"\b(attach(ed|ment|ments|ing)?|enclosed)\b", own, re.I) is not None

LONG = "Résumé – Jürgen Müller – 2026 Quartalsbericht für die Geschäftsführung (endgültig) ✓.pdf"
files = [("report.pdf", "application/pdf", PDF), ("photo \"1\".png", "image/png", PNG),
         ("Café.txt", "text/plain", "héllo\n".encode()), (LONG, "application/pdf", b"%PDF-long")]
raw = render("Hi,\n\nFiles attached. Café ☕\n", files, subject="Fichiers joints ✓")

# 12. an independent reader (Python's email package) sees the text and every file, byte for byte
m = email.message_from_bytes(raw, policy=policy.default)
assert m.get_content_type() == "multipart/mixed" and str(m["Subject"]) == "Fichiers joints ✓"
parts = list(m.iter_attachments())
assert [p.get_filename() for p in parts] == [f[0] for f in files], [p.get_filename() for p in parts]
assert [p.get_content_type() for p in parts] == [f[1] for f in files]
assert [p.get_payload(decode=True) for p in parts] == [f[2] for f in files]
assert m.get_body(preferencelist=("plain",)).get_content().replace("\r\n", "\n") == "Hi,\n\nFiles attached. Café ☕\n"
print("12 ok: sent files read back exactly by Python's email package, international and quoted names included")

# 13. and by the app's own reader
plain, html, att = parse(raw)
assert [a[0] for a in att] == [f[0] for f in files] and [a[2] for a in att] == [f[2] for f in files]
assert plain == "Hi,\n\nFiles attached. Café ☕\n"
print("13 ok: and by the app's own parser")

# 14. lines stay short enough for every server (the hard limit is 998; long names are split)
assert max(len(l) for l in raw.split(b"\r\n")) <= 998
cd = [l for l in raw.decode().split("\r\n") if "filename*" in l]
assert len(cd) >= 2 and all(len(l) <= 78 for l in cd), cd
assert b"\n" not in raw.replace(b"\r\n", b"")      # only CRLF line endings
print("14 ok: long international names split into short lines; CRLF throughout")

# 15. without attachments the message is exactly what it was before (single text part)
plain_only = render("just text", [])
assert b"multipart" not in plain_only and b"Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\njust text\r\n" in plain_only
assert email.message_from_bytes(plain_only, policy=policy.default).get_content().replace("\r\n", "\n") == "just text\n"
print("15 ok: plain messages unchanged")

# 16. the forgotten-attachment reminder
assert mentions_attachment("I've attached the report.")
assert mentions_attachment("See the ATTACHMENT")
assert mentions_attachment("Enclosed is my CV")
assert not mentions_attachment("On Tue, Bob wrote:\n> see attached\n> thanks\n\nGot it, thanks!")
# A known false alarm, as in Gmail: it's only a reminder, answered with Send Anyway.
assert mentions_attachment("I'm very attached to this plan")
print("16 ok: reminder looks only at your own text")
print("all sending scenarios passed")

# ---------------- port of MessageComposer.forward ----------------
def forward(msg_headers, body, atts):
    subject = msg_headers["subject"]
    if not subject.lower().startswith(("fwd:", "fw:")): subject = "Fwd: " + subject
    header = [FORWARD_MARKER, f"From: {msg_headers['from']}", f"Date: {msg_headers['date']}",
              f"Subject: {msg_headers['subject']}", f"To: {msg_headers['to']}"]
    if msg_headers.get("cc"): header.append(f"Cc: {msg_headers['cc']}")
    return subject, "\n\n" + "\n".join(header) + "\n\n" + body.strip("\n") + "\n", list(atts)

# A received message with a PDF and a forwarded email inside it (as Apple Mail and Gmail send them).
inner = EmailMessage(); inner["From"] = "Ann <ann@x.com>"; inner["Subject"] = "Lunch plans"; inner.set_content("noon? see attached menu")
outer = MIMEMultipart(); outer["From"] = "Bob <bob@y.com>"; outer["To"] = "me@x.com"; outer["Subject"] = "Re: plans"
outer["Date"] = "Wed, 07 Oct 2026 10:00:00 -0700"
outer.attach(MIMEText("Here's the menu and Ann's note.")); 
pdf = MIMEBase("application", "pdf"); pdf.set_payload(PDF); encoders.encode_base64(pdf)
pdf.add_header("Content-Disposition", "attachment", filename="menu.pdf"); outer.attach(pdf)
outer.attach(MIMEMessage(inner))
plain, html, received = parse(wire(outer))
hdrs = {"from": "Bob <bob@y.com>", "to": "me@x.com", "subject": "Re: plans", "date": "Wed, 07 Oct 2026 10:00:00 -0700"}
subject, body, atts = forward(hdrs, plain, received)

# 17. the forward's subject, header block, text, and attachments
assert subject == "Fwd: Re: plans" and forward({**hdrs, "subject": "FW: x"}, "", [])[0] == "FW: x"
assert body.startswith("\n\n" + FORWARD_MARKER + "\nFrom: Bob <bob@y.com>\n") and "Here's the menu and Ann's note." in body
assert [a[0] for a in atts] == ["menu.pdf", "Lunch plans.eml"]
print("17 ok: Fwd: subject, header block, original text, attachments carried along")

# 18. sent, an independent reader gets the PDF byte for byte and the forwarded email as a real message
raw = render("FYI" + body, atts, subject=subject)
m = email.message_from_bytes(raw, policy=policy.default)
parts = list(m.iter_attachments())
assert [p.get_content_type() for p in parts] == ["application/pdf", "message/rfc822"]
assert parts[0].get_payload(decode=True) == PDF
assert parts[1]["Content-Transfer-Encoding"] == "7bit"
fwd_inner = parts[1].get_payload()[0]
assert fwd_inner["Subject"] == "Lunch plans" and "noon?" in fwd_inner.get_content()
assert max(len(l) for l in raw.split(b"\r\n")) <= 998 and b"\n" not in raw.replace(b"\r\n", b"")
assert [a[0] for a in parse(raw)[2]] == ["menu.pdf", "Lunch plans.eml"]
print("18 ok: the forwarded email goes as message/rfc822 in 7-bit (never base64), readable by both parsers")

# 19. a forwarded email that isn't plain ASCII goes as an ordinary file instead (still intact)
eight_bit = "Subject: Café\r\n\r\nCrème brûlée\r\n".encode()
raw = render("x", [("Café.eml", "message/rfc822", eight_bit)])
p = list(email.message_from_bytes(raw, policy=policy.default).iter_attachments())[0]
assert p.get_content_type() == "application/octet-stream" and p.get_payload(decode=True) == eight_bit
print("19 ok: non-ASCII forwarded emails travel safely as files")

# 20. the reminder ignores the forwarded text (which mentions "attached") and the files carried along
assert not mentions_attachment("FYI" + body)
assert mentions_attachment("I attached it\n" + body)
print("20 ok: forwarded text doesn't set off the attachment reminder")
print("all forwarding scenarios passed")

# ---------------- drafts: save, reopen (MessageComposer.draft(from:)), save again ----------------
def header_value(raw, name):                     # as MessageParser.parse's header()
    headers, _ = parse_entity(raw.decode("latin-1").replace("\r\n", "\n"))
    value = headers.get(name, "")
    try: value = value.encode("latin-1").decode("utf-8")
    except UnicodeError: pass
    return decode_encoded_words(value)

def render_draft(d):
    raw = render(d["body"], d["attachments"], subject=d["subject"])
    text = raw.decode()
    # the port's render has fixed To/Message-ID; put the draft's own in, as the Swift render does
    text = text.replace("To: you@y.com", "To: " + d["to"], 1)
    text = text.replace("Message-ID: <1@x.com>", "Message-ID: " + d["mid"] + ("\r\nIn-Reply-To: " + d["irt"] if d["irt"] else ""), 1)
    return text.encode()

def draft_from(raw):                             # port of MessageComposer.draft(from:accountID:)
    plain, html, atts = parse(raw)
    return {"to": header_value(raw, "to"), "subject": header_value(raw, "subject"),
            "body": re.sub(r"\s+$", "", plain or ""), "irt": header_value(raw, "in-reply-to") or None,
            "mid": header_value(raw, "message-id"), "attachments": [(a[0], a[1], a[2]) for a in atts]}

original = {"to": "Zoë <zoe@x.com>", "subject": "Re: Café plans ✓", "body": "Sounds good.\n\nOn Tue, Bob wrote:\n> lunch?\n",
            "irt": "<orig@y.com>", "mid": "<draft-1@x.com>", "attachments": [("menu.pdf", "application/pdf", PDF)]}
d = original
for cycle in range(3):
    raw = render_draft(d)
    d = draft_from(raw)
assert d["to"] == original["to"] and d["subject"] == original["subject"] and d["mid"] == original["mid"]
assert d["irt"] == "<orig@y.com>" and d["attachments"] == original["attachments"]
assert d["body"] == original["body"].rstrip(), repr(d["body"])
print("21 ok: a draft survives save and reopen three times: same Message-ID, reply threading, attachments, text (no growing blank lines)")
print("all draft round-trip scenarios passed")
