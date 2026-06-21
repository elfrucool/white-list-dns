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

## `DNS.Whitelist` loads a `Matcher` from a file once at startup

Through Milestone 4, `DNS.Whitelist` exposed only a hard-coded
`isAllowed :: [ByteString] -> Bool` over three baked-in entries.
Milestone 5 replaced this with `loadWhitelistFile :: FilePath -> IO
(Either WhitelistError Matcher)` (line-oriented: `#` comments, blank
lines, CRLF/BOM tolerance, leading-dot subdomain-only entries) and
`isAllowed :: Matcher -> [ByteString] -> Bool`. There is no reload —
the `Matcher` loaded at startup lives for the process's lifetime
(see `DNS.Pipeline`'s `IsAllowed` entry below for how it reaches the
rest of the pipeline). `app/Main.hs` calls `loadWhitelistFile` once and
`die`s with a file+line diagnostic (`renderWhitelistError`) on any
parse failure, the same "load-or-refuse" posture as `DNS.Config`.

## `DNS.Pipeline` takes an `IsAllowed` predicate as a parameter, not an import

Before Milestone 5, `DNS.Pipeline` imported `DNS.Whitelist.isAllowed`
directly and called it on the QNAME. Once the whitelist became a value
loaded once at startup (rather than a hard-coded module-level list),
`DNS.Pipeline` needed that loaded `Matcher` threaded in from outside —
but it shouldn't have to import `DNS.Whitelist`'s `Matcher` type to do
so. `type IsAllowed = [ByteString] -> Bool` names the predicate shape;
`decide`/`decideFromQuery`/`handleMessage` all take one as their first
argument. In production, `app/Main.hs` builds it as a partial
application of `isAllowed` to the loaded `Matcher`; tests pass in
whatever predicate (`const True`, `const False`, a small in-memory
`Matcher`) the test needs — `DNS.Pipeline` never depends on
`DNS.Whitelist` at all anymore. Mirrors the existing `Forward` alias
convention for the forwarding side of the same module.

## `DNS.Forwarder`'s upstream/timeout/retry tunables are bundled into `ForwarderConfig`

Through Milestone 4, `upstreams`, `attemptOrder`, and
`attemptTimeoutMicros` were hard-coded module-level bindings (2
upstreams, a hard-coded `[U0, U1, U0]` attempt order). Milestone 5 made
all three operator-configurable, bundled into one `ForwarderConfig`
record (`forwarderUpstreams`, `forwarderTimeoutMicros`,
`forwarderRetries`) passed as a single extra parameter to `forward` —
not three bare positional arguments, which would have pushed `forward`
past 7 positional parameters and obscured that these three values are
always supplied together, from one loaded `DNS.Config.Config`.
`attemptOrder` generalized to an arbitrary-length upstream list: cycle
through the configured upstreams in order, repeating from the start,
for `retries + 1` total attempts (`take (retries + 1) (cycle
upstreams)`) — the old 2-upstream, 2-retry `[U0, U1, U0]` sequence is
just this rule's `retries = 2`, 2-upstream special case.
`forwarderTimeoutMicros` is read by `app/Main.hs` (to build the
`Transport` passed to `forward`), not by `forward` itself — it lives on
the record anyway for single-source-of-truth cohesion with the other
two fields, all sourced from the same `Config`.

## `DNS.Config`: a mandatory config file plus CLI overrides, merged once at startup

Milestone 5 made every value hard-coded through Milestone 4 (listening
port, whitelist path, upstream list, timeout, retry count) operator-
configurable. `DNS.Config` defines `Config` (the fully-resolved,
validated result) and `loadConfig :: CliArgs -> IO (Either ConfigError
Config)`, which reads a `key = value` config file (`#` comments, blank
lines ignored, `upstream` repeatable in priority order), merges in any
CLI flag overrides (CLI wins field-by-field; `--upstream`, if given at
all, **replaces** the file's entire upstream list rather than merging
with it), and validates that every field ended up present — a value
missing from both the file and the CLI is a load-time failure naming
the missing key, never a silent default. There is no third
"built-in-default" layer: the `--config` flag is mandatory, and
`docs/white-list-dns.conf.example`'s values are _documented_ defaults
for operators to copy, not defaults the code falls back to.

The CLI is built with `optparse-applicative`. `app/Main.hs` calls
`execParser`; the test suite calls `execParserPure` against the same
`cliParserInfo` to test CLI/file merging without touching argv. The
library itself (not just `app/`) depends on `optparse-applicative`,
since `DNS.Config` builds the parser — keeping the whole config story
(record, file parser, CLI parser, merge, validate) self-contained in
one module was judged more valuable than confining the dependency to
`app/`. An IPv6 upstream
literal uses bracket notation (`[host]:port`, RFC 3986 §3.2.2-style)
to disambiguate the address's own colons from the `host:port`
separator — unambiguous IPv4/hostname values just split on the
rightmost `:`. Error reporting mirrors `DNS.Whitelist`'s posture
exactly: a `ConfigError` names the file and line number
(`ConfigFileInvalidLine`) or the specific missing key
(`ConfigMissingKey`), rendered by `renderConfigError` for `app/Main.hs`
to `die` with.

## Whitelist suffix matching operates on label lists, not dotted strings

`isAllowed` takes `[ByteString]`, the same shape `DNS.Parser` already
produces as `ParsedQuery`'s `pqQName`. Matching on whole labels (entry
labels are a suffix of the query's labels) instead of comparing dotted
strings avoids the literal-dot-in-a-label edge case entirely, and avoids
introducing a second name representation alongside the one `DNS.Parser`
already established.
