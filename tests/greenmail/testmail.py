"""Sends a mix of realistic test messages to the local GreenMail server.

Run with:  python3 send-test-mail.py
"""
import smtplib
from email.message import EmailMessage
from email.utils import formatdate

TO = "test@localhost"
messages = []

# 1. Plain ASCII text with Pine-style quoting.
m = EmailMessage()
m["From"] = "Alice Example <alice@example.com>"
m["Subject"] = "Lunch on Friday?"
m.set_content(
    "Hi,\n\nAre we still on for Friday?\n\n"
    "On Tue, Bob wrote:\n> Let's try the new place on Main Street.\n> Noon works for me.\n\n-- \nAlice\n"
)
messages.append(m)

# 2. Accented and emoji text: encoded subject and sender, quoted-printable body.
m = EmailMessage()
m["From"] = "Zoë Müller <zoe@example.com>"
m["Subject"] = "Café meeting ☕ — agenda"
m.set_content("Agenda for the café:\n\n1. Crème brûlée budget\n2. Naïve questions welcome ☕\n")
messages.append(m)

# 3. Plain text plus an HTML alternative (the reader should show the plain part).
m = EmailMessage()
m["From"] = "Newsletter <news@example.com>"
m["Subject"] = "This week's digest"
m.set_content("PLAIN VERSION: three stories this week.\n")
m.add_alternative("<html><body><h1>HTML VERSION</h1><p>Three stories.</p></body></html>", subtype="html")
messages.append(m)

# 4. HTML only (the reader should strip the tags).
m = EmailMessage()
m["From"] = "Receipts <receipts@example.com>"
m["Subject"] = "Your receipt"
m.set_content(
    "<html><head><style>p { color: red; }</style></head><body>"
    "<p>Thanks for your order!</p><p>Total: $12.50 &amp; free shipping</p></body></html>",
    subtype="html",
)
messages.append(m)

# 5. Text with an attachment (the reader should show the text, not the attachment).
m = EmailMessage()
m["From"] = "Carol <carol@example.com>"
m["Subject"] = "Notes attached"
m.set_content("Notes are attached.\n")
m.add_attachment(b"secret attachment contents", maintype="application",
                 subtype="octet-stream", filename="notes.bin")
messages.append(m)

with smtplib.SMTP("localhost", 3025) as smtp:
    for m in messages:
        m["To"] = TO
        m["Date"] = formatdate(localtime=True)
        smtp.send_message(m)

print(f"Sent {len(messages)} messages.")

