# Security

dumbmail handles people's mail, passwords, and encryption keys. Please tell us
if you find a way it could expose any of them.

## Reporting a vulnerability

Email **security@dumbmail.app**. Please don't open a public issue.

Helpful to include:

- the dumbmail version (dumbmail ▸ About dumbmail) and macOS version;
- what an attacker could do, and what they need (send you mail, be on your
  network, have your Mac);
- steps or a sample message that shows it.

You can encrypt your report with PGP if you like; ask for the key in a first
message that leaves out the details.

We'll reply to say we've received it, keep you posted as we work on it, and
credit you when the fix ships, unless you'd rather not be named. Please give us
reasonable time to release a fix before you publish anything.

## What's in scope

- Remote content in mail getting past the privacy settings (tracking pixels,
  preconnects, CSS, anything that reaches the network).
- PGP and S/MIME: forged or misattributed signatures, decrypted text leaking
  (EFAIL-style), mail sent unencrypted when it should be encrypted.
- TLS: downgrades, certificate checks, STARTTLS stripping.
- Sign-in with Google or Microsoft (OAuth, PKCE, the localhost redirect).
- Data kept on the Mac: the cache, the Keychain, Send Later's files, backups.

## Out of scope

- Attacks that need an unlocked Mac and the user's account.
- Weaknesses of a mail server or provider rather than of dumbmail.
- Settings that warn as they're turned on.

Reporting a problem is welcome under the [license](LICENSE); you don't need
permission to test your own copy for this.
