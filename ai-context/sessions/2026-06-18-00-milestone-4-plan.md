# Milestone 4 Plan — Upstream Forwarding: End-to-End Resolution

**Status**: Planned
**Roadmap**: [Implementation Roadmap](../briefs/2026-06-12-implementation-roadmap.md) — see
"Milestone 4 — Upstream forwarding: end-to-end resolution"

## Decisions made during plan review

_(If, while reviewing this plan in plan mode, the implementing agent asks the user
clarifying questions and the answers change scope or design choices below, the
**first action after switching to build mode** must be to record those decisions in
this section — before writing any code. Keep this section empty/absent until that
happens.)_

The following design questions were already resolved with the user while writing this
plan (not left for the implementing agent to re-litigate, but recorded here for
traceability):

1. **New dependencies**: add `async` and `stm` to `white-list-dns.cabal` (library and
   test-suite stanzas as needed). `stm` backs the rewritten-ID counter (see #5) and any
   other shared mutable state introduced below; `async` is used for the per-datagram
   concurrency in the UDP listener and for the upstream-attempt timeout/cancellation
   logic, in place of raw `forkIO` + manual `threadDelay`/`System.Timeout` juggling.
2. **Demux model**: per-query ephemeral UDP socket. Each forwarded query opens its own
   fresh UDP socket (OS-assigned source port), sends once, waits for a matching reply on
   that socket, then closes it. There is **no shared upstream-facing socket and no
   global pending-query table** — the OS already isolates one in-flight query's replies
   from another's via the ephemeral port, so the master reference §9.2 "pending-query
   table keyed by outgoing ID" is unnecessary under this model. The remaining purpose of
   the ID rewrite (below) is narrowed to "fresh per-attempt identifier", not "key into a
   shared table".
3. **Pipeline contract change**: `DNS.Pipeline.handleMessage` changes from
   `ByteString -> Maybe ByteString` to `ByteString -> IO (Maybe ByteString)`. Both
   listener modules (`DNS.Listener.UDP`, `DNS.Listener.TCP`) change their handler
   parameter type to match. This is a deliberate, documented break of the contract
   recorded in `ai-context/architecture/02-module-decisions.md` — forwarding requires
   network I/O, so the handler can no longer be pure. `DNS.Listener.TCP` already runs
   each connection in its own thread, so this change is transparent to it; the
   description of what changed and why goes in `02-module-decisions.md` as part of
   this milestone (see step 10).
4. **UDP listener concurrency**: `DNS.Listener.UDP.runUDP` gains per-datagram
   concurrency — each received datagram is handled in its own lightweight thread
   (via `async`), mirroring `DNS.Listener.TCP`'s existing per-connection `forkIO`. Without
   this, one client's in-flight forward (up to ~6s worst case per §9.3) would stall every
   other UDP client's queries, since the current `runUDP` loop is strictly
   receive-then-handle-then-loop.
5. **ID rewrite source**: per master reference §9.2 strategy (b), the proxy rewrites the
   query's 2-byte ID before forwarding and restores the original on reply. Rather than
   adding a `random` package dependency, the rewritten ID comes from a single
   process-wide `TVar Word16` counter, incremented atomically (wrapping at 65535) per
   forwarded query. This is **not** cryptographically random — document this explicitly
   in `DNS.Forwarder`'s haddock and in `02-module-decisions.md` — but it satisfies the
   actual remaining need (a fresh identifier distinct from whatever the client sent) now
   that per-query sockets (decision #2) already provide the port-level anti-spoofing
   benefit the random-ID recommendation was chiefly aimed at.
6. **Upstream addresses**: hardcoded in `DNS.Forwarder`'s source as
   `[("8.8.8.8", 53), ("1.1.1.1", 53)]` (master reference §9.4 default plus one
   fallback), exactly mirroring Milestone 3's precedent of hardcoding the whitelist
   directly in source ahead of Milestone 6's configuration work. No CLI flag, config
   value, or "seam for later" — Milestone 6 changes `DNS.Forwarder`'s internals only.

## Goal

Make the proxy a fully functional resolver for whitelisted names: allowed queries are
forwarded to a configured (for now, hardcoded) upstream resolver and the response is
relayed back byte-transparently (master reference §3.6), while blocked names continue to
receive the NXDOMAIN behavior built in Milestones 1–3. The observable behavior changes
from "allowed names get a SERVFAIL placeholder" (Milestone 3) to "allowed names resolve
end-to-end against a real upstream, with SERVFAIL reserved for genuine upstream failure".

## Scope boundaries

**In scope:**

- A new `DNS.Forwarder` module (per `ai-context/guidelines/HASKELL_GUIDELINES.md`'s
  module map, this is phase 5) responsible for:
  - Sending a query to one upstream address over UDP via a fresh ephemeral socket,
    waiting up to the per-attempt timeout for a reply whose ID and question match what
    was sent (master reference §9.1 step 2, §9.2), and returning that reply or timing
    out.
  - Retrying across upstream addresses per master reference §9.3: 2s per-attempt
    timeout, up to 2 retries (3 attempts total), preferring the _other_ configured
    upstream before re-asking the same address — i.e. attempt order `U0, U1, U0` for the
    two hardcoded upstreams.
  - ID rewrite (decision #5) on the outgoing query and restoration of the original ID on
    the bytes relayed back to the client (master reference §3.6, §9.2).
  - TC-bit handling: if the UDP reply has TC=1, retry that _same_ upstream over TCP
    (length-prefixed per §7.1, on the proxy↔upstream leg) and relay the TCP response
    instead, never relaying the truncated UDP response (master reference §9.1 step 5,
    RFC 2181 §9).
  - SERVFAIL synthesis when all attempts (UDP retries + the TC-triggered TCP attempt, if
    any) are exhausted, reusing the **existing** `DNS.Builder.buildServFail` from
    Milestone 3 unchanged (master reference §9.1 step 6).
- Wiring `DNS.Pipeline`'s `SendAllowedPlaceholder` branch to actually call
  `DNS.Forwarder` instead of unconditionally building SERVFAIL. The constructor itself
  may be renamed (e.g. `SendAllowed`) since "placeholder" no longer describes its
  behavior — pick a name and document it in `02-module-decisions.md`.
- The pipeline/listener IO contract change (decision #3) and UDP listener concurrency
  change (decision #4), including updating
  `ai-context/architecture/02-module-decisions.md` to describe both.
- Unit tests for `DNS.Forwarder`'s retry/fallback/TC sequencing logic against a
  **simulated** upstream (master reference §12 Phase 5's own framing: "exercised against
  simulated upstream behavior rather than real sockets"), per the existing
  mock-the-effect-via-typeclass-or-record-of-functions convention in
  `ai-context/guidelines/HASKELL_GUIDELINES.md`.
- A small number of real-socket integration tests (or a manual `task run` + `dig`
  verification script, see step 9) to confirm the real `Network.Socket`-backed
  implementation actually works end-to-end — the guidelines reserve real sockets for
  cases a mock can't cover, and "does this actually talk UDP/TCP to a real upstream" is
  exactly such a case.
- Updating `white-list-dns.cabal`: add `async` and `stm` to the library's
  `build-depends` (and the test-suite's, if the tests exercise `DNS.Forwarder`'s real
  concurrency primitives directly — likely not needed if tests inject a fake transport,
  see step 2), and add `DNS.Forwarder` to `exposed-modules`.

**Explicitly out of scope (do not implement):**

- Configuration of upstream addresses, timeouts, or retry counts (master reference §9.4,
  Milestone 6) — these stay hardcoded per decision #6. **UPDATE (2026-06-18)**:
  The roadmap has been updated — Milestone 5 (CNAME dynamic allowlist) was removed,
  and the former Milestone 6 (configuration) is now Milestone 5. Where this document
  mentions "Milestone 6" for configuration, it now refers to "Milestone 5".
- The "batting average" optimization of remembering the last-working upstream as the new
  first choice (master reference §9.4, described there as optional) — every query starts
  the attempt sequence at `U0` regardless of recent history. Do not add a `TVar` or any
  other shared state for this; it is not needed for this milestone's acceptance criteria
  and would be unused complexity.
- Connection/socket pooling for the upstream TCP leg — open a fresh TCP connection per
  TC-triggered retry and close it after one response, per master reference §9.1 step 5's
  "close (or pool)" allowing either; pooling is not required and adds state this
  milestone doesn't need.
- ~~CNAME chasing / the dynamic allowlist (master reference §8.7, §15) — Milestone 5b.~~ **UPDATE (2026-06-18)**: Milestone 5 (CNAME dynamic allowlist) has been removed from the
  roadmap because DNS responses already include CNAME target addresses, making this feature
  unnecessary.
- Any change to the NOTIMP/FORMERR/BADVERS/NXDOMAIN routing or construction logic for
  _blocked_ or malformed queries — those paths are untouched; only the previously-stubbed
  allowed-and-no-upstream-yet path changes.
- TCP **listener** changes beyond the handler-type signature change in decision #3 —
  `DNS.Listener.TCP`'s framing/connection-management logic (already implemented in
  Milestone 1/2) is correct as-is and forwarding reuses it unchanged on the client-facing
  leg; only the proxy-as-TCP-_client_ leg to the upstream (inside `DNS.Forwarder`) is new
  code.
- Any whitelist or normalisation logic changes — `DNS.Whitelist` is untouched.

## Core primitives and black-box module boundaries

| Module             | Responsibility (this milestone)                                                                                                                                                                                                                                                                                                                                                                          |
| ------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `DNS.Forwarder`    | New. Effectful: send/retry/fallback/TC-retry sequencing against upstream(s); SERVFAIL on exhaustion. Depends on `DNS.Builder` for SERVFAIL only — never touches `DNS.Whitelist` or routing decisions.                                                                                                                                                                                                    |
| `DNS.Pipeline`     | `decide`/`buildResponse` become IO-aware where the allowed branch is concerned; calls `DNS.Forwarder` instead of unconditionally building SERVFAIL.                                                                                                                                                                                                                                                      |
| `DNS.Listener.UDP` | Handler type becomes `ByteString -> IO (Maybe ByteString)`; gains per-datagram concurrency via `async`.                                                                                                                                                                                                                                                                                                  |
| `DNS.Listener.TCP` | Handler type becomes `ByteString -> IO (Maybe ByteString)`; otherwise unchanged (already per-connection-threaded).                                                                                                                                                                                                                                                                                       |
| `DNS.Builder`      | Unchanged — `buildServFail` already exists from Milestone 3 and is reused as-is.                                                                                                                                                                                                                                                                                                                         |
| `DNS.Parser`       | Unchanged in its exported surface; `DNS.Forwarder` reuses `parseQuery` internally to validate that a candidate upstream reply's ID/question match the outgoing query (§9.1 step 2), but does not add new exports — confirm during implementation whether the existing exports suffice (they should: `pqId`, `pqQName`, `pqQType`, `pqQClass` are all already exposed via `ParsedQuery`'s record fields). |

### The primitive: a single forwarding attempt, abstracted for testability

Per the Haskell guidelines' effectful-code testing convention ("mock the effect via a
typeclass or record-of-functions interface"), `DNS.Forwarder`'s retry/fallback/TC
sequencing logic (the part with actual decisions worth testing) must not be hard-wired
to `Network.Socket`. Introduce a record of functions representing "the ability to talk to
one upstream", and have the retry logic depend only on that record:

```haskell
-- in DNS.Forwarder
data Transport = Transport
  { udpAttempt
      :: HostName
      -> PortNumber
      -> ByteString          -- the (ID-rewritten) query to send
      -> (ByteString -> Bool) -- predicate: does a candidate reply match this query?
      -> IO (Maybe ByteString)
      -- ^ Send once over a fresh ephemeral UDP socket; loop receiving and discarding
      -- non-matching datagrams until either a match arrives or the 2s budget (§9.3)
      -- expires; return the first match or Nothing on timeout.
  , tcpAttempt
      :: HostName
      -> PortNumber
      -> ByteString          -- the length-framed query to send (prefix included)
      -> IO (Maybe ByteString)
      -- ^ Open a TCP connection, write the framed query, read one framed response,
      -- close. Nothing on connect failure or timeout.
  }
```

- The **production** `Transport` lives in `DNS.Forwarder` and is built from
  `Network.Socket`/`Network.Socket.ByteString`, using `async`'s `race` (or `timeout`-style
  combinator) against the 2-second budget rather than manual `forkIO`+`MVar` bookkeeping.
- The **test** `Transport` (in `test/Main.hs`, or a `test/`-local helper module) is built
  from pure `IORef`/`MVar`-backed canned responses and `threadDelay`-based simulated
  timeouts — no real sockets — to exercise the retry/fallback/TC sequencing
  deterministically (master reference §12 Phase 5's framing).
- The retry/fallback/TC/SERVFAIL sequencing function itself takes a `Transport` as a
  parameter:

  ```haskell
  forward :: Transport -> ParsedQuery -> ByteString -> IO ByteString
  -- ^ The full query bytes (for relaying upstream and for ID rewrite) plus the already-
  -- parsed query (for building SERVFAIL on exhaustion, and for the response-matching
  -- predicate). Always returns *something* to send to the client: either a relayed
  -- upstream reply or a synthesized SERVFAIL.
  ```

This mirrors the same pattern already used in `DNS.Pipeline` for testability — most of
the interesting logic (attempt ordering, TC handling, when to give up) is testable
without any network I/O, and only a thin production `Transport` touches real sockets.

### ID rewrite and restoration

A module-level `TVar Word16` (decision #5), initialized once, e.g.:

```haskell
nextRewriteId :: TVar Word16
-- created via unsafePerformIO + NOINLINE, OR threaded explicitly from app/Main.hs and
-- passed down — prefer the latter if it doesn't meaningfully complicate the call chain;
-- raise with the user during implementation if it does, since this is exactly the kind
-- of "is this premature plumbing" judgment call the black-box principles ask for.
```

Decide during implementation whether this counter is threaded explicitly (constructed in
`app/Main.hs`, passed into `DNS.Forwarder`'s entry point alongside the `Transport`) or
created once via a top-level `IO` action invoked by the production `Transport`'s
constructor. Explicit threading is more honest about where mutable state lives (consistent
with the project's "no hidden global state" instincts) and is the preferred default —
only fall back to a top-level `unsafePerformIO`-backed `TVar` if threading it through
turns out to meaningfully complicate `app/Main.hs` wiring, and document whichever choice
is made in `02-module-decisions.md`.

Rewrite/restore mechanics: write the fresh ID into the outgoing query's first two bytes
(same byte-splicing approach the existing builders use for header fields — see
`DNS.Builder` for the established idiom of constructing `ByteString`s via
`Data.ByteString.Builder`), and on receiving a matching reply, splice the _original_
ID back into the first two bytes of the relayed response before it goes to the client.

## Third-party library decisions (resolved above, restated for the record)

- **Add `async`** (library `build-depends`): used for (a) per-datagram concurrency in
  `DNS.Listener.UDP.runUDP`, and (b) timeout/race logic in `DNS.Forwarder`'s production
  `Transport` (e.g. `Control.Concurrent.Async.race (threadDelay budget) (recvFrom ...)`
  or equivalent). Confirmed with the user; no further discussion needed.
- **Add `stm`** (library `build-depends`): used for the rewritten-ID counter (decision
  #5). Confirmed with the user; no further discussion needed.
- **Do not add `random`**: superseded by the `stm`-counter approach (decision #5).
- If, during implementation, any _other_ new library need surfaces (e.g. a timeout
  helper that turns out to need something beyond `async`/`base`), stop and raise it with
  the user before writing code that depends on it, per the existing guideline in
  `ai-context/guidelines/HASKELL_GUIDELINES.md` ("Adding Dependencies & Language
  Extensions").

## Implementation steps

Each step involving pure or fake-transport-backed logic follows test-first: write the
test (red), implement (green). Production code lives in `src/`; tests live in `test/`.

### Step 1 — Update `white-list-dns.cabal`

- Add `async` and `stm` to the `library` stanza's `build-depends`.
- Add `DNS.Forwarder` to the `library` stanza's `exposed-modules`.
- Only add `async`/`stm` to the `test-suite` stanza's `build-depends` if the tests end up
  constructing real `async`/`stm` values directly (likely yes, if the fake `Transport`
  or test harness uses `async`'s `race`/`concurrently` to simulate concurrent clients —
  decide while writing step 7's tests).

### Step 2 — `DNS.Forwarder`: types and the fake `Transport` test harness

- Define `Transport`, `udpAttempt`, `tcpAttempt`, and `forward` as sketched above (types
  only at this point; `forward` can start as a stub returning SERVFAIL unconditionally,
  matching Milestone 3's prior behavior, to keep the build green before the real logic
  lands).
- In `test/Main.hs` (or a new `test/FakeTransport.hs` if it grows large enough to
  warrant its own file — judgment call, keep it in `Main.hs` unless it's unwieldy),
  build a fake `Transport` constructor, e.g.:

  ```haskell
  fakeTransport :: [Maybe ByteString] -> IO Transport
  -- ^ Takes a scripted sequence of UDP-attempt outcomes (Nothing = timeout,
  -- Just bytes = this datagram arrives), one per call to udpAttempt, via an
  -- IORef-backed counter. tcpAttempt similarly scriptable, separately.
  ```

  Keep the scripting mechanism as simple as the tests need — an `IORef [Maybe
  ByteString]` consumed one element per call is enough; don't build a more general
  mocking framework than this milestone's test cases require.
- Reference: `ai-context/guidelines/HASKELL_GUIDELINES.md` ("mock the effect via a
  typeclass (or record-of-functions) interface").

### Step 3 — `DNS.Forwarder`: single-upstream attempt and response matching

- **Test first**: a pure-ish helper (no sockets involved — operates on `ByteString`)
  that, given the original outgoing `ParsedQuery` (with its rewritten ID) and a candidate
  reply's bytes, returns `True` only if the reply parses, has QR=1, and its ID/QNAME/
  QTYPE/QCLASS match what was sent (master reference §9.1 step 2, RFC 1035 §7.3).
  - Cases: matching reply → `True`; wrong ID → `False`; right ID but different question
    (e.g. a stale/spoofed reply for a different name) → `False`; a reply that doesn't even
    parse as a DNS message → `False` (no crash).
- Reference: master reference §9.1 step 2, §3.6 ("Why ID is the only legal rewrite"),
  RFC 1035 §7.3 (response-processing match rule).
- Implement this matching predicate (a candidate name like `responseMatches :: ParsedQuery
  -> ByteString -> Bool`) reusing `DNS.Parser.parseQuery` — note this means
  `DNS.Forwarder` depends on `DNS.Parser`, which is already the case transitively via
  `ParsedQuery`.

### Step 4 — `DNS.Forwarder`: attempt sequencing (UDP retries across upstreams)

- **Test first**, using the fake `Transport` from step 2:
  - First attempt succeeds (matching reply on `U0`) → `forward` returns that reply
    relayed (ID restored), no further attempts made (assert the fake transport was
    called exactly once).
  - First attempt times out, second (on `U1`) succeeds → returns `U1`'s reply, called
    exactly twice, second call targets the _other_ upstream (assert via the fake
    transport recording which `HostName`/`PortNumber` it was called with).
  - All three attempts (`U0, U1, U0`) time out → `forward` returns the
    `DNS.Builder.buildServFail` bytes for the original query (assert byte-equality with
    calling `buildServFail` directly on the same `ParsedQuery`/`OptInfo`).
  - A reply arrives but fails the step-3 matching predicate (e.g. wrong ID) → treated as
    "this attempt produced nothing usable", i.e. the sequencing continues to the next
    attempt rather than relaying the mismatched bytes. (This exercises the fake
    transport's "matching predicate" parameter actually being honored — the fake
    transport should itself call the passed-in predicate against its scripted bytes,
    not just unconditionally return them, or this test can't distinguish "real
    matching" from "always returns whatever's scripted".)
- Reference: master reference §9.1 steps 1-3, §9.3 (timeout 2s, 2 retries, prefer other
  upstream), §9.4 (upstream list, first address primary).
- Implement the attempt-ordering logic (`[U0, U1, U0]` for the two hardcoded upstreams)
  and the give-up-to-SERVFAIL fallback.

### Step 5 — `DNS.Forwarder`: TC-bit handling (UDP→TCP retry on truncation)

- **Test first**, using the fake `Transport`:
  - UDP attempt returns a matching reply with TC=1 → `forward` calls `tcpAttempt` against
    the _same_ upstream that produced the truncated reply (assert which address/port),
    with the same (ID-rewritten) query, length-framed; the TCP reply (scripted via the
    fake) is what gets relayed, not the truncated UDP one.
  - TCP attempt also fails/times out after a TC=1 UDP reply → falls through to SERVFAIL
    (does not re-attempt UDP — master reference §9.1 step 5 treats the TC=1 UDP reply as
    final for that upstream, only escalating to TCP, never silently relaying the
    truncated datagram).
  - A reply with TC=0 is relayed directly without ever calling `tcpAttempt` (assert the
    fake's TCP path was never invoked).
- Reference: master reference §9.1 step 5, §7.1 (TCP framing — reuse the same 2-byte
  length-prefix logic `DNS.Listener.TCP` already implements for the server side; if it's
  not already factored into a reusable helper, extract one shared by both, since the
  framing algorithm is identical on both legs — this is exactly the kind of "obviously
  correct, small extraction" the Milestone 3 plan flagged as acceptable, as opposed to a
  larger speculative refactor), RFC 2181 §9 (truncated UDP reply must not be relayed).

### Step 6 — `DNS.Forwarder`: ID rewrite and restoration end-to-end

- **Test first**: given an outgoing query with original ID `0x1234`, `forward` sends a
  query to the fake transport whose first two bytes are _not_ `0x1234` (i.e. it was
  rewritten); the fake transport's scripted reply uses that rewritten ID; the final
  bytes `forward` returns have `0x1234` restored in the first two bytes.
- **Property test** (genuinely the right shape for QuickCheck, per the existing
  `propertyTests` style in `test/Main.hs`): for any original ID and any sequence of
  forwarded queries, every rewritten ID actually used is distinct from the previous one
  issued by the same counter (the wrap-at-65535 case is worth an explicit example test
  too, not just relying on the property to hit it by chance — seed the counter near
  the wraparound boundary in a dedicated test).
- Reference: master reference §9.2 strategy (b), §3.6 decision #5 above.
- Implement the `TVar Word16` counter and the byte-splice rewrite/restore helpers
  (likely small, `Data.ByteString`-index-based — same idiom as `DNS.Parser`'s
  `readWord16BE`, but for _writing_ two bytes; check whether `DNS.Builder` already has a
  reusable big-endian-Word16-write helper before adding a new one).

### Step 7 — `DNS.Listener.UDP`: per-datagram concurrency and IO handler type

- **Test first** (likely an integration-style test rather than a unit test — judgment
  call during implementation on whether this needs `async`'s `concurrently`/`mapConcurrently`
  against a real-but-localhost socket, since this is exactly the kind of thing the
  guidelines say real sockets are warranted for): start `runUDP` with a handler that
  sleeps for some milliseconds before responding; send two datagrams back-to-back from
  a test client; assert both responses arrive without the second waiting for the
  first's full sleep duration (proves concurrency actually happens, not just that the
  type signature changed).
- Reference: master reference §12 Phase 3's existing 100-concurrent-queries vector
  (re-run against the new concurrent implementation to confirm it still holds, now under
  real concurrency rather than fast sequential processing).
- Implement: change `runUDP`'s handler parameter to `ByteString -> IO (Maybe
  ByteString)`; wrap the per-datagram `handler msg >>= ...` call in `async` (e.g.
  `Control.Concurrent.Async.async` fire-and-forget per datagram, mirroring
  `DNS.Listener.TCP`'s `forkIO` per connection — use `async` rather than `forkIO` here
  specifically because it's already a dependency and gives structured-concurrency
  exception propagation for free, which raw `forkIO` does not).

### Step 8 — `DNS.Listener.TCP` and `DNS.Pipeline`: IO handler type change

- `DNS.Listener.TCP.runTCP`'s handler parameter changes to `ByteString -> IO (Maybe
  ByteString)`; `serveConnection`'s `case handler msg of` becomes `handler msg >>= \case`
  (or equivalent) — no concurrency change needed here, since each connection already
  runs in its own thread.
- `DNS.Pipeline.handleMessage` changes to `ByteString -> IO (Maybe ByteString)`.
  `decide` stays pure (`ByteString -> Maybe QueryDecision` — the _routing_ decision,
  including the whitelist check, has no I/O in it and should stay that way);
  `buildResponse` becomes `QueryDecision -> IO ByteString`, where every existing pure
  builder call is wrapped in `pure` except the (renamed, per decision #3's note)
  allowed-branch case, which calls `DNS.Forwarder.forward` for real.
- **Test first**: existing Milestone 1-3 `handleMessage`/`buildResponse` tests need their
  call sites updated to run in `IO` (e.g. via `tasty-hunit`'s `IO ()` test actions, which
  the test suite's `type: exitcode-stdio-1.0` already supports) — these should otherwise
  assert byte-identical results to before, proving the IO-ification didn't change
  behavior for the non-forwarding paths. Add one new test: an allowed query against a
  `DNS.Forwarder.forward` built from a fake `Transport` that always succeeds, asserting
  `handleMessage` returns the relayed bytes rather than SERVFAIL.
- Reference: master reference §3 (pipeline ordering, unchanged), `02-module-decisions.md`
  (the `handleMessage` contract entry needs rewriting per decision #3).

### Step 9 — Wire `DNS.Forwarder` into `app/Main.hs` and manual verification

- `app/Main.hs` constructs the production `Transport`, the ID-rewrite `TVar` (if
  threaded explicitly per the step-6 note), and passes the resulting `forward` function
  (or a partially-applied closure over it) down to `DNS.Pipeline`/the listeners. This is
  wiring only, per the `app/` hard rule in the Haskell guidelines — no new logic here.
- Manual verification with `task run` (or `cabal run`) on the existing hard-coded port
  (15353):

  ```bash
  # 1. Allowed name now resolves end-to-end (was SERVFAIL placeholder before this milestone)
  dig @127.0.0.1 -p 15353 +noedns example.com
  # Expected: status: NOERROR, ANCOUNT >= 1, real A record(s) for example.com

  dig @127.0.0.1 -p 15353 +noedns google.com
  dig @127.0.0.1 -p 15353 +noedns haskell.org
  # Expected: same — real resolution via the upstream

  # 2. Subdomain of an allowed name also resolves (suffix match, unchanged from Milestone 3)
  dig @127.0.0.1 -p 15353 +noedns www.example.com

  # 3. Non-whitelisted name: unchanged NXDOMAIN behavior
  dig @127.0.0.1 -p 15353 +noedns notexample.com
  # Expected: status: NXDOMAIN, ARCOUNT: 0

  # 4. EDNS(0) still works on the forwarding path
  dig @127.0.0.1 -p 15353 +edns=0 example.com
  # Expected: status: NOERROR, OPT pseudo-section present, real answer

  # 5. TCP path resolves identically
  dig @127.0.0.1 -p 15353 +tcp +noedns example.com
  # Expected: status: NOERROR, same answer as the UDP case

  # 6. Concurrency: fire several allowed + blocked queries in parallel, confirm none
  #    cross-wire and none block on each other noticeably
  for h in example.com notexample.com google.com evil.test haskell.org; do
    dig @127.0.0.1 -p 15353 +noedns "$h" +short &
  done; wait
  ```

  (Simulating a black-holed/unreachable upstream and a TC=1 reply for manual
  verification is impractical without a controlled fake DNS server; rely on the
  step 4/5 fake-`Transport` unit tests for those cases, and treat this manual pass as
  confirmation that the _real_ `Transport` talks to a real upstream correctly.)

- Run `task test` (or `cabal test`) and confirm all Milestone 1-4 tests pass, and
  `task fmt` to format any new/edited `.hs` files with fourmolu.

### Step 10 — Architecture documentation review

After implementation:

1. **`ai-context/architecture/02-module-decisions.md`**: add/update entries for:
   - The `handleMessage`/listener-handler contract change from
     `ByteString -> Maybe ByteString` to `ByteString -> IO (Maybe ByteString)`, and why
     (forwarding requires real I/O; this supersedes the existing entry describing the
     pure contract — update it in place rather than leaving a stale description).
   - Why there is no shared pending-query table (the per-query-ephemeral-socket demux
     decision, and what that simplifies away relative to the master reference's literal
     §9.2 description).
   - Why the rewritten ID comes from an `stm` counter rather than a random-number
     library, and the resulting narrowing of what that rewrite actually buys
     (uniqueness, not unpredictability).
   - The renamed `SendAllowedPlaceholder` constructor (if renamed) and why.
2. **`ai-context/architecture/00-architecture-index.md`**: add a pointer to master
   reference §9 (upstream resolver communication) if not already referenced.
3. Run `dprint fmt` on any `.md` file touched.

## Open questions for the implementing agent

- Whether the ID-rewrite `TVar` is threaded explicitly from `app/Main.hs` or created via
  a top-level `unsafePerformIO`-backed binding inside `DNS.Forwarder` (see the note under
  "ID rewrite and restoration" above) — make the call based on how much it complicates
  the wiring, and document the choice.
- Whether the TCP-framing length-prefix logic should be extracted into a small shared
  helper used by both `DNS.Listener.TCP` (server leg) and `DNS.Forwarder` (client leg to
  upstream), per step 5's note — only do this if it's a small, obviously-correct
  extraction; otherwise duplicate the few lines involved rather than forcing a shared
  module boundary into this milestone.
- Whether `async`/`stm` need to be added to the test-suite's `build-depends` in
  `white-list-dns.cabal` (step 1) — depends on how the fake `Transport`/concurrency tests
  end up being written.
- Exact naming for the renamed `SendAllowedPlaceholder` constructor (decision #3's note)
  — pick something that reads correctly now that the branch does real forwarding, and
  carry the new name through `02-module-decisions.md`.

## Navigation

- ← Back to [Implementation Roadmap](../briefs/2026-06-12-implementation-roadmap.md)
- → Master reference sections used: §3.6 (forwarding rewrite rules), §7.1 (TCP framing,
  reused for the upstream leg), §9 (upstream resolver communication, all subsections),
  §12 Phase 5 (acceptance criteria) (`docs/dns-whitelist-proxy-master-reference.md`)
- → Related plans: [Milestone 1 plan](2026-06-12-01-milestone-1-plan.md),
  [Milestone 2 plan](2026-06-17-00-milestone-2-plan.md),
  [Milestone 3 plan](2026-06-17-01-milestone-3-plan.md)
- → Haskell patterns: `ai-context/guidelines/HASKELL_GUIDELINES.md`
- → Existing module decisions: `ai-context/architecture/02-module-decisions.md`
