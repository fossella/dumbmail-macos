"""Lists what's in the Sent mailbox on the local GreenMail server.

Run with:  python3 check-sent.py
"""
import imaplib
import email
from email.header import decode_header, make_header

imap = imaplib.IMAP4("localhost", 3143)
imap.login("test@localhost", "test")
status, data = imap.select("Sent", readonly=True)
if status != "OK":
    print("No Sent mailbox yet. Send something first.")
else:
    print(f"Sent has {data[0].decode()} message(s):")
    _, ids = imap.search(None, "ALL")
    for num in ids[0].split():
        _, msg_data = imap.fetch(num, "(BODY.PEEK[HEADER.FIELDS (TO SUBJECT)])")
        headers = email.message_from_bytes(msg_data[0][1])
        print(f"  To: {make_header(decode_header(headers['To'] or ''))}"
              f"   Subject: {make_header(decode_header(headers['Subject'] or ''))}")
imap.logout()
