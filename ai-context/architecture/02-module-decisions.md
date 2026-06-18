# Module Design Decisions

Records design choices that aren't obvious from reading the code alone — the
"why" behind a module boundary or interface shape. See
`01-domain-explanation.md` for the overall data flow and
`docs/dns-whitelist-proxy-master-reference.md` for wire-protocol byte layouts.

## `DNS.Pipeline`'s `handleMessage :: ByteString -> Maybe ByteString`

The listener modules (UDP/TCP) depend on exactly one function. `Nothing`
means "drop, no response possible" (message shorter than the 12-byte
header — there's no ID to copy into a reply); `Just bytes` is always a
complete, well-formed response. This keeps the listeners ignorant of DNS
semantics entirely: they don't know what NXDOMAIN, FORMERR, or BADVERS are,
only "send these bytes back, or don't."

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

## `DNS.Whitelist` exposes only `isAllowed :: [ByteString] -> Bool`

The hard-coded entry list and the name-normalisation function are both
internal. `DNS.Pipeline` calls `isAllowed (pqQName pq)` directly — it
never normalises the QNAME itself, so the module is the single place
that knows both "what's allowed" and "what counts as the same name."
This means Milestone 6's rewrite to file-based loading only has to
change `DNS.Whitelist`'s internals; `DNS.Pipeline`'s call site is
unaffected as long as `isAllowed`'s type stays the same.

## Whitelist suffix matching operates on label lists, not dotted strings

`isAllowed` takes `[ByteString]`, the same shape `DNS.Parser` already
produces as `ParsedQuery`'s `pqQName`. Matching on whole labels (entry
labels are a suffix of the query's labels) instead of comparing dotted
strings avoids the literal-dot-in-a-label edge case entirely, and avoids
introducing a second name representation alongside the one `DNS.Parser`
already established.
