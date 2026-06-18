# Milestone 3 Plan — Whitelist-Based Decision

**Status**: Implemented — see [implementation summary](2026-06-17-01-milestone-3.md)
**Roadmap**: [Implementation Roadmap](../briefs/2026-06-12-implementation-roadmap.md) — see
"Milestone 3 — Whitelist-based decision"

## Decisions made during plan review

_(If, while reviewing this plan in plan mode, the implementing agent asks the user
clarifying questions and the answers change scope or design choices below, the
**first action after switching to build mode** must be to record those decisions in
this section — before writing any code. Keep this section empty/absent until that
happens.)_

## Goal

Introduce the proxy's actual policy: a normalized, hard-coded whitelist of allowed
names, with the matching rules from the master reference, and a decision step that
chooses between the "blocked" and "allowed" branches for each query. The observable
behavior changes from "every query is refused" (Milestones 1–2) to "queries for
whitelisted names get a placeholder allowed-response; everything else still gets
the exact same NXDOMAIN/FORMERR/NOTIMP/BADVERS behavior already implemented."

## Scope boundaries

**In scope:**

- A `DNS.Whitelist` module exposing a normalized matcher built from a **hard-coded**
  list of allowed names: `example.com`, `google.com`, `haskell.org` (master
  reference §8.1, §8.2). This hard-coding is intentional and temporary — the master
  reference's file-loading mechanism (§8.3, §8.5) is Milestone 6 work and **must
  not** be implemented now. Do not add a config flag, file path, or loader function
  "for later" — five lines added now that aren't needed yet violates the
  five-lines-today principle in spirit: write only what milestone 3 needs.
  **UPDATE (2026-06-18)**: The roadmap has been updated — Milestone 5 (CNAME dynamic
  allowlist) was removed, and the former Milestone 6 (configuration) is now
  Milestone 5.
- Query-name normalisation (master reference §2.5): lowercase ASCII `A`-`Z` only,
  leave all other octets untouched. The whitelist entries themselves are also
  normalized once, at the point they're turned into the matcher's internal
  structure (no file/text normalisation needed since there is no file yet — but the
  _same_ normalisation function must be used for both sides of the comparison, so
  write one normalisation function and call it from both places).
- Exact match (master reference §8.1 mode 1): `example.com` matches `example.com`.
- Suffix/subdomain match (master reference §8.1 mode 2, plain-entry policy only):
  `example.com` also matches every name ending in `.example.com`. The leading-dot
  suffix-only syntax (§8.1's `.example.com` form) is **out of scope** — it's a
  configuration-file syntax detail that only matters once Milestone 6 introduces the
  file. The three hard-coded entries are all plain form.
- Matching on whole labels, never substrings (master reference §8.1): implement
  over the QNAME's label list (`pqQName :: [ByteString]` already exists on
  `ParsedQuery`), not over a dotted string — this sidesteps the literal-dot-in-label
  edge case entirely and is the "recommended formulation" per §8.1.
- Extending `DNS.Pipeline`'s decision logic so a name that passes all the
  Milestone-1/2 gates (opcode, QDCOUNT, OPT/BADVERS) and matches the whitelist takes
  the "allowed" branch instead of NXDOMAIN. Names that fail any earlier gate are
  unaffected — those branches (NOTIMP, FORMERR, BADVERS) are unchanged and still
  fire before the whitelist check ever runs, exactly as the master reference's §3
  pipeline orders the steps (whitelist decision is step 6, after steps 1-5).
- The "allowed" branch's response is a **placeholder** (master reference roadmap
  brief, Milestone 3 description): there is no upstream forwarder yet (that's
  Milestone 4). Build a `SendAllowedPlaceholder` response using the existing
  `DNS.Builder` machinery — reuse `buildNXDomain`'s structure is not appropriate
  since that asserts the name doesn't exist; instead this milestone adds a minimal
  new builder, `buildServFail`, returning RCODE 2 (SERVFAIL), reusing the same
  header/question/OPT echo mechanics already used by `buildFORMERR`/`buildNOTIMP`.
  SERVFAIL is the correct placeholder because the master reference itself uses
  SERVFAIL as the proxy's "I should forward this but can't" signal (master
  reference §9.1 step 6); until Milestone 4 exists, "should forward" and "can't"
  are simultaneously true for every allowed name.

