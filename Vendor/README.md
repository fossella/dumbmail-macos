# Vendored packages

## swift-nio-imap

Apple's [swift-nio-imap](https://github.com/apple/swift-nio-imap) at revision
`14ad3887dab9ca5aba38ee0ace18fddf40e9491f` (the one the app used from GitHub before), with
`Package.swift`, `Sources`, `LICENSE.txt` and `NOTICE.txt` only (Apache License 2.0). The test
targets are removed from `Package.swift`, since their folders aren't here.

Three changes, each marked `dumbmail:`, in `Sources/IMAPCommands/IMAPConnection.swift`:

- Connections require TLS 1.2 or later, always. Upstream uses NIOSSL's `.clientDefault`,
  which accepts TLS 1.0 and 1.1, and offers no way to choose. (Until December 11, 2026 an
  account could allow 1.0 and 1.1 for an old server; that setting is gone.)
- A server given as an IP address gets no SNI name. Upstream passes the host as SNI, which
  NIOSSL refuses for an IP address (`cannotUseIPAddressInSNI`), so a TLS connection to a
  server by IP never worked. Without a name, NIOSSL checks the certificate's IP addresses
  against the peer's.
- If setting up the channel's handlers fails (as it did for an IP address), the connected
  socket is closed. Upstream left it open.

Three upstream fixes from 0.5.0 (November 13, 2026) are cherry-picked on top, unmarked since
they're upstream's own code: #863 (`e772905`, values like Gmail labels starting with `\` were
written unquoted, so a CRLF in one could inject commands), #880 (`95590eb`, a literal's CRLF
split across two reads put the LF into the message as its first byte) and #882 (`b2c94a8`, the
follow-up to #880 that records which newline really ended the parse). A copy from 0.5.0 or later
already has them.

Everything else is as upstream.

To update: copy the same four things from a newer upstream revision, remove the test targets
again, reapply the changes (search for `dumbmail:`), and update the revision above. If
upstream gains a way to set the TLS configuration, and fixes the other two, go back to the
GitHub package.

## A change proposed upstream

`upstream-pr/` holds a pull request for apple/swift-nio-imap, drafted November 6, 2026 and
submitted from the fork `fossella/swift-nio-imap` (branch `imap-connection-tls-configuration`;
a clone is in `~/source/swift-nio-imap`). It adds `tlsConfiguration` to
`IMAPConnection.Configuration`, so any client can set the TLS minimum (and trust roots, client
certificates). On review (December 15) the maintainer asked for the default to be TLS 1.3 or
later; that's the second commit, pushed the same day. It was merged December 18 as #883
(`dddc147`), after 0.5.0, so no release has it yet.

It covers only the first of the three changes above: it still passes the host as SNI, and
doesn't close the socket when setup fails. As merged, the setting is `tls:
.implicit(TLSConfiguration)` on `IMAPConnection.Configuration`. When the release that has it
is out (0.6.0, presumably), update this copy to it, drop the three cherry-picks above (it has
them) and the TLS-minimum change, and pass `.implicit` with `minimumTLSVersion = .tlsv12` in
`MailClient.configuration` instead. This is required, not optional: upstream's default is TLS
1.3, which would cut off servers that only offer 1.2. Keep the other two changes until upstream
fixes them too. Main after 0.5.0 also reworks the parser and makes some initializers failable
(#864, #866, #867), so expect app changes.
