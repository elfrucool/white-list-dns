# Domain Explanation

## What does this project do?

`white-list-dns` is a **whitelist DNS proxy server** that runs locally on the user's machine.
It listens for DNS queries on a configurable port over both UDP and TCP. For each query it
extracts the queried name, checks it against a configurable whitelist, and either forwards the
raw query to an upstream resolver (default `8.8.8.8:53`) and relays the raw response back, or
synthesises a well-formed NXDOMAIN (RCODE 3) response as if the domain did not exist.

The implementation operates entirely at the wire-protocol level — no DNS library or protocol
helper is used. All parsing and serialisation is hand-written from the RFCs. The target users
are individual developers or power users who want to restrict which DNS names their machine can
resolve (e.g., ad blocking, parental control, network policy enforcement).

## Key Concepts

- **DNS message** — binary payload exchanged between a DNS client and server. Has a fixed
  12-byte header followed by four optional sections (Question, Answer, Authority, Additional).
  All multi-byte integers are big-endian.
- **QNAME** — the domain name being queried, encoded on the wire as a sequence of
  length-prefixed labels terminated by a zero octet (e.g., `\x07example\x03com\x00`).
- **Label** — a single component of a domain name (e.g., `example` or `com`). At most 63
  octets; may contain arbitrary bytes, not just ASCII.
- **Compression pointer** — a two-byte sequence with the top two bits set (`0xC0..`) that
  redirects name parsing to an earlier offset in the message, avoiding repetition.
- **RCODE** — 4-bit response code in the DNS header. Key values: 0 = NOERROR, 1 = FORMERR,
  2 = SERVFAIL, 3 = NXDOMAIN, 4 = NOTIMP.
- **NXDOMAIN** — "Name Error" response (RCODE 3). The proxy returns this for any query whose
  normalised QNAME is not on the whitelist, making the name appear not to exist.
- **OPT pseudo-RR** — an Extension Mechanisms for DNS (EDNS(0)) record with RR TYPE 41 that
  lives in the additional section. Carries the client's advertised UDP payload size and the
  EDNS version. The proxy must detect and echo it in self-generated responses.
- **Whitelist** — a plain-text file of allowed domain names loaded once at startup. Supports
  exact match (`example.com` ↔ `example.com`) and suffix/subdomain match (`example.com` also
  allows `*.example.com`; leading-dot form `.example.com` allows subdomains only).
- **Upstream resolver** — a real DNS resolver (e.g., `8.8.8.8:53`) to which whitelisted
  queries are forwarded verbatim.
- **Byte-transparent relay** — the forwarding model: the proxy passes the client's raw query
  bytes to the upstream and the upstream's raw response bytes back to the client, rewriting
  only the 2-byte message ID (for demultiplexing). Nothing else is touched.
- **EDNS(0)** — RFC 6891 extension that allows UDP messages larger than 512 bytes and carries
  version negotiation (the proxy implements version 0 only).
- **TCP framing** — over TCP, each DNS message is prefixed with a 2-byte big-endian length
  field (RFC 1035 §4.2.2). The proxy must handle both UDP (no framing) and TCP (length-framed).

## Data Flow

```
Client (UDP or TCP)
  │
  ▼
[Listener]  ← binds configurable local port on both UDP and TCP
  │  raw bytes
  ▼
[Message Parser]  ← decodes header, question, locates OPT if present
  │  ParseResult { header, qname_labels, qtype, qclass, question_bytes, opt? }
  │  or ParseError { kind }
  ▼
[Error gate]  ── malformed / unsupported opcode ──► [Response Builder] → FORMERR / NOTIMP
  │ valid query
  ▼
[Whitelist Checker]  ← normalises QNAME (ASCII-lowercase, no trailing dot)
  │                    checks against loaded whitelist (exact + suffix match)
  ├── BLOCKED ──────────────────────────────────► [Response Builder] → NXDOMAIN (+ OPT if needed)
  │
  └── ALLOWED
        │  raw query bytes (ID optionally rewritten)
        ▼
      [Upstream Forwarder]  ← UDP first, TCP fallback on TC=1, 2-second timeout, 2 retries
        │  raw response bytes (original ID restored)
        │  or timeout ──────────────────────────► [Response Builder] → SERVFAIL
        ▼
      Relay response → Client
```

Key integration points:

- **Config file / CLI flags** — sets local port, whitelist file path, upstream resolver
  addresses (IP:port list), timeout, and whether the CNAME-chaser feature (phase 5b) is enabled.
- **Whitelist file** — plain UTF-8 text loaded once at startup; proxy refuses to start on any
  parse error.
- **Upstream DNS resolver** — external service; the proxy speaks standard DNS over UDP+TCP.
- **No database, no persistent state** — the only mutable runtime state is the pending-query
  ID table (for concurrent query demultiplexing) and, if enabled, the TTL-bounded CNAME dynamic
  allowlist.

## Implementation Phases (from `docs/dns-whitelist-proxy-master-reference.md` §10)

| Phase | Component           | Status                                           |
| ----- | ------------------- | ------------------------------------------------ |
| 1     | Message parser      | done (question section + OPT detection)          |
| 2     | NXDOMAIN builder    | done (incl. NOTIMP/FORMERR/BADVERS, milestone 2) |
| 3     | UDP listener        | done (milestone 1)                               |
| 4     | Whitelist loader    | not started                                      |
| 5     | Upstream forwarder  | not started                                      |
| 5b    | CNAME chaser (opt.) | not started                                      |
| 6     | EDNS(0) handler     | done (detect/echo/BADVERS; milestone 2)          |
| 7     | TCP listener        | done (milestone 1)                               |
| 8     | Orchestrator/config | not started                                      |

The master reference document (`docs/dns-whitelist-proxy-master-reference.md`) is the
single source of truth for all wire-protocol decisions, including RFC ambiguity resolutions
(§11) and byte-exact acceptance test vectors (§12).

## Tech Stack

- **Language:** Haskell (GHC 9.10.3, `GHC2024` language edition)
- **Build:** Cabal 3.x (`white-list-dns.cabal`)
- **Dev environment:** Nix via `devenv` (`devenv.nix`, `devenv.yaml`)
- **Target platform:** Linux initially; Windows cross-compilation planned for a later phase
- **Dependencies:** currently only `base`; network/socket libraries TBD when sockets are added