**Explicitly out of scope (do not implement):**

- Whitelist file loading, parsing, validation, line-number diagnostics, BOM/CRLF
  handling (master reference §8.3, §8.5, §12 Phase 4's file-based acceptance
  vectors) — all of this is Milestone 6. **UPDATE (2026-06-18)**: The roadmap
  has been updated — Milestone 5 (CNAME dynamic allowlist) was removed, and the
  former Milestone 6 (configuration) is now Milestone 5. Where this document
  mentions "Milestone 6" for configuration, it now refers to "Milestone 5".
- The leading-dot ("suffix-only, excludes the bare name") entry syntax (§8.1) — no
  config syntax exists yet.
- Wildcard patterns (§8.1 mode 3) — explicitly phase-2/out-of-scope in the master
  reference itself.
- Upstream forwarding (Milestone 4) — the "allowed" branch does not contact any
  upstream; it returns the SERVFAIL placeholder described above.
- Hot reload (§8.6) — no file exists to reload.
- ~~Dynamic CNAME allowlist (§8.7, Milestone 5).~~ **UPDATE (2026-06-18)**:
  Milestone 5 (CNAME dynamic allowlist) has been removed from the roadmap;
  the former Milestone 6 (configuration) is now Milestone 5. DNS responses already
  include CNAME target addresses, making the dynamic allowlist unnecessary.
- Any change to the existing NOTIMP/FORMERR/BADVERS construction or routing logic
  — those gates run unchanged and unaffected by this milestone.

## Core primitives and black-box module boundaries

Following the existing module map (`ai-context/guidelines/HASKELL_GUIDELINES.md`,
`DNS.Whitelist` is phase 4 there) and the existing `DNS.Pipeline`/`DNS.Builder`
shape from Milestones 1-2:

| Module           | Responsibility (this milestone)                                                              |
| ---------------- | -------------------------------------------------------------------------------------------- |
| `DNS.Whitelist`  | Pure: hard-coded normalized matcher; `isAllowed :: [ByteString] -> Bool` (or equivalent)     |
| `DNS.Pipeline`   | Extend `QueryDecision` with an "allowed" case; call `DNS.Whitelist` after the existing gates |
| `DNS.Builder`    | Add `buildServFail` for the placeholder allowed-response                                     |
| Listener modules | Unchanged — still depend only on `handleMessage :: ByteString -> Maybe ByteString`           |

### The primitive: normalized label list

The whitelist matcher operates on `[ByteString]` — the same label-list shape
`DNS.Parser` already produces as `pqQName`. This is a deliberate continuation of
the existing primitive rather than introducing a new dotted-string or `Text`
representation: `DNS.Whitelist` should expose something like

```haskell
-- in DNS.Whitelist
isAllowed :: [ByteString] -> Bool
```

taking the _already-normalized_ label list (normalisation happens once, at the
call site in `DNS.Pipeline`, using a shared helper — see below) and comparing it
against the module's internal (also normalized, built once) set of allowed
label-lists and their suffix closure.

### Normalisation helper

Per master reference §2.5 step 3, only ASCII `A`-`Z` is folded to lowercase; every
other octet is untouched. This function is needed on both the query side
(`pqQName`) and to build `DNS.Whitelist`'s internal entries from the hard-coded
plain-text names. Put it wherever its only two call sites can both reach it
without a circular import — most likely as an internal (unexported) helper inside
`DNS.Whitelist`, exporting only `isAllowed`, since the entries it must normalize
live in that module too; `DNS.Pipeline` then just calls `isAllowed pqQName`
directly without normalizing first (the module normalizes both sides internally,
which keeps `DNS.Pipeline` free of any whitelist-matching detail — true black-box
behavior, the caller does not need to know normalisation is even happening).

### The evolved `QueryDecision`

`DNS.Pipeline`'s existing `QueryDecision` sum type (see
`ai-context/architecture/02-module-decisions.md`) gains one constructor:

```haskell
data QueryDecision
  = SendNXDomain ParsedQuery (Maybe OptInfo)
  | SendNOTIMP   ParsedQuery (Maybe OptInfo)
  | SendFORMERR  Word16 Bool (Maybe OptInfo)
  | SendBADVERS  ParsedQuery
  | SendAllowedPlaceholder ParsedQuery (Maybe OptInfo)   -- NEW
```

