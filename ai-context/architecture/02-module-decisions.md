# Module Design Decisions

Records design choices that aren't obvious from reading the code alone — the
"why" behind a module boundary or interface shape. See
`01-domain-explanation.md` for the overall data flow and
`docs/dns-whitelist-proxy-master-reference.md` for wire-protocol byte layouts.

## `DNS.Pipeline`'s `handleMessage :: ByteString -> IO (Maybe ByteString)`

The listener modules (UDP/TCP) depend on exactly one function. `Nothing`
means "drop, no response possible" (message shorter than the 12-byte
header — there's no ID to copy into a reply); `Just bytes` is always a
complete, well-formed response. This keeps the listeners ignorant of DNS
semantics entirely: they don't know what NXDOMAIN, FORMERR, or BADVERS are,
only "send these bytes back, or don't."

The contract was pure (`ByteString -> Maybe ByteString`) through Milestone
3. Milestone 4 made it `IO` because the whitelisted-name path now calls
`DNS.Forwarder.forward`, which does real socket I/O against an upstream
resolver. `handleMessage` itself stays a thin `traverse` over `decide`
(still pure) and `buildResponse` (now `QueryDecision -> IO ByteString`,
but only `SendAllowed` actually performs effects — every other branch
is `pure` over the existing pure builders). `DNS.Pipeline` only depends
on a `Forward` function-shape alias, never on `DNS.Forwarder`'s
`Transport`/`TVar` plumbing directly (see below).

## `QueryDecision` as an internal routing type

`DNS.Pipeline` splits `handleMessage` into `decide :: ByteString -> Maybe
QueryDecision` and `buildResponse :: QueryDecision -> ByteString`.
`QueryDecision` is not exported. This separates "which response applies"
(routing logic, depends on OPCODE/QDCOUNT/ANCOUNT/NSCOUNT/OPT) from "how to
lay out that response's bytes" (delegated to `DNS.Builder`), so each can be
tested and changed independently without touching the other.

## `scanAdditional` is a separate function from `parseQuery`

`DNS.Parser.parseQuery` only ever decodes the header and the first question.
EDNS(0)/OPT detection in the additional section is a second, separate pure
function, `scanAdditional :: ByteString -> Int -> Word16 -> Word16 -> Word16
-> Either ParseError (Maybe OptInfo)`, called by `Pipeline.decideFromQuery`
only after `parseQuery` has already succeeded.

This avoids a more complex parser return type. If OPT scanning were folded
into `parseQuery`, a failure there (`MultipleOPT`, non-empty answer section)
would need to carry back a _partial_ `ParsedQuery` so the caller could still
build a FORMERR with the right ID/RD bit — i.e. `Either (ParseError, Maybe
ParsedQuery) ParsedQuery`. Keeping the scan separate means that by the time
it can fail, the question has already parsed successfully and the caller
already holds a complete `ParsedQuery` to build a response from.

## `ParseError` splits "drop" from "respond" at the type level

`HeaderTruncated` (message <12 bytes) is the only constructor that means
"no ID available, must drop." Every other constructor (`QuestionTruncated`,
`ReservedLabelType`, `UnsupportedCompressionPointer`, `MultipleOPT`,
`NonEmptyAnswerSection`) means "header parsed, build a FORMERR." This lets
`Pipeline.decide` make that call with one pattern match instead of
re-deriving "do we have at least 12 bytes" from a single generic error.

## `OptInfo` flows through `QueryDecision`, not through `ParsedQuery`

`ParsedQuery` represents only what's needed to answer the question itself
(ID, flags, QNAME/QTYPE/QCLASS, section counts). Whether an OPT record is
present is a property of the _response_ being built, not of the query's
identity, so it travels as a `Maybe OptInfo` argument on the
`QueryDecision` constructors (`SendNXDomain`, `SendNOTIMP`, `SendFORMERR`)
rather than as a field bolted onto `ParsedQuery`.

## `buildBADVERS` takes no `OptInfo` parameter

Every other builder takes `Maybe OptInfo` because the OPT echo is
conditional on the query having carried one. `buildBADVERS` is only ever
called when an OPT _was_ found (BADVERS is itself an EDNS-version error), so
its OPT is unconditionally present — and no field of the query's `OptInfo`
is reused (the proxy always advertises its own payload size and version 0
regardless of what the client sent). Giving it a `ParsedQuery -> ByteString`
signature instead of carrying an unused parameter keeps the type honest
about what the function actually needs.

## `SendAllowedPlaceholder` renamed to `SendAllowed`

Through Milestone 3, this `QueryDecision` constructor always built a
hardcoded SERVFAIL — "placeholder" named the gap honestly. Milestone 4
made it forward to a real upstream resolver via `DNS.Forwarder.forward`,
so the name no longer described a stub; it describes what the constructor
actually means now ("this query is on the whitelist, resolve it for
real"). SERVFAIL synthesis still exists, but only as `forward`'s fallback
when every upstream attempt is exhausted — it's no longer the only
outcome of this branch.

## `DNS.Forwarder` hides upstream socket I/O behind a `Transport` record

`DNS.Forwarder.forward` sends a whitelisted query to one of two hardcoded
upstreams (8.8.8.8, 1.1.1.1), retrying per master reference §9.3 and
escalating to TCP on a truncated (TC=1) UDP reply per §9.1. All of the
actual `Network.Socket`/`Network.Socket.ByteString` calls are hidden
behind `Transport { udpAttempt, tcpAttempt }`, a record-of-functions —
the project's standard way of mocking an effect (see
`HASKELL_GUIDELINES.md`). Production code uses `productionTransport`
(real sockets); tests inject a scripted, `IORef`-backed fake `Transport`
to exercise the retry/fallback/TC-bit sequencing without any network
I/O or timing flakiness.

## No shared pending-query table for upstream replies

Each call to `forward` opens its own ephemeral UDP/TCP socket per
upstream attempt (`connectUpstream`), rather than sharing one socket
across all in-flight queries and demultiplexing replies by ID against a
table. The OS already does this demultiplexing for free: a "connected"
UDP socket only ever receives datagrams from the address it was
connected to, and the OS picks a fresh ephemeral source port per socket.
This sidesteps an entire class of state (a table that needs locking,
expiry, and cleanup on timeout) that a shared-socket design would need,
at the cost of one socket per attempt instead of one socket total —
an acceptable trade given query volume expectations for this proxy.

## The ID-rewrite counter is a `TVar Word16`, not a random ID

Master reference §9.2 offers two strategies for the ID sent upstream:
reuse the client's ID, or rewrite to something else. This project
rewrites, but with a deterministic wrapping counter (`newIdCounter`,
`nextRewriteId`) rather than a cryptographically random ID. The random-ID
recommendation is chiefly an anti-spoofing measure — but the no-shared-
pending-table design above already gets that benefit from the OS-assigned
ephemeral source port on each per-query socket. The counter only needs
to make the outgoing ID _distinct from the client's own ID_ (so a
description of "is this reply addressed to my upstream query" can't be
confused with "is this reply addressed to the client's original query"),
not unpredictable. The counter is a `TVar` threaded explicitly from
`app/Main.hs` through `DNS.Forwarder.forward`, never a top-level
`unsafePerformIO` global — so the proxy has no implicit global state,
and tests can seed/inspect a counter that's fully independent of any
other test's.

