# Make IMAPConnection's TLS settings configurable

*Pull request for [apple/swift-nio-imap](https://github.com/apple/swift-nio-imap), submitted from
`fossella/swift-nio-imap` branch `imap-connection-tls-configuration`. The patches beside this
file apply to upstream `main` at `95590eb` (November 6, 2026): `0001` is the original
submission, `0002` (December 15) makes TLS 1.3 the default minimum, as review asked. With
both, all of `IMAPCommandsTests` passes and `swift format lint` is clean. The text below is as
first submitted; review settled its open question (the default is now TLS 1.3, not 1.2).*

---

**Title:** Make IMAPConnection's TLS settings configurable

### Motivation

`IMAPConnection` always connects with `TLSConfiguration.clientDefault`. That accepts TLS 1.0 and
1.1, which [RFC 8996](https://www.rfc-editor.org/rfc/rfc8996) deprecates and
[RFC 9325](https://www.rfc-editor.org/rfc/rfc9325) (BCP 195) says clients must not negotiate, and
it trusts only the platform's roots. There's no way for a client to require TLS 1.2, to trust a
private CA (common for self-hosted mail servers), or to present a client certificate.

### Modifications

- `IMAPConnection.Configuration` gains `tlsConfiguration: TLSConfiguration`, used when `useTLS`
  is `true`. Both public initializers take it as a defaulted parameter
  (`.makeClientConfiguration()`, the same settings as `.clientDefault`), so existing callers
  compile and behave as before.
- `TLSConfiguration` isn't `Equatable`, so `Configuration`'s `==` is written out, comparing it
  with `TLSConfiguration.bestEffortEquals(_:)`.
- Tests (`TLSConfigurationTests`): the loopback test server can now speak TLS. A client trusting
  a custom root connects; certificate verification is on by default; a server limited to TLS 1.1
  is accepted by default and refused with `minimumTLSVersion = .tlsv12`; equality.
- Getting Started shows the option.

### Result

Clients can choose their TLS settings. Default behavior is unchanged.

### Open question

Should the default minimum become TLS 1.2, per RFC 8996 and RFC 9325? It's a one-line change on
top of this, but it would refuse servers that still offer only 1.0 or 1.1, so it seemed better
as a separate decision for the maintainers. Happy to add it here or in a follow-up.

🤖 Generated with [Claude Code](https://claude.com/claude-code)
