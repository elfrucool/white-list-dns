# Milestone 1 — Commit Message

**Date**: 2026-06-12
**Status**: Ready to commit

Commit message for the changes made in
[2026-06-12-01-milestone-1.md](2026-06-12-01-milestone-1.md) (plan:
[2026-06-12-01-milestone-1-plan.md](2026-06-12-01-milestone-1-plan.md)).

```
Add always-NXDOMAIN UDP/TCP listener (milestone 1)

Implement the first runnable slice of the DNS whitelist proxy: a
program that binds UDP and TCP on 127.0.0.1:15353 and answers every
query with a well-formed NXDOMAIN response, echoing the question
section verbatim. No whitelist, upstream, or config yet.

- DNS.Parser: pure header + question decoding (no compression
  pointers), typed ParseError (Truncated, ReservedLabelType,
  UnsupportedCompressionPointer)
- DNS.Builder: NXDOMAIN response construction per master reference
  §4.4
- DNS.Pipeline: handleMessage, the black-box contract between DNS
  logic and transport
- DNS.Listener.UDP / DNS.Listener.TCP: socket listeners, TCP framed
  with the 2-byte length prefix from RFC 1035 §4.2.2
- app/Main.hs wires both listeners concurrently on a hard-coded port
- Add network and bytestring to white-list-dns.cabal
- Add unit tests covering the Q1/R1-NX acceptance vectors, parser
  error cases, and the builder round-trip

Signed-off-by: elfrucool <elfrucool@gmail.com>
```
