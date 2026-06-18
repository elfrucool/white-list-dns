# Haskell Guidelines

## Language & Build

- Language edition: **GHC2024** (set in `white-list-dns.cabal`)
- Compiler: GHC 9.10.3 (via devenv/Nix)
- Build tool: `cabal build` / `cabal test`
- Warnings: `-Wall` is on for all targets; keep the build warning-free

## Module Structure

Map one Haskell module per implementation phase (§10 of the master reference):

| Cabal source dir | Module             | Phase |
| ---------------- | ------------------ | ----- |
| `src/`           | `DNS.Parser`       | 1     |
| `src/`           | `DNS.Builder`      | 2     |
| `src/`           | `DNS.Listener.UDP` | 3     |
| `src/`           | `DNS.Whitelist`    | 4     |
| `src/`           | `DNS.Forwarder`    | 5     |
| `src/`           | `DNS.Listener.TCP` | 7     |
| `src/`           | `DNS.Config`       | 8     |
| `app/`           | `Main`             | 8     |

Expose only the minimum surface from each module (black-box principle). Internal helpers
belong in unexported functions or a `DNS.Internal.*` module that is not re-exported.

## Project Layout

- `src/` — all program logic, pure and effectful, anything that belongs in
  the library and could be reused or tested independently of the executable.
- `app/` — **hard rule**: CLI argument/flag parsing, configuration loading,
  and wiring components together at startup only. No business logic here —
  if `app/Main.hs` needs more than constructing values and calling into
  `src/`-defined functions, that logic belongs in `src/`.
- `test/` — all tests. No fixed structure is required; organize by feature
  or phase as makes sense, doesn't need to mirror `src/`'s module layout.

## Key Library Choices

- **`Data.ByteString` / `Data.ByteString.Strict`** — use `ByteString` everywhere for DNS wire
  data. `ByteString` is the primitive. Avoid `String` or `Text` for any protocol bytes.
- **`Data.ByteString.Builder`** — for constructing response messages byte-by-byte (§4.4, §5.4).
  Build into a `Builder`, then `toLazyByteString` / `toStrict` once at send time.
- **`network` package** — `Network.Socket` for UDP/TCP sockets. Wrap all socket calls behind
  module boundaries so the implementation can be swapped.
- **`async` + `stm`** — for concurrent query handling (§7.2, §9.2 strategy b). Use `STM`
  `TVar`/`TMap` for the pending-query ID table; it gives atomic swap-on-replace for free.
- **`time`** — `Data.Time.Clock` for TTL expiry in the CNAME dynamic allowlist (phase 5b).

Add dependencies to `white-list-dns.cabal` as each phase is implemented; do not add them
speculatively.

### Adding Dependencies & Language Extensions

When an agent discovers, mid-task, that a new third-party library or a new
`{-# LANGUAGE ... #-}` pragma is needed to proceed, it must stop and raise this
with the user before writing any code that depends on it. This applies to
genuinely new additions only — swapping or removing an existing
dependency/pragma is not covered by this rule (use judgement). Once agreed,
add the dependency/pragma as described above (don't add speculatively).

## Byte Parsing Patterns

The parser (phase 1) is a pure function: `ByteString -> Either ParseError ParsedQuery`.
Never do I/O inside the parser.

Use explicit index arithmetic over `ByteString` rather than parser combinator libraries —
the master reference specifies the exact algorithm (§2.3) and it maps cleanly to direct
indexing:

```haskell
-- Good: mirrors the RFC algorithm exactly
parseLabel :: ByteString -> Int -> Either ParseError ([ByteString], Int)

-- Avoid: parser combinators obscure the offset accounting that the RFC specifies
```

For 16-bit big-endian reads:

```haskell
import Data.ByteString (index)
import Data.Word (Word16)

readWord16BE :: ByteString -> Int -> Word16
readWord16BE bs i = fromIntegral (bs `index` i) `shiftL` 8
                 .|. fromIntegral (bs `index` (i + 1))
```

## Testing

- Unit tests live in `test/Main.hs` (or subdirectories once there are many).
- The master reference §12 gives byte-exact acceptance vectors (Q1, R1-NX, Q1E) — encode
  these as `ByteString` literals and test the parser and builder against them directly.
- Every builder output should round-trip through the parser without error (property stated in
  §12 phase 2).
- Use `tasty` + `tasty-hunit` as the test framework; add to `build-depends` in the test suite.
- Code splits into two categories for testing purposes: **pure logic**
  (e.g. `DNS.Parser`, `DNS.Builder`, `DNS.Whitelist`) and **effectful code**
  (e.g. `DNS.Listener.*`, anything touching IO). Keep this split as a
  convention — don't mix significant pure logic into effectful modules.
- For pure logic with non-trivial edge cases, prefer property-based tests over
  enumerating example cases by hand, _unless_ the property/generator needed
  would itself be more complex than the logic being tested — in that case
  plain example-based (`tasty-hunit`) tests are fine.
- Use **QuickCheck** (`tasty-quickcheck`) for property-based testing — it's
  already a declared dependency and already in use (see `propertyTests` in
  `test/Main.hs` for the existing style/idioms to follow: `QC.Gen`,
  `QC.forAll`, `QC.testProperty`).
- For effectful code, mock the effect via a typeclass (or record-of-functions)
  interface: production code uses the real IO-backed instance, tests inject a
  fake/in-memory instance. Don't reach for full integration tests against real
  sockets/IO as the default — reserve those for cases a mock can't cover.

## Error Handling

- Parser errors are typed (not `String`): define a sum type `data ParseError = Truncated | PointerLoop | ReservedLabelType | ...`
- Never use `error` or `undefined` in production paths; use `Either` or `Maybe`.
- Startup failures (bad whitelist file) should `die` with a human-readable message including
  file name and line number (mirrors RFC 1035 §5.2 load-or-fail principle).
