# dumbmail for macOS

dumbmail is a native Mac email client in the spirit of Pine and Eudora: a monospaced message
index, single-key commands, and a two-row command bar, with menus, a toolbar, and buttons for
people who prefer the mouse. It's written in Swift and SwiftUI, with some AppKit.

It talks to your mail servers directly over IMAP and SMTP, with no dumbmail server in between,
and it has no AI. It works with Gmail and Outlook sign-in or any IMAP account, and it handles
PGP and S/MIME.

dumbmail is sold on the Mac App Store. See [dumbmail.app](https://dumbmail.app) for more.

## Why the source is here

This code is published so that people can see how dumbmail works and check its security and
privacy claims. **It is not open source.** See [LICENSE](LICENSE) for what you may and may not do
with it. To report a security problem, see [SECURITY.md](SECURITY.md).

## Building

You need macOS 15 or later, Xcode 26.3 or later, and Go (for the PGP framework).

1. **Build the PGP framework.** dumbmail's OpenPGP support is a small Go wrapper around
   [GopenPGP](https://github.com/ProtonMail/gopenpgp), built into
   `PGPKit/DumbmailPGP.xcframework`. Git ignores the built framework, so build it once:

   ```sh
   brew install go
   go install golang.org/x/mobile/cmd/gomobile@v0.0.0-20260908204917-8b95e45f8d3e
   go install golang.org/x/mobile/cmd/gobind@v0.0.0-20260908204917-8b95e45f8d3e
   zsh PGP/build.sh
   ```

2. **Signing.** The project is set up for the publisher's team. In Xcode, choose your own team
   under Signing & Capabilities for the Dumbmail and DumbmailWidgets targets, and change the
   bundle IDs. The app is sandboxed. If you turn signing off, the app runs outside the sandbox
   and keeps its data in a different place.

3. **Build and run** the Dumbmail scheme in Xcode. Swift packages come from
   `Package.resolved`. swift-nio-imap is vendored with a few changes; see
   [Vendor/README.md](Vendor/README.md).

Without any accounts, the app starts with a test account for a local
[GreenMail](https://greenmail-mail-test.github.io/greenmail/) server: IMAP on port 3143, SMTP
on port 3025, user `test@localhost`, password `test`. You can run one in Docker:

```sh
docker run -p 3025:3025 -p 3143:3143 greenmail/standalone
python3 tests/greenmail/testmail.py   # fills the inbox with sample messages
```

## Setting up sign-in

Password accounts work without this. "Sign in with Google" and "Sign in with Microsoft" need
the app's own registration with each provider. Both are free.

The IDs go in `Config/Secrets.xcconfig`, which git ignores. Copy
`Config/Secrets.example.xcconfig` to make it. `Config/Dumbmail.xcconfig` includes the file if
it's there, and `Info.plist` passes the values to `OAuthClients.swift`. Without the file, the
app still builds; the sign-in buttons just say they aren't set up.

**Google** ([console.cloud.google.com](https://console.cloud.google.com)):

> Sign in with Google is hidden in Settings until Google approves the app's verification. To
> bring it back, have `OAuthProvider.isOffered` (`Dumbmail/OAuthProvider.swift`) return true
> for `.google`.

1. Create a project.
2. APIs & Services → Library → enable the **Gmail API** and the **People API**.
3. Google Auth Platform: app name, support email; Audience **External**, publishing status
   **Testing**; under Test users, add the Gmail addresses that will sign in (up to 100); under
   Data Access, add the scopes `https://mail.google.com/`, `…/auth/gmail.settings.basic`,
   `…/auth/contacts.readonly` and `…/auth/contacts.other.readonly`.
4. Clients → Create client → Application type **Desktop app**. Copy the client ID and client
   secret into `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`.
5. In Testing mode, each sign-in lasts 7 days. After that, Settings says the account needs you to
   sign in again.

**Microsoft** ([entra.microsoft.com](https://entra.microsoft.com)):

1. Applications → App registrations → **New registration**.
2. Supported account types: **Accounts in any organizational directory and personal Microsoft
   accounts**.
3. Redirect URI: platform **Public client/native (mobile & desktop)**, value
   `http://localhost`.
4. Copy the Application (client) ID into `MICROSOFT_CLIENT_ID`.
5. Optional: under API permissions, add the delegated permissions **Office 365 Exchange Online**
   `IMAP.AccessAsUser.All` and `SMTP.Send`, and **Microsoft Graph** `MailboxSettings.ReadWrite`
   and `Contacts.Read`. The app also asks for them at sign-in.

## Tests

The tests are standalone. Each folder under `tests/` builds one or a few of the app's source files
with stand-ins for the rest, and runs checks on them:

```sh
zsh tests/address_book/run.sh
```

The `run.sh` at the top of each folder says what it covers. A few tests are Python ports of
logic checked against a real library (SQLite, Python's `mailbox`, `sievelib`). `tests/pgp`
needs the PGP framework built, and `tests/tls` needs Homebrew's `openssl`. The
`send_test_mail.sh` scripts in `tests/pgp` and `tests/smime` send signed and encrypted samples
to the GreenMail server above. `PGP/build.sh` runs the Go tests before it builds.

## Layout

| Folder | What's in it |
|---|---|
| `Dumbmail/` | The app |
| `DumbmailWidgets/` | Widgets |
| `Shared/` | Code used by both |
| `PGP/`, `PGPKit/` | The Go OpenPGP wrapper and the Swift package that wraps its framework |
| `Vendor/` | swift-nio-imap, with dumbmail's changes |
| `Config/` | Build settings, the StoreKit test configuration, the sign-in secrets template |
| `Localization/` | The glossary for translators |
| `scripts/` | Localization tools |
| `tests/` | Standalone tests |

## Fonts

dumbmail bundles IBM Plex Sans, IBM Plex Mono, and Google Sans Text, all under the SIL Open Font
License 1.1 (`Dumbmail/Fonts/OFL-*.txt`).
