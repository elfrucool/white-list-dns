# Milestone 2 Plan — Protocol Completeness: Error Responses and EDNS(0) Pass-Through

**Status**: Planning complete, ready for implementation
**Roadmap**: [Implementation Roadmap](../briefs/2026-06-12-implementation-roadmap.md) — see
"Milestone 2 — Protocol completeness: error responses and EDNS(0) pass-through"
**Implementation summary**: [2026-06-17-00-milestone-2.md](2026-06-17-00-milestone-2.md)

## Goal

Extend the always-NXDOMAIN listener from Milestone 1 so it behaves like a well-formed DNS
responder across all the protocol's defined error cases — before any whitelist logic exists.
The observable behavior from the outside remains "every query is refused", but the _form_ of
the refusal now depends on what the query contains.

Specifically this milestone adds:

- OPCODE gate: non-zero opcodes → NOTIMP
- QDCOUNT gate: QDCOUNT > 1 → FORMERR
- EDNS(0) OPT detection: presence/absence of OPT in the additional section
- OPT echo in self-generated responses when the query had an OPT
- BADVERS for EDNS VERSION > 0
- FORMERR for a query with more than one OPT record

## Scope Boundaries

**In scope:**

- OPCODE gate: any QR=0 message with OPCODE ≠ 0 → NOTIMP (master reference §3.1)
- QDCOUNT gate: OPCODE=0, QDCOUNT > 1 → FORMERR, no question echoed (master reference §3.2,
  §11 #10)
- EDNS(0) OPT detection in the additional section: skipping generic RRs to find TYPE 41
  (master reference §5.1, §1.3)
- Echo OPT in self-generated responses (NXDOMAIN, NOTIMP, FORMERR, BADVERS) when and only when
  the query carried one (master reference §5.4; RFC 6891 §7)
- BADVERS when the OPT VERSION field is non-zero (master reference §5.5)
- FORMERR when more than one OPT record appears in a query (master reference §5, RFC 6891 §6.1.1)
- Extend `ParsedQuery` to carry OPCODE, QDCOUNT, and OPT metadata (or a new decision type)
- Extend `DNS.Builder` to produce NOTIMP, FORMERR, and BADVERS responses

**Explicitly out of scope (do not implement):**

- Compression-pointer following (still deferred; the parser upgrade from "UnsupportedCompressionPointer
  → Left error" to full pointer traversal happens in a later milestone that needs it for
  RR-frame skipping beyond the question)
- Whitelist decision (Milestone 3)
- Upstream forwarding (Milestone 4)
- Configuration (Milestone 6). **UPDATE (2026-06-18)**: The roadmap has been updated — Milestone 5 (CNAME dynamic allowlist) was removed, and the former Milestone 6 (configuration) is now Milestone 5.
- QDCOUNT = 0 forwarding: the master reference §3.3 prescribes "forward verbatim upstream",
  but there is no upstream yet. QDCOUNT = 0 queries are legal (RFC 9619 §4 forbids
  treating them as FORMERR) so they fall into the current path: parse succeeds with an
  empty question and `handleMessage` returns an NXDOMAIN with QDCOUNT=1 and no question
  echo — this is technically wrong but harmless until Milestone 4 adds forwarding. Do not
  try to fix it now.

**Parse-failure policy:** a message that is ≥ 12 bytes but whose question section is
malformed (truncated QNAME, reserved label type) now returns a **FORMERR** rather than
silently dropping. This is the "parseable FORMERR" branch of master reference §12 Phase 3's
"no crash; no response _or_ a parseable FORMERR" acceptance criterion. Drop is still
correct for messages shorter than 12 bytes (no ID to copy into the FORMERR, nothing to send).

## Core Primitives and Black-Box Module Boundaries

The existing module map (from `ai-context/guidelines/HASKELL_GUIDELINES.md`) is preserved
without adding new modules. The changes touch only the pure layers:

| Module           | What changes in this milestone                                                                                          |
| ---------------- | ----------------------------------------------------------------------------------------------------------------------- |
| `DNS.Parser`     | Expose OPCODE, QDCOUNT, and OPT info from the parsed result; implement full-message RR-frame scanning for OPT detection |
| `DNS.Builder`    | Add `buildNOTIMP`, `buildFORMERR`, `buildBADVERS`; extend `buildNXDomain` to include OPT when present                   |
| `DNS.Pipeline`   | Replace `Maybe ByteString` with a richer decision so each error path calls the right builder                            |
| Listener modules | Unchanged — they still call `handleMessage :: ByteString -> Maybe ByteString`                                           |
| `app/Main.hs`    | Unchanged                                                                                                               |

### The evolved primitive: `QueryDecision`

The central primitive crossing the Parser→Pipeline→Builder boundary gains a sum type to
describe the three distinct outcomes the builder now needs to distinguish:

```haskell
-- in DNS.Pipeline (or DNS.Types if a shared types module is warranted)
data QueryDecision
  = SendNXDomain  ParsedQuery          -- question parsed, name blocked
  | SendNOTIMP    ParsedQuery          -- opcode != 0, question parsed
  | SendFORMERR   (Maybe ParsedQuery)  -- malformed; Nothing = no question to echo
  | SendBADVERS   ParsedQuery          -- opcode=0, EDNS version > 0
```

`handleMessage` builds the response by pattern-matching on `QueryDecision`. The listeners
remain untouched: `ByteString -> Maybe ByteString` still holds — `Nothing` only for
sub-12-byte drops.

### The evolved `ParsedQuery`

`ParsedQuery` needs three new fields to carry what the builder and pipeline now need:

```haskell
-- additions to the existing record
, pqOpcode   :: Word8      -- bits 1-4 of header byte 2 ((byte2 .&. 0x78) `shiftR` 3)
, pqQdcount  :: Word16     -- header bytes 4-5, as parsed
, pqOptInfo  :: Maybe OptInfo  -- Nothing = no OPT; Just = first OPT found
```

`OptInfo` is a new small record:

```haskell
data OptInfo = OptInfo
  { optPayloadSize :: Word16  -- OPT CLASS field (requestor's UDP payload size)
  , optVersion     :: Word8   -- OPT TTL byte 2 (EDNS version)
  , optExtRcode    :: Word8   -- OPT TTL byte 1 (extended RCODE high 8 bits)
  , optDoBit       :: Bool    -- OPT TTL byte 3 bit 7 (DNSSEC OK)
  }
```

`ParseError` gains one new variant for the Milestone 2 FORMERR paths:

```haskell
| MultipleOPT          -- more than one OPT found in the additional section
| PointerLoop          -- detected when adding full pointer support (here: for RR-skipping)
| NameTooLong          -- name length exceeds 255 octets
```

`PointerLoop` and `NameTooLong` should be added now because the RR-frame scanner in §5.1
must follow compression pointers in RR owner NAMEs (they are not in the question, so the
Milestone 1 restriction no longer covers them); see Step 2 below.

### OPT record as a library constant

The 11-byte OPT echo the proxy appends to self-generated responses (master reference §5.4)
is constructed from `OptInfo`. The proxy's own advertised payload size is a module-level
constant:

```haskell
-- in DNS.Builder
proxyPayloadSize :: Word16
proxyPayloadSize = 1232  -- post-2020 operational consensus; see master reference §5.4 note
```

## Third-Party Library Question

No new libraries are needed for this milestone. The only parsing extension (RR-frame scanning
in the additional section) is still pure index arithmetic over `ByteString`, exactly as in
Milestone 1. The builder extension uses `Data.ByteString.Builder`, already in the cabal file.
`tasty-quickcheck` is the one candidate to add for property-based tests (Step 6); see that
step for the discussion prompt.

**Action required before Step 6:** ask the user whether to add `tasty-quickcheck` to the test
suite's `build-depends`. If yes, add it to `white-list-dns.cabal`; if no, omit the
property-based tests and rely on the manual vectors only.

## Implementation Steps

Each step involving pure logic follows test-first: write the test (red), implement (green).
Steps marked "scaffolding" do not need tests. Unless stated otherwise, production code lives
in `./src`.

### Step 1 — Extend `ParsedQuery` with OPCODE, QDCOUNT, and OPT scaffolding

- No tests yet (the new fields are structural; they have no observable effect until the
  builder and pipeline use them). Add the fields to the `ParsedQuery` record and update
  `parseQuery` to populate them. For `pqOptInfo`, set `Nothing` for now (OPT scanning comes
  in Step 2).
- Update `DNS.Builder` and `DNS.Pipeline` to compile without errors after the record
  extension (add `pqOpcode`, `pqQdcount`, `pqOptInfo` to any record-creation sites in tests
  too).
- Run `task test` to confirm all Milestone 1 tests still pass.

### Step 2 — `DNS.Parser`: RR-frame scanner and OPT detection

This is the most algorithmically complex step. The parser must now walk the additional
section after the question to find an OPT record (master reference §5.1, §1.3).

**The challenge:** RR owner NAMEs in the additional section may use compression pointers
(RFC 1035 §4.1.4). The Milestone 1 parser rejected these; now the scanner must follow them
to advance past the NAME and reach the fixed 10-byte RR frame (TYPE, CLASS, TTL,
RDLENGTH). This is not the full §2.3 algorithm for arbitrary depths — for RR-frame
_skipping_ we only need to advance the cursor past the name, not decode it into labels.

The minimal name-skip algorithm (used only inside the scanner, not exported):

```
skipName :: ByteString -> Int -> Either ParseError Int
-- Returns the offset of the first byte AFTER the name in its original location.
-- Follows compression pointers (top bits 11) exactly once (a pointer always ends the name).
-- Rejects top bits 01 or 10 (reserved label types).
-- Detects pointer loops by tracking a visited set or bounding iterations.
-- Fails on truncation.
```

The `skipName` function is internal to `DNS.Parser` and not exported. The full label-decoding
`parseLabels` (used for QNAME) is already in the parser; `skipName` is a simpler sibling
that only needs to advance an index, not collect label bytes. Using a visited-offset set
(or a hop counter ≤ 127) guards against malicious pointer loops — add `PointerLoop` to
`ParseError` now.

**Detection procedure (master reference §5.1):**

After parsing the question (offset = `pqQuestionEnd`), the parser skips all records in the
ANCOUNT + NSCOUNT sections, then inspects records in the ARCOUNT section for TYPE == 41
(OPT). For a query, ANCOUNT and NSCOUNT are expected to be 0 but must still be skipped
gracefully (returning `Left (FORMERR-like error)` if they aren't zero — see "ANCOUNT/NSCOUNT

> 0 in a query is FORMERR" in master reference §3.4).

For each RR:

1. `skipName` past the owner NAME.
2. Read TYPE (2 bytes). If this is the additional section and TYPE == 41:
   - Validate OPT structure: NAME must be 0x00 (root, a single zero octet at the position
     `skipName` returned); reject with `Left MultipleOPT` if a second OPT is found.
   - Read CLASS (payload size, 2 bytes), TTL (4 bytes: EXTENDED-RCODE + VERSION + flags),
     RDLENGTH (2 bytes), skip RDATA.
   - Populate `OptInfo`.
3. Otherwise: read CLASS (2 bytes), TTL (4 bytes), RDLENGTH (2 bytes), advance cursor by
   RDLENGTH to skip RDATA.
4. Repeat for all records; stop when all ARCOUNT records are consumed.

**Test first:**

- Parse **Q1E** (master reference §12, the 40-byte EDNS query): assert `pqOptInfo == Just
  (OptInfo { optPayloadSize = 1232, optVersion = 0, optExtRcode = 0, optDoBit = False })`.
- Parse Q1 (no OPT): assert `pqOptInfo == Nothing`.
- Construct a variant of Q1E with the OPT VERSION byte set to 0x01: assert `pqOptInfo ==
  Just (OptInfo { optVersion = 1, ... })`. (The BADVERS response is built by the pipeline from
  this field, not by the parser.)
- Construct a message with ARCOUNT=2 and two OPT records: assert `Left MultipleOPT`.
- Parse a message with ANCOUNT=1 in a query (OPCODE=0): assert `Left` with a FORMERR-class
  error. (You may reuse an existing variant or add `UnexpectedAnswerSection` to `ParseError`.)
- Property (if `tasty-quickcheck` is available): for any valid EDNS query (random ID, random
  QNAME, payload-size field in the OPT), the parser succeeds and `optPayloadSize` matches
  the field in the OPT.

Reference: master reference §5.1, §1.3, §2.2, §2.3 (pointer loop guard); RFC 6891 §6.1.1–
§6.1.4.

### Step 3 — `DNS.Builder`: NOTIMP, FORMERR, and BADVERS responses

**Test first** (use the Phase 2 vectors from master reference §12):

- **NOTIMP**: take Q1, set OPCODE to 2 (byte 2 = `0x11`; the OPCODE field in the query is
  `(byte2 .&. 0x78) >> 3`). Call `buildNOTIMP pq`. Expected bytes 2–3: `0x91 0x04` (QR=1,
  OPCODE=2 copied, RD=0 for this query, RA=0, Z=0, RCODE=4 NOTIMP). Question must be echoed.
  Reference: master reference §3.1, §4.4 ("for NOTIMP, step 2 additionally copies the query's
  OPCODE bits and step 3 carries RCODE=4").
- **FORMERR (no question)**: take Q1 with QDCOUNT byte set to 0x02 (bytes 4–5 = `0x00 0x02`).
  Call `buildFORMERR Nothing`. Expected bytes 2–3: `0x81 0x01` (QR=1, OPCODE=0, RD=1
  copied, RCODE=1 FORMERR), QDCOUNT=0, total length 12 (no question echo).
  Reference: master reference §3.2, §4.4 ("if FORMERR for unparseable question, QDCOUNT=0
  and no echo"), §11 #10.
- **FORMERR (OPT query, no question)**: same but with Q1E (ARCOUNT=1). Expected: FORMERR +
  the 11-byte OPT appended (ARCOUNT=1). Reference: master reference §5.4 ("the minimal
  response in error cases MUST still be header + question + OPT"); RFC 6891 §7.
- **BADVERS**: take Q1E with OPT VERSION = 0x01. Call `buildBADVERS pq`. Expected: question
  echoed, ARCOUNT=1, OPT with EXTENDED-RCODE=0x01, VERSION=0x00. Header RCODE nibble = 0x0.
  Reference: master reference §5.5; RFC 6891 §6.1.3.
- **NXDOMAIN with OPT** (extend the existing builder test): take Q1E. Call `buildNXDomain pq`.
  Expected: R1-NX with bytes 10–11 = `00 01` and the 11-byte OPT (§5.4) appended. Compare to
  the Phase 2 builder vector in master reference §12.
- **Property (if `tasty-quickcheck` available)**: for any parseable query (with or without OPT),
  every builder output round-trips through the parser without error — the Phase 2 last bullet
  in master reference §12.

Builder signatures (add to `DNS.Builder`, all pure):

```haskell
buildNXDomain  :: ParsedQuery -> ByteString  -- existing; extend for OPT
buildNOTIMP    :: ParsedQuery -> ByteString
buildFORMERR   :: Maybe ParsedQuery -> ByteString  -- Nothing = no question echo
buildBADVERS   :: ParsedQuery -> ByteString
```

The shared helper for the 11-byte OPT (master reference §5.4):

```haskell
-- Internal to DNS.Builder, not exported.
-- Constructs the proxy's response OPT record.
-- extRcode: 0x00 for all responses except BADVERS (0x01)
buildOPT :: OptInfo -> Word8 -> Builder
```

Note: `buildOPT` takes `OptInfo` from the query's parsed OPT to determine the payload size
field to advertise (`proxyPayloadSize` constant), but is parameterised on `extRcode` so the
same function works for BADVERS. The DO bit in the proxy's response OPT is 0 (as specified in
master reference §5.4 — do not echo the client's DO bit for now; this is a deliberate
choice, not an oversight).

### Step 4 — `DNS.Pipeline`: route to correct builder

Replace the current pipeline with the `QueryDecision` dispatch:

```haskell
handleMessage :: ByteString -> Maybe ByteString
handleMessage bs = case decide bs of
  Nothing  -> Nothing            -- sub-12-byte drop
  Just dec -> Just (buildResponse dec)

data QueryDecision = ...  -- as described in primitives section
decide  :: ByteString -> Maybe QueryDecision
buildResponse :: QueryDecision -> ByteString
```

Decision logic (`decide`):

1. If `length bs < 12`: return `Nothing`.
2. Call `parseQuery bs`. On `Left err`:
   - If the parse error was `MultipleOPT`: return `Just (SendFORMERR (Just pq))` where `pq`
     is a partially parsed result that at minimum carries the ID and OPT info. This requires
     careful structuring: `parseQuery` should return `Left (SomeError, Maybe PartialQuery)`
     or, simpler, the scanner can store OPT info before returning `MultipleOPT` so the
     pipeline can build a proper FORMERR with OPT appended.

     **Simpler alternative**: make `parseQuery` return a `Either (ParseError, Maybe
     ParsedQuery) ParsedQuery` where the `Maybe ParsedQuery` is the partial result available
     even on failure. Document the choice in a comment in `DNS.Pipeline`.
   - For all other parse errors (Truncated, ReservedLabelType, etc.): return
     `Just (SendFORMERR Nothing)` — no question to echo; this is the Milestone 2 policy
     replacing Milestone 1's silent drop. Exception: if `length bs < 12`, stay with `Nothing`
     (no ID, nothing to send).
3. On `Right pq`:
   - If `pqOpcode pq /= 0`: return `Just (SendNOTIMP pq)`.
   - If `pqQdcount pq > 1`: return `Just (SendFORMERR (Just pq))` — note: QDCOUNT>1 means
     no single question to echo, so the question echo is omitted even though `pq` parsed; the
     `Maybe ParsedQuery` in `SendFORMERR` is used only to determine whether there was an OPT.
   - If `pqOptInfo pq` contains `Just oi` with `optVersion oi /= 0`: return
     `Just (SendBADVERS pq)`.
   - Otherwise: return `Just (SendNXDomain pq)`.

**Test first:**

- `handleMessage q1               == Just r1nx` (existing, must keep passing)
- `handleMessage q1E              == Just r1nxWithOpt` (EDNS NXDOMAIN)
- `handleMessage q1Opcode2        == Just notimpResponse`
- `handleMessage q1Qdcount2       == Just formErrNoQuestion`
- `handleMessage q1EDoubleOpt     == Just formErrWithOpt`
- `handleMessage q1EVersion1      == Just badversResponse`
- `handleMessage shortMessage     == Nothing` (existing, must keep passing)
- `handleMessage q1ReservedLabel  == Just formErrNoQuestion` (changed from Milestone 1's Nothing)

Reference: master reference §3.1, §3.2, §5.5, §4.4.

### Step 5 — Regression: Milestone 1 tests must remain green

Run `task test` after Step 4. All pre-existing tests must pass. The Milestone 1
`handleMessage q1ReservedLabel == Nothing` test will need to be **updated** to
`== Just formErrNoQuestion` since the parse-failure policy changed. Document this in the test
file with a comment explaining the Milestone 2 policy change.

### Step 6 — Property-based tests (conditional on user approval)

**Before implementing**: ask the user whether to add `tasty-quickcheck` to the test suite's
`build-depends`. If the answer is no, skip this step.

If approved, add `tasty-quickcheck` to `white-list-dns.cabal` (test suite `build-depends`
only) and write the following properties in `test/Main.hs`:

- **Round-trip property**: `forAll validQueryGen $ \bs -> case handleMessage bs of Just resp
  -> isRight (parseQuery resp); Nothing -> True`. This checks that every response we build
  is itself parseable — the Phase 2 last bullet.
- **FORMERR-has-no-question property**: `forAll (modify q1 setQdcount2) $ \bs -> case
  handleMessage bs of Just resp -> qdcount resp == 0; _ -> True`.
- **OPT-echo property**: `forAll validEdnsQueryGen $ \bs -> case handleMessage bs of Just
  resp -> arcount resp == 1; _ -> True`.
- **No-OPT-no-echo property**: `forAll validNonEdnsQueryGen $ \bs -> case handleMessage bs
  of Just resp -> arcount resp == 0; _ -> True`.

These properties complement the exact-byte unit tests and are especially useful for spotting
off-by-one errors in the OPT byte layout.

Justification for property-based testing here: OPT detection and echo-suppression have a
binary switch (OPT present / absent) with multiple interacting byte positions (ARCOUNT field,
OPT placement, BADVERS EXTENDED-RCODE encoding) — exactly the kind of logic where random
inputs find off-by-one and field-mixing bugs that carefully chosen unit vectors miss.

### Step 7 — Manual verification

Start the server with `task run` (or `cabal run`) on port 15353 (unchanged from Milestone 1).

From a second terminal, run the following `dig` commands and verify the responses match:

```bash
# 1. NXDOMAIN without EDNS (same as Milestone 1)
#    +noedns is required: modern dig sends an EDNS(0) OPT by default,
#    which would make this indistinguishable from scenario 2 below.
dig @127.0.0.1 -p 15353 +noedns example.com
# Expected: status: NXDOMAIN, ARCOUNT: 0

# 2. NXDOMAIN with EDNS(0)
dig @127.0.0.1 -p 15353 +edns=0 example.com
# Expected: status: NXDOMAIN, ARCOUNT: 1 (OPT record present in additional section)

# 3. NOTIMP for non-QUERY opcode
#    Send an IQUERY (opcode 1) — dig does not expose this directly;
#    use dig +opcode=1 if your dig version supports it, or send the raw packet below
dig @127.0.0.1 -p 15353 +opcode=1 example.com 2>/dev/null || \
  echo "Note: manual raw packet required; see below"
# Expected: status: NOTIMP (RCODE=4)

# 4. FORMERR for QDCOUNT > 1
#    dig cannot send QDCOUNT>1 legally; use the following Python snippet:
python3 -c "
import socket
# Q1 with QDCOUNT bytes (4-5) set to 0x0002
pkt = bytes.fromhex('1234010000020000000000000765'
                    '78616d706c6503636f6d0000010001')
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.sendto(pkt, ('127.0.0.1', 15353))
resp, _ = s.recvfrom(512)
print('RCODE =', resp[3] & 0x0f, '(expected 1 = FORMERR)')
print('QDCOUNT =', (resp[4] << 8 | resp[5]), '(expected 0)')
"

# 5. BADVERS
python3 -c "
import socket
# Q1E with OPT VERSION byte = 0x01 (byte 35 in the 40-byte Q1E)
q1e = bytes.fromhex('1234010000010000000000010765'
                    '78616d706c6503636f6d000001000100002904d0000100000000')
# Wait — Q1E per master ref §12:
# Q1 (29 bytes) with bytes 10-11 = 00 01, then 00 00 29 04 D0 00 00 00 00 00 00
# Reconstruct:
q1 = bytes.fromhex('123401000001000000000000076578616d706c6503636f6d0000010001')
hdr = q1[:10] + b'\x00\x01' + q1[12:]  # set ARCOUNT=1
opt = bytes.fromhex('00002904d00001000000000000')   # VERSION byte = 0x01
pkt = hdr[:12] + q1[12:] + opt[:len(opt)]
# Actually simpler: build manually
# Q1E with VERSION=1:
pkt = bytes.fromhex('1234010000010000000000010765'
                    '78616d706c6503636f6d00000100010000290'
                    '4d00001000000000000')
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.sendto(pkt, ('127.0.0.1', 15353))
resp, _ = s.recvfrom(512)
print('RCODE =', resp[3] & 0x0f, '(expected 0, BADVERS in OPT)')
opt_start = 12 + (len(resp) - 12 - 11)
print('OPT EXTENDED-RCODE =', resp[opt_start + 5], '(expected 1)')
"

# 6. TCP path still works with EDNS
dig @127.0.0.1 -p 15353 +tcp +edns=0 example.com
# Expected: status: NXDOMAIN, ARCOUNT: 1
```

Run `task test` and `task fmt` before considering the milestone done.

### Step 8 — Architecture documentation review

After implementation, review and update or create these documents:

1. **`ai-context/architecture/00-architecture-index.md`**: add a row or note pointing to the
   EDNS(0) handling in the master reference (§5) and to the module map in
   `HASKELL_GUIDELINES.md`, if not already present.

2. **`ai-context/architecture/02-module-decisions.md`** (create if absent): record the
   decision to use `QueryDecision` as the pipeline's central sum type rather than the
   `Maybe ByteString` from Milestone 1, and why (`Maybe` could not express the four distinct
   builder paths without ad-hoc encoding). Include a note on `OptInfo` as a primitive.

3. **`docs/dns-whitelist-proxy-master-reference.md`**: no changes expected — this is the
   normative source, and Milestone 2 implements it faithfully without discovering contradictions.
   If a discrepancy is found during implementation (e.g., a BADVERS byte-layout ambiguity),
   add a note to §11 (RFC ambiguities) and flag it in the session summary.

4. Run `dprint fmt` on any `.md` or `.yaml` file touched.

## Open Questions for the Implementing Agent

1. **`tasty-quickcheck` addition** (Step 6): ask the user before adding it to the cabal file.
   Suggested phrasing: "Milestone 2's property-based tests (round-trip, OPT echo, no-OPT
   suppression) would use `tasty-quickcheck`. Should I add it to the test suite's
   `build-depends`?"

2. **`ParseError` return from `MultipleOPT`**: decide whether `parseQuery` returns a richer
   type `Either (ParseError, Maybe ParsedQuery) ParsedQuery` (carries partial result on
   failure) or whether `Pipeline.decide` reconstructs the FORMERR+OPT response from the
   raw byte offsets it already has. Pick the simpler option; document the choice with a
   one-line comment.

3. **`ANCOUNT/NSCOUNT > 0` in a query**: the master reference §3.4 says treat as FORMERR.
   Verify this is checked during the RR-frame scan in Step 2 and add a test case.

## Navigation

- ← Back to [Implementation Roadmap](../briefs/2026-06-12-implementation-roadmap.md)
- → Master reference sections used: §1.3, §3.1, §3.2, §3.3, §3.4, §4.4, §5.1–§5.6,
  §11 (#6, #8, #9, #10), §12 (Phase 2 and Phase 6 acceptance vectors)
  (`docs/dns-whitelist-proxy-master-reference.md`)
- → RFCs referenced: RFC 3425 §3; RFC 6891 §6.1.1–§6.1.4, §6.2.3, §6.2.5, §7; RFC 9619 §4
- → Haskell patterns: `ai-context/guidelines/HASKELL_GUIDELINES.md`
