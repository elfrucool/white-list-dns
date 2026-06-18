# Milestone 1 Plan — Scaffolding: Always-NXDOMAIN Listener

**Status**: Planning complete, ready for implementation
**Roadmap**: [Implementation Roadmap](../briefs/2026-06-12-implementation-roadmap.md) — see
"Milestone 1 — Scaffolding: always-NXDOMAIN listener"

## Goal

A minimal running program that binds to a hard-coded local port and answers **every** UDP
and TCP query with a well-formed NXDOMAIN response, regardless of content, as if no domain
ever existed. No whitelist, no upstream, no configuration yet.

## Scope boundaries

**In scope:**

- 12-byte DNS header decoding (master reference §1.1)
- Question-section decoding: QNAME labels (no compression pointers — see below), QTYPE,
  QCLASS (master reference §1.2, §2.1, §2.3)
- NXDOMAIN response construction, echoing the question verbatim (master reference §4.1,
  §4.2, §4.4)
- UDP listener on a hard-coded local port
- TCP listener on the same port with 2-byte length-prefix framing (master reference §7.1)

**Explicitly out of scope (do not implement):**

- Compression-pointer parsing (master reference §2.2). The QNAME in a query is always the
  first name in the message and cannot legally contain a pointer (master reference §3.4,
  second paragraph). The parser for this milestone only needs the non-pointer path of the
  §2.3 algorithm: ordinary labels (length 1–63) terminated by a zero-length octet. If a
  length octet with bits `11` (a pointer) is encountered, treat it as a parse error for now
  — full pointer support is deferred to whichever later milestone needs it for RR-skipping.
- EDNS(0) / OPT detection (master reference §5). ARCOUNT is always written as `0x0000` in
  this milestone's responses, regardless of what the query's ARCOUNT was.