## `DNS.Framing` is a separate module from `DNS.Listener.TCP`

The 2-byte big-endian length-prefix framing used on TCP (RFC 1035
§4.2.2) is needed on both sides of this proxy: as a server framing
client connections (`DNS.Listener.TCP`, since Milestone 1) and, from
Milestone 4 on, as a client framing connections to upstream resolvers
(`DNS.Forwarder.tcpAttempt`). Rather than duplicate `recvExactly`/
length-prefix logic in both modules, it was extracted into its own
module exposing just `recvFramed :: Socket -> IO (Maybe ByteString)`
and `sendFramed :: Socket -> ByteString -> IO ()`. Neither caller needs
to know it's shared; they just get a length-prefixed message off (or
onto) any `Socket`.

## `DNS.Whitelist` exposes only `isAllowed :: [ByteString] -> Bool`

The hard-coded entry list and the name-normalisation function are both
internal. `DNS.Pipeline` calls `isAllowed (pqQName pq)` directly — it
never normalises the QNAME itself, so the module is the single place
that knows both "what's allowed" and "what counts as the same name."
This means ~~Milestone 6's~~ Milestone 5's rewrite to file-based loading
only has to change `DNS.Whitelist`'s internals; `DNS.Pipeline`'s call
site is unaffected as long as `isAllowed`'s type stays the same.
**UPDATE (2026-06-18)**: The roadmap has been updated — Milestone 5
(CNAME dynamic allowlist) was removed, and the former Milestone 6
(configuration) is now Milestone 5.

## Whitelist suffix matching operates on label lists, not dotted strings

`isAllowed` takes `[ByteString]`, the same shape `DNS.Parser` already
produces as `ParsedQuery`'s `pqQName`. Matching on whole labels (entry
labels are a suffix of the query's labels) instead of comparing dotted
strings avoids the literal-dot-in-a-label edge case entirely, and avoids
introducing a second name representation alongside the one `DNS.Parser`
already established.