`decideFromQuery`'s final `otherwise` branch (currently always `SendNXDomain`)
becomes the whitelist check: allowed → `SendAllowedPlaceholder`, not allowed →
`SendNXDomain`, exactly mirroring the master reference §3 pipeline's step 6 branch.

`buildResponse` gains one case:

```haskell
buildResponse (SendAllowedPlaceholder pq optInfo) = buildServFail pq optInfo
```

### `DNS.Builder.buildServFail`

Signature mirrors the existing builders:

```haskell
buildServFail :: ParsedQuery -> Maybe OptInfo -> ByteString
```

Header field values per master reference §4.4 mechanics, with RCODE substituted to
2 (SERVFAIL) — same substitution pattern already used for NOTIMP (RCODE 4) and
FORMERR (RCODE 1) per §4.4's note. Question is echoed (master reference §9.1 step 6:
"question echoed"); OPT appended per §5.4 if the query carried one, exactly like
the existing `buildNXDomain`/`buildNOTIMP` OPT-echo behavior. This builder can very
likely share its byte-construction skeleton with `buildNOTIMP`/`buildFORMERR` —
look at how those two already factor out shared header/question/OPT-echo logic (if
they don't yet, this is _not_ the milestone to introduce that refactor unless it's
a trivial, obviously-correct extraction; don't let a builder-deduplication detour
expand this milestone's scope).

## Third-party library question

No new libraries are needed. The whitelist matcher is built from `Data.ByteString`
operations (`BS.map` for lowercasing, list equality/suffix checks for label
lists) — no new dependency, no discussion needed with the user.

## Implementation steps

Each step involving pure logic follows test-first: write the test (red), implement
(green). Production code lives in `src/`; tests live in `test/`. `app/` is for CLI
orchestration only and is untouched by this milestone (no CLI flags exist yet for
the whitelist — it is hard-coded).

### Step 1 — `DNS.Whitelist`: normalisation and exact match

- **Test first** (`test/Main.hs`): given the hard-coded list, `isAllowed
  ["example", "com"]` is `True`; `isAllowed ["notexample", "com"]` is `False`;
  `isAllowed ["EXAMPLE", "COM"]` is `True` (case folded per §2.5); `isAllowed
  ["google", "com"]` and `isAllowed ["haskell", "org"]` are `True`.
- Reference: master reference §2.5 (normalisation), §8.1 mode 1 (exact match),
  §8.2 (normalisation before comparison).
- Implement the hard-coded entry list (as label lists, e.g. `[["example","com"],
  ["google","com"],["haskell","org"]]`), the lowercase-only normalisation helper,
  and exact-match `isAllowed`.

### Step 2 — `DNS.Whitelist`: suffix/subdomain match

- **Test first**: `isAllowed ["www","example","com"]` is `True`; `isAllowed
  ["api","google","com"]` is `True`; `isAllowed ["evil","notexample","com"]` is
  `False`; a name that merely _ends with the same characters_ but not the same
  _labels_ — e.g. `["notexample","com"]` — stays `False` (whole-label matching,
  master reference §8.1: "must not match substrings"); `isAllowed
  ["haskell","org"]` (bare entry) stays `True` alongside `isAllowed
  ["www","haskell","org"]`.
- Reference: master reference §8.1 mode 2 (suffix/subdomain match over label
  lists — "the entry's label list is a suffix of the query's label list").
- Implement the suffix check as a label-list suffix test (e.g. compare
  `reverse query \`isPrefixOf\` reverse entry`-style logic, or equivalently check
  that the entry's labels equal the tail of the query's labels of the same
  length) — pick whichever reads most directly as "is the entry a label-list
  suffix of the query", and document the choice with a one-line comment since the
  reversed-comparison trick is not self-evident from the code alone.
- **Property test** (this is genuinely the kind of binary present/absent,
  multiple-interacting-conditions logic the existing Milestone 2 plan already
  flagged as worth property-testing — see `ai-context/sessions/2026-06-17-00-milestone-2-plan.md`
  Step 6's justification): for any of the three hard-coded entries `e` and any
  freely generated list of extra labels `extra`, `isAllowed (extra ++ e) ==
  True`, and for `e` mutated by changing any single label to a different
  non-matching value, `isAllowed` becomes `False` unless the mutated form
  happens to coincide with another valid entry. Use `tasty-quickcheck`
  (`build-depends` already present in the test suite — see
  `white-list-dns.cabal`, no addition needed). Keep the generators simple:
  arbitrary `ByteString` labels built from a small printable alphabet are enough
  to exercise the suffix logic; there is no need to generate wire-format bytes
  for this property, since `DNS.Whitelist` operates purely on label lists.

### Step 3 — `DNS.Builder.buildServFail`

- **Test first**: take Q1 (master reference §12) — parsed, no OPT. Call
  `buildServFail pq Nothing`. Expected header bytes 2-3: `0x80`-with-RD-bit-copied
  / `0x02` (QR=1, OPCODE=0, RCODE=2 SERVFAIL); question echoed; ARCOUNT=0.
  Cross-check the exact byte pattern against the existing `buildFORMERR`/
  `buildNOTIMP` tests' structure (same header-byte-2 formula: `0x80 OR (query
  byte 2 AND 0x01)`, per master reference §4.4 step 2) with RCODE nibble 2.
- **Test**: take Q1E (master reference §12, the 40-byte EDNS query). Call
  `buildServFail pq (Just optInfo)`. Expected: question echoed, ARCOUNT=1, the
  11-byte OPT per §5.4 appended (same OPT-echo behavior already exercised by the
  existing NXDOMAIN/NOTIMP/FORMERR OPT tests).
- **Round-trip test**: feed `buildServFail`'s output back into `DNS.Parser.parseQuery`
  and assert it parses cleanly (same round-trip discipline as Milestones 1-2 —
  master reference §12 Phase 2's "every builder output round-trips" property).
- Reference: master reference §4.4 (byte construction, RCODE substitution note),
  §5.4 (OPT echo), §9.1 step 6 (SERVFAIL is question-echoed, OPT-appended-if-present).

### Step 4 — `DNS.Pipeline`: wire the whitelist into the decision

- **Test first**:
  - `handleMessage <Q1 for example.com>` (allowed) `== Just <SERVFAIL response>`
    (was NXDOMAIN before this milestone — update/extend the existing Milestone 1/2
    test fixtures rather than duplicating them, since Q1's QNAME _is_
    `example.com`, one of the three hard-coded entries; double check which
    existing tests assumed Q1 is blocked and update them to reflect that
    `example.com` is now allowed).
  - A query for a name NOT in the whitelist (e.g. `notexample.com`, built the
    same way the existing tests construct query bytes) still `==  Just <NXDOMAIN
    response>`, unchanged behavior.
  - Existing NOTIMP/FORMERR/BADVERS routing tests are unaffected — these gates
    run before the whitelist check, so a non-QUERY opcode or QDCOUNT>1 case
    against an allowed name must still produce NOTIMP/FORMERR, never the
    allowed-placeholder. Add at least one test that asserts this ordering
    explicitly (e.g. an opcode-2 query for `example.com` still yields NOTIMP).
- Reference: master reference §3 (pipeline step ordering — whitelist decision is
  step 6, after opcode/QDCOUNT/OPT/BADVERS gates), §3.5 (decision is on
  normalized QNAME only, independent of QTYPE/QCLASS).
- Implement: extend `QueryDecision`, `decideFromQuery`, and `buildResponse` as
  described in "Core primitives" above.

### Step 5 — Regression: Milestones 1-2 tests must remain green except where this

milestone deliberately changes behavior

- Run `task test` (or `cabal test`) after Step 4. Every Milestone 1/2 test that did
  not involve `example.com`, `google.com`, or `haskell.org` as the queried name
  must pass unchanged. Any test that _did_ use one of those three names as a
  "blocked" example must be updated to reflect that it is now allowed — and a
  comment should mark why (this milestone's hard-coded whitelist), so a future
  reader isn't confused by a vector that used to assert NXDOMAIN and now asserts
  SERVFAIL.

### Step 6 — Update the cabal file

- Add `DNS.Whitelist` to the `library` stanza's `exposed-modules:` in
  `white-list-dns.cabal`. No new `build-depends` entries are needed for either
  the library or the test suite (`tasty-quickcheck` is already present from
  Milestone 2).

### Step 7 — Manual verification

Start the server with `task run` (or `cabal run`) on the existing hard-coded port
(15353, per the Milestone 1/2 plans — unchanged).

From a second terminal:

```bash
# 1. Allowed name → placeholder SERVFAIL (no upstream yet, expected in this milestone)
dig @127.0.0.1 -p 15353 +noedns example.com
# Expected: status: SERVFAIL, question section echoing example.com. IN A

dig @127.0.0.1 -p 15353 +noedns google.com
dig @127.0.0.1 -p 15353 +noedns haskell.org
# Expected: same SERVFAIL placeholder behavior

# 2. Subdomain of an allowed name → also SERVFAIL (suffix match)
dig @127.0.0.1 -p 15353 +noedns www.example.com
# Expected: status: SERVFAIL

# 3. Non-whitelisted name → unchanged NXDOMAIN behavior from Milestones 1-2
dig @127.0.0.1 -p 15353 +noedns notexample.com
# Expected: status: NXDOMAIN, ARCOUNT: 0

# 4. EDNS(0) still echoes OPT correctly on the new SERVFAIL path
dig @127.0.0.1 -p 15353 +edns=0 example.com
# Expected: status: SERVFAIL, ARCOUNT: 1 (OPT record present)

# 5. Gates still take priority over the whitelist (opcode/QDCOUNT checks unaffected)
dig @127.0.0.1 -p 15353 +opcode=1 example.com 2>/dev/null || \
  echo "Note: manual raw packet required if dig does not expose +opcode"
# Expected: status: NOTIMP, even though example.com is whitelisted

# 6. TCP path with the new whitelist behavior
dig @127.0.0.1 -p 15353 +tcp +noedns example.com
# Expected: status: SERVFAIL
```

Run `task test` and confirm all tests (Milestones 1-3) pass, and `task fmt` to
format any new/edited `.hs` files with fourmolu.

### Step 8 — Architecture documentation review

After implementation:

1. **`ai-context/architecture/02-module-decisions.md`**: add an entry recording
   why `DNS.Whitelist` exposes only `isAllowed :: [ByteString] -> Bool` (the
   normalisation and the hard-coded entry list are fully internal — a future
   Milestone 6 file-loading rewrite of this module's _internals_ should not need
   to change `DNS.Pipeline` at all), and why the suffix match operates on label
   lists rather than dotted strings (master reference §8.1's recommended
   **UPDATE (2026-06-18)**: The roadmap has been updated — Milestone 5 (CNAME
   dynamic allowlist) was removed, and the former Milestone 6 (configuration) is
   now Milestone 5.
   formulation, already mirrored by the existing `pqQName :: [ByteString]`
   primitive — no new representation introduced).
2. **`ai-context/architecture/00-architecture-index.md`**: add a pointer to
   master reference §8 (whitelist matching logic) if not already referenced.
3. Run `dprint fmt` on any `.md` file touched.

## Open questions for the implementing agent

- Whether `buildServFail` should share a helper with `buildFORMERR`/`buildNOTIMP`
  (Step 3) — only worth doing if the existing code already has an obvious
  extraction point; otherwise duplicate the small amount of header-byte logic
  rather than forcing a refactor into this milestone's scope.
- Exact suffix-comparison implementation in `DNS.Whitelist` (Step 2: reversed-list
  comparison vs. length-then-drop comparison) — pick either; document the choice.

## Navigation

- ← Back to [Implementation Roadmap](../briefs/2026-06-12-implementation-roadmap.md)
- → Master reference sections used: §2.5, §3 (pipeline ordering), §3.5, §4.4, §5.4,
  §8.1, §8.2, §9.1 step 6, §12 (Phase 4 acceptance criteria — file-loading vectors
  excluded since the whitelist is hard-coded this milestone)
  (`docs/dns-whitelist-proxy-master-reference.md`)
- → Related plans: [Milestone 1 plan](2026-06-12-01-milestone-1-plan.md),
  [Milestone 2 plan](2026-06-17-00-milestone-2-plan.md)
- → Haskell patterns: `ai-context/guidelines/HASKELL_GUIDELINES.md`
- → Existing module decisions: `ai-context/architecture/02-module-decisions.md`