- Opcode gate, QDCOUNT validation, FORMERR, NOTIMP, BADVERS (master reference §3.1–§3.3,
  §5.5, §11 #8, #9, #10) — these belong to Milestone 2.
- Whitelist, upstream forwarding, configuration (Milestones 3, 4, 6).

**Parse-failure policy for this milestone:** if the parser cannot decode a header+question
(e.g. message shorter than 12 bytes, truncated name, reserved label-type bits, or a pointer
encountered), the listener sends **no response** for that message (drop). This matches the
"no crash; no response" half of the master reference's Phase 3 acceptance criterion (§12);
the "or a parseable FORMERR" alternative is Milestone 2's job. Do not implement FORMERR here.

## Core primitives and black-box module boundaries

Following the module map in `ai-context/guidelines/HASKELL_GUIDELINES.md`:

| Module             | Responsibility (this milestone)                                                       |
| ------------------ | ------------------------------------------------------------------------------------- |
| `DNS.Parser`       | Pure: raw `ByteString` → `Either ParseError ParsedQuery`                              |
| `DNS.Builder`      | Pure: `ParsedQuery` (+ raw query bytes) → NXDOMAIN response `ByteString`              |
| `DNS.Pipeline`     | Pure: combines Parser + Builder behind one function; encodes the parse-failure policy |
| `DNS.Listener.UDP` | IO: binds UDP socket, runs the pipeline per datagram                                  |
| `DNS.Listener.TCP` | IO: accepts TCP connections, applies §7.1 framing, runs the pipeline per message      |
| `app/Main.hs`      | Wires the two listeners to one hard-coded port                                        |

### The central primitive: the handler contract

The black-box boundary between "DNS logic" (pure, fully unit-tested) and "transport" (IO,
sockets) is a single pure function:

```haskell
-- in DNS.Pipeline
handleMessage :: ByteString -> Maybe ByteString
-- Nothing  = drop (parse failure)
-- Just bs  = send bs back as the response
```

Both `DNS.Listener.UDP` and `DNS.Listener.TCP` depend only on this signature. This means:

- The DNS logic (parser, builder, pipeline) is testable with zero sockets.
- Either listener could be rewritten from scratch (different socket library, different OS
  primitives) without touching `DNS.Parser`/`DNS.Builder`/`DNS.Pipeline`, and vice versa —
  satisfying the "replaceable component" principle.
- TCP framing is purely a transport concern: `DNS.Listener.TCP` strips/adds the 2-byte
  length prefix around calls to the same `handleMessage` that `DNS.Listener.UDP` calls
  directly on datagrams.

### Other primitives

- **Raw wire bytes** (`ByteString`) — the only representation of a DNS message that crosses
  the Parser/Builder/transport boundaries. Never introduce an intermediate textual or
  bit-record representation that callers depend on.
- **`ParsedQuery`** — the Parser's output primitive. For this milestone it needs to expose
  only what the Builder requires:
  - the raw query bytes (for the §4.2 verbatim question echo)
  - `questionEnd :: Int` — offset of the first byte after QCLASS (the end of the
    `[12, questionEnd)` range to echo, per master reference §3.4 / §4.2)
  - whatever header bits the builder must copy: ID (bytes 0–1) and the RD bit (byte 2,
    `AND 0x01`) — see §4.4 step 2
  - QNAME labels, QTYPE, QCLASS are part of `ParsedQuery` for completeness/testability even
    though this milestone's Builder doesn't need them individually (later milestones will).
- **`ParseError`** — typed sum, only the variants this milestone's code paths can produce
  (e.g. `Truncated`, `ReservedLabelType`, `UnsupportedCompressionPointer`, `NameTooLong`).
  Do not pre-create variants for Milestone 2/3 error cases (FORMERR causes, whitelist
  errors, etc.) — add them when the milestone that produces them is implemented.

## Implementation steps

Each numbered step that involves pure logic follows test-first: write the test against the
master reference's vectors, run it and confirm it fails (red), then implement until it
passes (green). Steps marked "scaffolding" (listeners, wiring) do not need tests per the
roadmap's milestone scope.

Unless otherise specified, production code should be in "library" source, i.e. in `./src`
(see cabal file to understand what is the role of `./src` file).
Notable exception is `Step 7`.

### Step 1 — `DNS.Parser`: header decoding

- **Test first** (`test/Main.hs`): decode the **Q1** vector (master reference §12, 29 bytes,
  ID `0x1234`, RD=1) and assert `ID == 0x1234`, `QR == 0`, `OPCODE == 0`, `RD == True`,
  `QDCOUNT == 1`, `ANCOUNT == NSCOUNT == ARCOUNT == 0`. Also test a message shorter than 12
  bytes → `Left Truncated`.
- Reference: master reference §1.1 (header field table and bit positions), RFC 1035 §4.1.1.
- Implement a `DnsHeader` record (or just the specific fields `ParsedQuery` needs — see
  primitives above) and the header-decoding portion of `parseQuery`.

### Step 2 — `DNS.Parser`: question decoding

- **Test first**: decode **Q1**'s question section and assert QNAME labels =
  `["example", "com"]`, QTYPE = 1, QCLASS = 1, `questionEnd == 29` (i.e. the whole 29-byte
  message is header + one question, nothing else). Also test:
  - a 12-byte header-only message with QDCOUNT=1 (question missing) → `Left Truncated`
    (master reference §12, Phase 1, second bullet)
  - Q1 with the label-length octet `0x07` replaced by `0x47` (top bits `01`) →
    `Left ReservedLabelType` (master reference §12, Phase 1, fifth bullet; RFC 6891 §5)
- Reference: master reference §1.2 (question section layout), §2.1 (label encoding,
  RFC 1035 §3.1), §2.3 (parsing algorithm — implement only the non-pointer path: the `len
  AND 0xC0 == 0xC0` branch should produce `Left UnsupportedCompressionPointer` rather than
  following the pointer, per "Scope boundaries" above).
- Implement the question-decoding portion of `parseQuery`, completing `ParsedQuery`.

### Step 3 — `DNS.Builder`: NXDOMAIN construction

- **Test first**: feed the parsed **Q1** (from Step 2) plus Q1's raw bytes into the builder
  and assert the output equals **R1-NX** exactly (master reference §12, byte-for-byte;
  29 bytes, `12 34 81 03 00 01 00 00 00 00 00 00 ...` echoing the question).
- Reference: master reference §4.1 (header field values for NXDOMAIN), §4.2 (verbatim
  question echo), §4.4 (byte construction sequence, steps 1–8 only — step 9, the OPT
  record, is out of scope for this milestone so ARCOUNT is always `0x0000`).
- Implement `buildNXDomain :: ParsedQuery -> ByteString` using `Data.ByteString.Builder`
  (per `HASKELL_GUIDELINES.md`).
- **Round-trip check** (master reference §12, Phase 2, last bullet — "every builder output
  fed back into the phase-1 parser parses without error"): add a test that feeds R1-NX
  (the expected output) back into `parseQuery` from Step 2 and asserts it succeeds. This is
  a regression check using the fixed R1-NX vector, not a property test — full
  property-based round-trip testing is appropriate once Milestone 2 adds FORMERR/NOTIMP
  builder paths.

### Step 4 — `DNS.Pipeline`: combine parser + builder

- **Test first**:
  - `handleMessage <Q1 bytes> == Just <R1-NX bytes>`
  - `handleMessage <11-byte garbage> == Nothing`
  - `handleMessage <Q1 with reserved-label-type byte> == Nothing`
- No new reference material — this step wires Steps 1–3 together and encodes the
  parse-failure policy from "Scope boundaries" above.
- Implement `handleMessage :: ByteString -> Maybe ByteString` as `either (const Nothing)
  (Just . buildNXDomain) . parseQuery`.

### Step 5 — `DNS.Listener.UDP` (scaffolding, no tests required)

- Reference: master reference §3 intro (processing pipeline framing — for this milestone
  every message goes straight to `handleMessage`), RFC 1035 §4.2.1 (UDP transport).
- Black-box interface:
  ```haskell
  runUDP :: PortNumber -> (ByteString -> Maybe ByteString) -> IO ()
  ```
- Implementation: open a UDP socket bound to the given port, loop on `recvFrom`, call the
  handler, and `sendTo` the result back to the sender's address if `Just`; if `Nothing`,
  do nothing and continue the loop. Choose a non-privileged hard-coded port (e.g. in the
  `5xxxx` range — document the chosen value in the module and in this plan's "Open
  questions" once decided) since binding port 53 typically requires elevated privileges;
  configurability comes in Milestone 6. **UPDATE (2026-06-18)**: The roadmap has been
  updated — Milestone 5 (CNAME dynamic allowlist) was removed, and the former
  Milestone 6 (configuration) is now Milestone 5.
- **Dependency note**: this requires the `network` package (`Network.Socket`,
  `Network.Socket.ByteString`), which is not yet in `white-list-dns.cabal`. **Discuss this
  addition with the user before editing the cabal file** — do not add it unilaterally, even
  though `HASKELL_GUIDELINES.md` anticipates it.

### Step 6 — `DNS.Listener.TCP` (scaffolding, no tests required)

- Reference: master reference §7.1 (framing — read sequence and write sequence), §7.2
  (concurrent connections, RFC 1035 §4.2.2).
- Black-box interface:
  ```haskell
  runTCP :: PortNumber -> (ByteString -> Maybe ByteString) -> IO ()
  ```
- Implementation: accept loop on the given port; for each connection, fork a handler
  (e.g. `Control.Concurrent.forkIO` from `base` — sufficient for this milestone's
  scaffolding; do not add `async`/`stm` yet) that repeatedly: reads exactly 2 octets for the
  length prefix (abandon the connection if the stream ends first), reads exactly N octets,
  calls the handler, and — if `Just response` — writes the 2-byte big-endian length prefix
  of the response followed by the response bytes. If the handler returns `Nothing`, per
  this milestone's drop policy, write nothing for that message but keep the connection open
  for subsequent framed messages.
- Same `network` dependency note as Step 5 — one discussion with the user covers both.

### Step 7 — `app/Main.hs`: orchestration

- Wire `runUDP` and `runTCP` to the same hard-coded port and `handleMessage`, running both
  concurrently (e.g. `Control.Concurrent.forkIO` for one and run the other on the main
  thread, or both forked with the main thread waiting — pick the simplest correct option;
  `base` concurrency primitives are sufficient, no new dependency needed beyond Steps 5/6's
  `network`).
- Update `white-list-dns.cabal`:
  - add `exposed-modules:` entries for `DNS.Parser`, `DNS.Builder`, `DNS.Pipeline`,
    `DNS.Listener.UDP`, `DNS.Listener.TCP` in the `library` stanza
  - add `network` to `build-depends` for the `library` stanza (and the executable stanza
    only if `app/Main.hs` calls `Network.Socket` directly — prefer keeping socket calls
    inside the listener modules so the executable doesn't need the dependency directly)
  - **only after the Step 5/6 discussion with the user is resolved**

### Step 8 — Manual verification

- `task build` then `task run` (or `cabal run`) to start the program.
- From another terminal, send a query to the hard-coded port over UDP and TCP and confirm
  an NXDOMAIN response, e.g. with `dig`:
  ```
  dig @127.0.0.1 -p <port> example.com
  dig @127.0.0.1 -p <port> +tcp example.com
  ```
  Expected: `status: NXDOMAIN`, question section echoing `example.com. IN A`, no answer/
  authority/additional records.
- Run `task test` and confirm all unit tests from Steps 1–4 pass, and `task fmt` to format
  any new/edited `.hs` files with fourmolu.

## Open questions for the implementing agent

- Exact hard-coded port number (Step 5) — pick one, document it in code and update this
  plan or the corresponding session-summary file with the choice.
- Confirm the `network` package addition with the user (Steps 5/6/7) before touching
  `white-list-dns.cabal`.

## Navigation

- ← Back to [Implementation Roadmap](../briefs/2026-06-12-implementation-roadmap.md)
- → Implementation summary: [2026-06-12-01-milestone-1.md](2026-06-12-01-milestone-1.md)
- → Commit message: [2026-06-12-01-milestone-1-commit-msg.md](2026-06-12-01-milestone-1-commit-msg.md)
- → Master reference sections used: §1.1, §1.2, §2.1, §2.3, §3.4, §4.1, §4.2, §4.4, §7.1,
  §7.2, §12 (Phase 1/2 vectors and acceptance criteria)
  (`docs/dns-whitelist-proxy-master-reference.md`)
- → RFCs referenced: RFC 1035 §3.1, §4.1.1, §4.1.2, §4.2.1, §4.2.2; RFC 2308 §1, §2.1;
  RFC 6891 §5 (reserved label types)
