# Milestone 5 Plan — Configuration and Orchestration

**Status**: Planned
**Roadmap**: [Implementation Roadmap](../briefs/2026-06-12-implementation-roadmap.md) — see
"Milestone 5 — Configuration and orchestration"

## First action when moving from plan mode to build mode

**Before writing any code**, re-read the "Decisions made during plan review" section below.
If, while reviewing this plan in plan mode, the implementing agent asks the user further
clarifying questions and the answers change scope or design choices, the **first action
after switching to build mode** must be to record those new decisions in this section —
appended below the existing entries, not overwriting them — before touching any source
file. This mirrors the convention already established in
[Milestone 4's plan](2026-06-18-00-milestone-4-plan.md). The point is that another agent
(possibly from a different provider, possibly in a fresh session with no memory of this
conversation) must be able to read this file alone and understand every decision that
shaped the implementation.

## Decisions made during plan review

The following design questions were already resolved with the user while writing this
plan (not left for the implementing agent to re-litigate, but recorded here for
traceability):

1. **Daemonization**: foreground-only. The Haskell program does **not** fork, `setsid`, or
   detach from its controlling terminal. Backgrounding, restart-on-crash, and log capture
   are delegated entirely to an external service manager (systemd or equivalent). No
   `--daemonize` flag, no PID file, no stdio redirection code. A sample systemd unit file
   is included as documentation (see step "Systemd unit file" below) so the expectation is
   concrete rather than just prose. Since the documented default port (decision #5) is `53`,
   which needs elevated privilege to bind on Linux, the sample unit must demonstrate a
   concrete privilege-handling approach rather than just prose about it — e.g.
   `AmbientCapabilities=CAP_NET_BIND_SERVICE` + `CapabilityBoundingSet=CAP_NET_BIND_SERVICE`
   with a non-root `User=`, which is the standard systemd idiom for "bind a low port without
   running as root." (Running with `--port 15353` under a non-root `User=` and no special
   capabilities remains the documented escape hatch for environments without that
   capability.)
2. **No runtime hot-reload of anything — restart to apply any change.** An earlier pass of
   this plan designed a filesystem-watch-based hot-reload for the whitelist file only
   (using `fsnotify`, with fail-soft behavior on a bad reload). That design was revisited
   and dropped: the robustness work it required — debouncing bursty filesystem events,
   filtering directory-watch events down to the right file, distinguishing "the watch
   itself failed to start" from "a reload's content was bad," and recovering a crashed
   watcher thread — added real complexity in service of a feature whose only benefit was
   "avoid restarting the process." Master reference §8.6 itself only ever describes
   hot-reload as a non-binding "future extension point," never a requirement. The decision
   now: the whitelist, the port, the upstream list, the timeout, and the retry count are
   all loaded **once at startup** and fixed for the process's lifetime. The only way to
   apply a changed whitelist file or a changed config file/CLI flag is to restart the
   process (`systemctl restart white-list-dns`, or an equivalent kill-and-relaunch under
   any other supervisor or by hand). This removes the `fsnotify` dependency entirely, the
   need for any whitelist-side `TVar`/atomic-swap machinery, and an entire class of edge
   cases this project doesn't need to solve.
3. **CLI/config-file approach**: **optparse-applicative** for flag parsing (new
   dependency — add to `white-list-dns.cabal`'s executable `build-depends`; the library
   does not need it, per the `app/` hard rule that flag parsing lives only in
   `app/Main.hs`/`DNS.Config`), plus a line-oriented `key = value` config file (mirroring
   the whitelist file's own plain-text convention: `#` comments, blank lines ignored,
   `LF`/`CRLF` tolerant). The config file is **required** — the executable takes a
   mandatory `--config <path>` flag; there is no implicit default config-file location to
   search.
4. **Precedence**: CLI flags override the config file's values; the config file provides
   the value otherwise. There is no third "built-in default" layer for any value covered
   by the config file/CLI flags (port, whitelist path, upstreams, timeout, retries) — every
   one of those must come from the config file unless overridden by a flag. If a value is
   missing from both the config file and the CLI flags, that is a validation failure (a
   `die` with a diagnostic naming the missing key), not a silent fallback — see Step 5's
   test list below for the concrete "missing `whitelist` key" vector.
5. **Defaults baked into the sample config/docs** (not code defaults, since the config file
   is mandatory): port `53` (the standard DNS port — note this is a deviation from the
   `15353` hardcoded in every prior milestone for unprivileged local testing; document in
   `--help` and the sample config that running on `53` requires elevated privileges or
   `CAP_NET_BIND_SERVICE` on Linux, and that local development should pass `--port 15353`
   or set it in a dev config file), whitelist path `./whitelist.txt`, upstream default
   `8.8.8.8:53` with `1.1.1.1:53` as the documented fallback (master reference §9.4),
   timeout `2` seconds, retries `2` (master reference §9.3) — matching the values already
   hardcoded in `DNS.Forwarder` today, now expressed as documented defaults in the sample
   config rather than literally hardcoded in source.
6. **Config file format details** (not yet bottomed out — decide while writing
   `DNS.Config`, document the final grammar in this file's "Decisions" section per the
   first-action rule above): keys are `port`, `whitelist`, `timeout-seconds`,
   `retries`, and a repeatable `upstream = host:port` key (one line per upstream address,
   in priority order — first line is primary). This mirrors the whitelist file's
   line-oriented, repeatable-entry style (master reference §8.3) rather than introducing a
   nested/structured format (YAML/JSON), which would pull in `aeson`/`yaml` for no benefit
   this project needs.
7. **IPv6 upstream literals**: supported via bracket notation, the same `[host]:port`
   convention used by HTTP/URI literals (RFC 3986 §3.2.2) to disambiguate an IPv6
   address's own embedded colons from the `host:port` separator. **Revised from this
   plan's first draft**, which deferred IPv6 entirely — the bracket-detection parsing
   needed turned out small enough that there's no compelling reason to defer it, and an
   example config demonstrating mixed IPv4/IPv6 upstreams is part of this milestone's
   documentation deliverable (see "Example config file" below). The `upstream` value
   grammar: if the value starts with `[`, parse up to the matching `]` as the host (an
   IPv6 literal, used as-is — no validation that it's a _well-formed_ IPv6 address beyond
   "non-empty and bracket-balanced"; `Network.Socket`'s own resolution will reject a
   genuinely bad literal at connect time), require a `:` immediately after `]`, and parse
   the remainder as a numeric port (e.g. `[2001:4860:4860::8888]:53`). Otherwise (no
   leading `[`), split on the rightmost `:` as before — unambiguous for IPv4 dotted-quad
   addresses and DNS hostnames, neither of which contains a colon. A bracket value with no
   closing `]`, no `:port` immediately following it, or a non-numeric/missing port is a
   config-validation failure naming the line, same posture as every other validation in
   this project. Master reference §9.4's own examples are IPv4-only; this addition is new
   ground beyond the master reference, same as decisions #1–#2.
8. **Unknown config-file keys**: rejected, not silently ignored — the same "fail loudly"
   posture as every other config/whitelist validation in this project (master reference
   §8.5's load-or-refuse principle, applied by analogy). An unrecognized key on a
   non-comment, non-blank line is a load-time error naming the file and line number, not a
   silently-ignored typo.

9. **`DNS.Forwarder`'s configurable parameters are bundled into a
   `ForwarderConfig` record** (`upstreams`, `timeoutMicros`, `retries`),
   passed as one extra parameter to `forward` rather than three bare
   positional args. Resolves the corresponding "open question" below:
   bundling keeps `forward`'s signature from growing past 7 positional
   arguments and groups "the resolver's tunables" as one cohesive unit,
   distinct from `Transport` (behavior) and the `idCounter` `TVar` (mutable
   state), which stay separate params as today.
10. **N-upstream attempt-order generalization (step 4)**: cycle through the
    configured upstream list in order, repeating from the start, for
    `retries + 1` total attempts — the simplest generalization of the
    existing 2-upstream `[U0, U1, U0]` behavior (the `retries = 2`,
    2-upstream special case: 3 attempts, cycling U0,U1,U0).
11. **`DNS.Pipeline`'s whitelist-predicate parameter gets a named type
    alias**: `type IsAllowed = [ByteString] -> Bool`, defined in
    `DNS.Pipeline`. Reads more clearly at the `decide`/`decideFromQuery`/
    `handleMessage`/`app/Main.hs` call sites than an inline function type,
    and matches `DNS.Forwarder`'s existing `Forward` alias convention.
12. **Systemd unit file and sample config file location**: flat files in
    `docs/` (e.g. `docs/white-list-dns.service`,
    `docs/white-list-dns.conf.example`), alongside the existing master
    reference. No packaging/release guideline exists under
    `ai-context/guidelines/` to follow instead, and `docs/` is currently
    flat (only the master reference lives there) — a new subdirectory isn't
    warranted for two files.
13. **No shared line-parsing helper between `DNS.Config` and
    `DNS.Whitelist`**: each implements its own small "strip BOM, normalize
    CRLF, skip blank/comment lines, trim" logic independently. Per this
    project's default ("duplicate unless extraction is small and obviously
    correct"), and because the two formats diverge immediately after that
    point (`key = value` vs. plain/`.`-prefixed domain entries), a shared
    abstraction would cost more than the ~10 lines it saves.
14. **Config file grammar specifics**: whitespace around `=` is optional and
    trimmed (`key=value` and `key = value` both valid); `upstream` line
    order is load-bearing (first occurrence = primary, in priority order);
    keys are case-sensitive, lowercase-hyphenated as already listed in
    decision #6 above.

## Example config file

A concrete illustration of decisions #3–#8 together — every key, reasonable values, and a
mixed IPv4/IPv6 upstream list demonstrating decision #7's bracket-literal syntax. This is
not the shipped sample file verbatim (Step 8 below decides its exact repo location and may
trim it down), just a reference for what a valid file looks like:

```
# white-list-dns sample configuration
# Lines starting with # and blank lines are ignored.

port = 53
whitelist = ./whitelist.txt
timeout-seconds = 2
retries = 2

# upstream is repeatable; first line is primary, the rest are fallbacks in
# order. IPv4 addresses and hostnames use plain host:port. IPv6 addresses
# must be bracketed (decision #7) so their own colons aren't mistaken for
# the host:port separator.
upstream = 8.8.8.8:53
upstream = 1.1.1.1:53
upstream = [2001:4860:4860::8888]:53
upstream = [2606:4700:4700::1111]:53
```

This lists Google's and Cloudflare's public resolvers in both address families purely as
recognizable, reasonable example values — not an endorsement or a default the code should
hardcode (decision #5's actual code-relevant defaults are unaffected by this example; the
example simply demonstrates the format with more entries than the bare minimum).

## Example whitelist file

The `whitelist` config key (decision #6) above points at a file in this milestone's
rewritten format (Step 2's "in scope" bullets): line-oriented, `#` comments, blank lines
ignored, one entry per line, matching the master reference §12 Phase 4 vectors already
used as Step 2's test cases:

```
# white-list-dns sample whitelist
# Lines starting with # and blank lines are ignored.

# A plain entry matches itself and any subdomain (exact + suffix match,
# master reference §8.1 mode 1): example.com, www.example.com, a.b.example.com.
example.com
google.com
haskell.org

# A trailing dot is equivalent to no trailing dot.
github.com.

# A leading-dot entry is suffix-only (master reference §8.1 mode 2): it
# matches subdomains (api.allowed.org) but NOT the bare name itself
# (allowed.org does not match).
.allowed.org
```

Matching is case-insensitive on the query side (`EXAMPLE.COM` matches `example.com`), and
the loader tolerates `CRLF` line endings and a leading UTF-8 BOM (master reference §8.3),
so this file is portable to whatever tooling/editor produced it. A malformed entry — an
empty label from `bad..entry.com`, a label over 63 octets, or a name over 255 octets total
— is a load-time error naming the offending line, the same "fail loudly" posture as every
other validation in this project (master reference §8.5's load-or-refuse pattern).

## Goal

Tie every prior milestone together into the deployable proxy described by master reference
§10 phase 8: every hard-coded value introduced in Milestones 1–4 (listening port `15353`,
the whitelist's hardcoded entry list in `DNS.Whitelist`, the upstream address list/timeout/
retry count in `DNS.Forwarder`) becomes configurable via a config file plus CLI flag
overrides, with documented defaults and a clean non-zero-exit startup failure on invalid
configuration or an unreadable/malformed whitelist file. Daemonization is documented (not
coded) via a sample systemd unit; applying any configuration or whitelist change — new
scope beyond the master reference, resolved with the user above — is done by restarting the
process, not by any in-process hot-reload mechanism.

The observable behavior changes from "every value is fixed at compile time" (Milestones
1–4) to "the operator controls port, whitelist path, upstream list, timeout, and retries
via a config file and flags, and applies any change by restarting the process."

## Scope boundaries

**In scope:**

- A new `DNS.Config` module (per `ai-context/guidelines/HASKELL_GUIDELINES.md`'s module
  map, this is phase 8) responsible for:
  - Defining the `Config` record: `configPort :: PortNumber`, `configWhitelistPath ::
    FilePath`, `configUpstreams :: [(HostName, PortNumber)]`, `configTimeoutSeconds ::
    Int`, `configRetries :: Int`.
  - Parsing the `key = value` config file (decision #6) into a `Config`, with the same
    "fail loudly, name the file and line number" posture as the whitelist loader (master
    reference §8.5's load-or-refuse pattern, RFC 1035 §5.2).
  - Parsing CLI flags via `optparse-applicative`: `--config <path>` (required), `--port`,
    `--whitelist`, `--upstream` (repeatable; if given at all on the CLI, it **replaces**
    the config file's entire upstream list rather than merging — document this explicitly
    in `--help`), `--timeout-seconds`, `--retries` (all optional overrides).
  - Merging CLI overrides onto the parsed config-file `Config` (decision #4).
  - Parsing each `upstream` value as either a bracketed IPv6 literal plus port
    (`[host]:port`) or a plain IPv4/hostname plus port (`host:port`), per decision #7.
  - Validating the merged result (port in range, upstream `host:port`/`[host]:port` pairs
    parse, timeout/retries positive) and `die`-ing with a diagnostic on any failure (per
    `HASKELL_GUIDELINES.md`'s "Error Handling" section).
- Rewriting `DNS.Whitelist` from its current hardcoded-list form to:
  - A pure `Matcher` type (replacing the implicit hardcoded `allowedEntries` list) built by
    a pure parsing function over the config file's line-oriented format (master reference
    §8.2–§8.4: normalisation, exact/suffix matching rules, recommended "k candidate
    suffixes against a hash set" data structure for phase-1 entry counts).
  - `loadWhitelistFile :: FilePath -> IO (Either WhitelistError Matcher)` — read-once
    startup loading (§8.5), refusing (returning `Left`) on a missing file, unreadable file,
    or any malformed entry (empty label, label >63 octets, total >255 octets, illegal `*`
    wildcard per §8.1 mode 3's "reserved, not implemented" note), naming the offending line.
  - `isAllowed :: Matcher -> [ByteString] -> Bool` — same matching semantics as today
    (exact + suffix, §8.1 modes 1–2), now taking the loaded `Matcher` as an explicit
    argument instead of closing over a hardcoded list. **No reload entry point, no
    `TVar`, no filesystem watch** — per decision #2, the `Matcher` returned by
    `loadWhitelistFile` at startup is used for the lifetime of the process.
- Threading the now-file-loaded whitelist `Matcher` through `DNS.Pipeline`: `decide` gains
  an explicit `[ByteString] -> Bool` predicate parameter, supplied **once** by
  `app/Main.hs` as a plain partial application of `DNS.Whitelist.isAllowed` to the
  `Matcher` loaded at startup — a plain function value, not an `IO` action, not a `TVar`,
  not anything that needs re-reading per query (per decision #2, the matcher never
  changes after startup). `decide` stays exactly as pure as it already is today; this is
  purely a parameter-threading change, not an effectfulness change.
- Threading `DNS.Config`'s `Config` values into `DNS.Forwarder`: `upstreams`,
  `attemptOrder`, and `attemptTimeoutMicros` (currently hardcoded top-level bindings in
  `DNS.Forwarder`, see `src/DNS/Forwarder.hs:64-80`) become parameters passed into `forward`
  (or into a small `ForwarderConfig` record bundling them, parallel to how `Transport`
  and the ID-counter `TVar` are already explicit parameters) — decide the exact shape
  during implementation, but the constraint is: **no top-level hardcoded upstream
  list/timeout/retry-count binding remains in `DNS.Forwarder` after this milestone.**
  Retries become a parameter too: `attemptOrder` is currently always exactly
  `[U0, U1, U0]` for a 2-element hardcoded list; the configurable form must build the
  analogous "primary then alternates, repeating until the retry budget is spent" sequence
  for an arbitrary-length configured upstream list (master reference §9.3, §9.4).
- `app/Main.hs` rewritten to (wiring only, per the `app/` hard rule):
  1. Parse `Config` via `DNS.Config` (`die`s on failure — process never starts with bad
     config).
  2. Load the whitelist once via `DNS.Whitelist.loadWhitelistFile` (`die`s on failure —
     master reference §8.5, unchanged posture from before this milestone).
  3. Build the `[ByteString] -> Bool` predicate by partially applying
     `DNS.Whitelist.isAllowed` to the loaded `Matcher`, and pass it into `DNS.Pipeline`.
  4. Construct the `Transport`/ID-counter exactly as today, now passing `Config`'s
     upstream/timeout/retry values into `DNS.Forwarder.forward` instead of relying on
     `DNS.Forwarder`'s old hardcoded bindings.
  5. Bind the listeners on `Config`'s port (was the hardcoded `15353`).
- A sample systemd unit file (decision #1), added as documentation — e.g.
  `docs/white-list-dns.service` or alongside other docs (pick a location consistent with
  this repo's existing `docs/` layout; check during implementation) — showing `ExecStart`
  with `--config`, `Restart=on-failure`, and journal-based logging (no `StandardOutput=`
  override needed if `Main.hs` keeps using `putStrLn`/stderr, since systemd captures both
  by default). The unit deliberately has **no `ExecReload=`** — per decision #2 there is no
  in-process reload signal to send; document in the unit file's comments (or the
  accompanying prose) that applying any configuration or whitelist change requires
  `systemctl restart`, not `systemctl reload`.
- A sample config file (e.g. `docs/whitelist-dns.conf.example` or similar) demonstrating
  every key from decision #6 with the documented defaults from decision #5.
- Unit tests for: `DNS.Config`'s file-parsing and CLI-merging logic (good and bad inputs,
  per the master reference §12 Phase 8 acceptance vectors) and `DNS.Whitelist`'s
  file-parsing/validation (already partially covered if Milestone 3 wrote tests against a
  hardcoded list — extend/replace those to exercise the new file-loading path with the
  master reference §12 Phase 4 vectors).
- Updating `white-list-dns.cabal`: add `optparse-applicative` (executable `build-depends`
  only); add `DNS.Config` to the library's `exposed-modules`.

**Explicitly out of scope (do not implement):**

- Any form of process self-daemonization (fork/`setsid`/PID file/stdio redirection) —
  decision #1. The systemd unit file is documentation, not code.
- Any in-process hot-reload of any value, whitelist included — decision #2. Do not add
  socket-rebinding logic, filesystem-watch logic, signal handling (`SIGHUP` or otherwise),
  or any `TVar`-based swap machinery for config or whitelist values. Applying a change
  means restarting the process; this is a deliberate scope reduction from an earlier draft
  of this plan, not an oversight.
- A structured (YAML/JSON/TOML) config file format, and the `aeson`/`yaml`/`toml`
  dependency that would imply — decision #6 chose a plain `key = value` format
  specifically to avoid this.
- The master reference §15 / roadmap-removed CNAME dynamic allowlist feature — already
  removed from the roadmap (see `2026-06-18-00-milestone-4-plan.md`'s update notes and
  `ai-context/architecture/02-module-decisions.md`); not part of this milestone either.
- Any change to NXDOMAIN/FORMERR/NOTIMP/BADVERS construction, EDNS(0) handling, or the
  forwarding retry/TC-bit/ID-rewrite _logic itself_ (as opposed to its now-configurable
  _parameters_) — `DNS.Builder`, `DNS.Parser`, and `DNS.Forwarder`'s sequencing algorithm
  are otherwise untouched.
- TLS/DoH/DoT or any non-plaintext-DNS transport — out of scope for the whole project per
  the master reference's "Explicitly out of scope" section (§0).

## Core primitives and black-box module boundaries

| Module                 | Responsibility (this milestone)                                                                                                                                                                    |
| ---------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `DNS.Config`           | New. Pure-ish: parse config file + CLI flags into a validated `Config` record. Effectful only at the edges (`readFile`, `die`). Depends on nothing else in this project.                           |
| `DNS.Whitelist`        | Rewritten. Adds file parsing/validation (`loadWhitelistFile`) and a pure `Matcher` type. `isAllowed` becomes `Matcher -> [ByteString] -> Bool`. Loaded once at startup; no reload, no watcher.     |
| `DNS.Pipeline`         | `decide` gains an explicit `[ByteString] -> Bool` parameter, supplied once by `app/Main.hs`. No `TVar`, no `IO` involved for this — `decide` stays exactly as pure as it is today.                 |
| `DNS.Forwarder`        | Loses its hardcoded `upstreams`/`attemptTimeoutMicros`/implicit-retry-count bindings; these become parameters (exact shape — bare args vs. a small config record — decided during implementation). |
| `DNS.Listener.UDP/TCP` | Unchanged except for receiving the configured port from `app/Main.hs` instead of a literal.                                                                                                        |
| `app/Main.hs`          | Rewritten wiring: parse config, load whitelist once, construct `Transport`/ID-counter, bind listeners — no new logic, no new background threads, per the `app/` hard rule.                         |

## Implementation steps

Each step involving pure or fake-IO-backed logic follows test-first: write the test (red),
implement (green). Production code lives in `src/`; tests live in `test/`. Wiring-only code
lives in `app/`.

### Step 1 — Update `white-list-dns.cabal`

- Add `optparse-applicative` to the executable stanza's `build-depends` only (flag parsing
  is `app/`/`DNS.Config` territory; the library itself never parses CLI flags).
- Add `DNS.Config` to the library's `exposed-modules`.
- Check current Hackage/Stackage versions for `optparse-applicative` at implementation
  time (do not guess version bounds from memory) and pick bounds consistent with the
  existing style in this file (e.g. `>=X.Y && <X.(Y+1)` for a minor-version ceiling,
  matching how `async`/`stm`/`network` are already constrained).
- Only add `optparse-applicative` to the **test-suite** stanza's `build-depends` if the
  tests end up constructing its types directly (e.g. calling `execParserPure` to test
  `DNS.Config`'s CLI parser in isolation) — mirrors the same conditional call-out the
  Milestone 4 plan made for `async`/`stm`. Tests that only call `DNS.Config`'s exported
  functions with plain `String`/`FilePath` arguments don't need it as a direct test-suite
  dependency, since they reach the library transitively through `white-list-dns`.

### Step 2 — `DNS.Whitelist`: file parsing and the `Matcher` type

- **Test first**, against the master reference §12 Phase 4 vectors (already quoted in full
  in §12 of `docs/dns-whitelist-proxy-master-reference.md:898-910`):
  - `example.com\n# comment\n\n.allowed.org\n` loads successfully; `example.com` and
    `www.example.com` match; `allowed.org` does NOT match (suffix-only entry);
    `api.allowed.org` matches; `notexample.com` does NOT match; `EXAMPLE.COM` (post
    query-side normalisation) matches.
  - Missing file path → `Left` with a diagnostic naming the path.
  - `bad..entry.com` (empty label) → `Left` naming the line number.
  - `example.com.` (trailing dot) → identical behavior to `example.com`.
  - `CRLF` line endings + leading UTF-8 BOM, containing `example.com` → loads identically
    to the `LF`/BOM-less case.
- Reference: master reference §8.1–§8.5, RFC 1035 §3.1 (length limits), §2.3.3 (case
  insensitivity already covered by existing `normalizeLabel`), §5.2 (load-or-refuse).
- Implement: a `Matcher` type wrapping the existing label-list suffix-match logic (the
  current `isSuffixMatch`/`normalizeLabel` functions in `src/DNS/Whitelist.hs:35-53` are
  reusable as-is — only the _source_ of the entry list changes, not the matching
  algorithm), plus the line-oriented file parser (split on `\n`, strip `\r`, strip BOM,
  skip blank/`#`-comment lines, trim whitespace, validate per §8.2, distinguish plain vs.
  `.`-prefixed suffix-only entries per §8.1 mode 2's leading-dot syntax).
- Update `ai-context/architecture/02-module-decisions.md`'s existing "`DNS.Whitelist`
  exposes only `isAllowed`" entry (`02-module-decisions.md:149-160`) — it already has a
  forward-pointing note anticipating this milestone's rewrite; update it in place to
  describe what actually changed rather than leaving the anticipation note stale.

### Step 3 — `DNS.Pipeline`: explicit whitelist predicate parameter

- **Test first**: existing Milestone 3/4 `decide`/`handleMessage` tests need their call
  sites updated to pass an explicit `[ByteString] -> Bool` predicate instead of relying on
  `DNS.Whitelist.isAllowed`'s old implicit-hardcoded-list form — these should otherwise
  assert byte-identical results to before. Add one new test asserting `decide` actually
  uses the passed-in predicate rather than some other hardcoded behavior — call it twice
  with two different predicates (e.g. "allow everything" vs. "allow nothing") against the
  same query and assert the two calls disagree.
- Implement: add the `[ByteString] -> Bool` parameter to `decide`/`decideFromQuery`;
  `handleMessage` gains a matching parameter and threads it straight through to `decide`
  — a plain function value, no `TVar`, no `IO` getter, no abstraction layer needed (per
  decision #2, the predicate never changes after `app/Main.hs` constructs it once at
  startup). This is a strictly smaller change than `DNS.Pipeline`'s existing `Forward`
  abstraction for `DNS.Forwarder` — that one needs the indirection because forwarding is
  genuinely effectful per-call; the whitelist predicate is not.
- Update `ai-context/architecture/02-module-decisions.md` to record this new parameter on
  `decide`/`handleMessage`.

### Step 4 — `DNS.Forwarder`: configurable upstreams/timeout/retries

- **Test first**: existing Milestone 4 `forward`/`attemptUpstreams` tests, updated to pass
  an explicit upstream list/timeout/retry count instead of relying on the hardcoded
  top-level bindings — assert byte-identical behavior to before for the previously-tested
  2-upstream case. Add a new test case with a **3-element** configured upstream list,
  asserting the attempt order follows "primary, then alternates in order, repeating until
  the retry budget is spent" (generalizing the current `[U0, U1, U0]` special-case in
  `src/DNS/Forwarder.hs:72-75`) — pick and document the exact generalized sequencing rule
  during implementation (master reference §9.3/§9.4 describe the 2-upstream case
  concretely but don't fully specify the N-upstream generalization; document the choice
  made here, since this is exactly the kind of underspecified-by-the-master-reference
  judgment call that belongs in this plan's "Decisions" section once made).
- Implement: remove the hardcoded `upstreams`/`attemptTimeoutMicros` bindings; add
  parameters (or a small `ForwarderConfig` record) to `forward`, threaded through from
  `app/Main.hs`'s `Config`.

### Step 5 — `DNS.Config`: types, file parsing, CLI flags, merging, validation

- **Test first**, against the master reference §12 Phase 8 vectors
  (`docs/dns-whitelist-proxy-master-reference.md:950-959`):
  - `--port 5353 --whitelist /path/wl.txt --upstream 8.8.8.8:53 --upstream 1.1.1.1:53`
    (plus a `--config` pointing at a minimal/empty-ish file, since `--config` is mandatory
    in this project's design — adapt the vector's literal flag set to this project's
    required-config-file model, noting the adaptation explicitly in the test) → a `Config`
    with those exact values, CLI values winning over whatever the config file says.
  - No `--whitelist` flag and no `whitelist` key in the config file → process-level
    validation failure (non-zero exit / `die`), usage diagnostic naming the missing key.
  - Config file containing all keys with no CLI overrides → `Config` matching the file
    exactly; `--help` output documents the decision #5 defaults shown in the sample config.
  - A config-file line with an unparseable `upstream` value (e.g. missing port) → `Left`/
    `die` naming the file and line number, same posture as the whitelist loader.
  - `upstream = [2001:4860:4860::8888]:53` → parses to an IPv6 host and port `53`
    (decision #7's bracket-literal vector).
  - `upstream = [2001:4860:4860::8888]` (no `:port` after the closing bracket) and
    `upstream = [::8888:53` (unclosed bracket) → both `Left`/`die` naming the line number.
- Reference: master reference §10 phase 8 row, §12 Phase 8, RFC 1035 §5.2 (load-or-refuse,
  reused here for config validation by analogy).
- Implement the `Config` record, the `key = value` file parser (reusing whatever generic
  line-parsing helpers make sense to share with `DNS.Whitelist`'s file parser — judgment
  call on whether a shared tiny helper module is warranted, or whether the two formats are
  different enough that duplicating a few lines is more honest than forcing a shared
  abstraction; the project's own precedent in the Milestone 4 plan's "extract the TCP
  framing helper" step argues for sharing only when it's small and obviously correct), the
  `optparse-applicative` `Parser Config`-overrides type, the merge function, and validation.

### Step 6 — `app/Main.hs`: wiring

- Rewrite per the "in scope" bullet list above: parse `Config`, load whitelist (`die` on
  failure), build the whitelist predicate, construct `Transport`/ID-counter, pass
  `Config`'s upstream/timeout/retry values into `DNS.Forwarder.forward`, bind listeners on
  `Config`'s port.
- This step is wiring only — if it needs more than constructing values and calling into
  `src/`-defined functions, that logic belongs in `src/` instead (the `app/` hard rule).

### Step 7 — Manual verification

- `task test` (or `cabal test`) — confirm all Milestone 1–5 tests pass.
- `task fmt` (or `fourmolu`) on every new/edited `.hs` file; `dprint fmt` on every new/
  edited `.md`/config-example file.
- Manual run with a real config file and `dig`, confirming end-to-end behavior is
  unchanged from Milestone 4 (allowed names resolve, blocked names NXDOMAIN, EDNS(0)
  still works, TCP path still works) — reuse Milestone 4 plan's `dig` commands
  (`2026-06-18-00-milestone-4-plan.md`, step 9), now pointed at whatever port the test
  config specifies instead of the old hardcoded `15353`.
- Manual restart-to-apply verification (confirms decision #2's chosen behavior, not a
  watcher): start the server, `dig` a name that is NOT yet whitelisted (expect NXDOMAIN),
  append that name to the whitelist file **while the server keeps running**, `dig` again
  and confirm it is still NXDOMAIN (no in-process reload happened), then restart the
  process and `dig` once more to confirm the appended name now resolves. Repeat the
  inverse (remove a name, confirm it's still allowed until restart, then NXDOMAIN after).
- Manual config-validation verification: start with a missing/malformed config file,
  confirm non-zero exit and a clear diagnostic; start with a missing whitelist file,
  confirm non-zero exit naming the path (master reference §12 Phase 8's "no whitelist
  argument and no default file present" vector, adapted to this project's
  mandatory-`--config` model).

### Step 8 — Documentation

- Write the sample systemd unit file (decision #1, including the concrete
  `AmbientCapabilities`/`User=` privilege-handling lines, not just prose about needing
  them, and a comment noting there is no `ExecReload=` — restart is the only way to apply
  a change) and sample config file (decision #6 / step "in scope" bullets above); pick
  locations under `docs/` consistent with this repo's existing layout (check `docs/` first
  — only `dns-whitelist-proxy-master-reference.md` exists there today, so this is the
  first non-reference doc added; use judgment on whether a `docs/deployment/`
  subdirectory or flat files are more consistent with the project's minimalism).
- Add a small "golden" test that loads the shipped sample config file through
  `DNS.Config`'s real parser and asserts it parses successfully (and, if practical,
  matches the documented decision #5 default values) — without this, the example file can
  silently drift out of sync with whatever `DNS.Config` actually accepts as the format
  evolves during implementation.
- Run `dprint fmt` on every new/edited `.md` file.
- Update `ai-context/architecture/02-module-decisions.md` with entries for: the
  `DNS.Whitelist` file-loading rewrite and its "load once, no reload" lifetime (step 2),
  the `DNS.Pipeline` whitelist-predicate parameter (step 3), and the `DNS.Forwarder`
  configurable-upstreams generalization including the N-upstream attempt-order rule
  chosen in step 4.
- Update `ai-context/architecture/00-architecture-index.md` with a pointer to master
  reference §10 phase 8 / §12 Phase 8 if not already adequately referenced, and to this
  plan file.

## Third-party library decisions (resolved above, restated for the record)

- **Add `optparse-applicative`** (executable `build-depends` only): CLI flag parsing in
  `DNS.Config`/`app/Main.hs`. Confirmed with the user (decision #3); no further discussion
  needed.
- **Do not add** `aeson`/`yaml`/`toml`-anything: superseded by the plain `key = value`
  config format (decision #6).
- **Do not add** `fsnotify` or `hinotify`: superseded by decision #2's "restart to apply
  any change" — there is no in-process filesystem watch in this milestone at all.
- If, during implementation, any _other_ new library need surfaces, stop and raise it with
  the user before writing code that depends on it, per
  `ai-context/guidelines/HASKELL_GUIDELINES.md` ("Adding Dependencies & Language
  Extensions").

## Open questions for the implementing agent

For each item below, do not silently decide and proceed. Propose your recommended answer
to the user, briefly state the tradeoff, and get confirmation before writing any code that
depends on it — then record the resolution in "Decisions made during plan review" per the
first-action rule at the top of this document.

- The exact `key = value` config-file grammar (decision #6) is specified at the level of
  "which keys exist and that `upstream` repeats" but not byte-for-byte (e.g., is
  `key=value` without spaces also accepted? Is the file order of `upstream` lines load-
  bearing for priority — it should be, per "first line is primary"). Pin this down while
  writing `DNS.Config`'s parser tests in step 5, and record the final grammar in this
  plan's "Decisions made during plan review" section per the first-action rule at the top
  of this document.
- Whether `DNS.Forwarder`'s configurable parameters (step 4) are passed as bare function
  arguments to `forward` or bundled into a small `ForwarderConfig` record — make the call
  based on how unwieldy `forward`'s signature gets, consistent with how `Transport` and the
  ID-counter `TVar` are already separate explicit parameters rather than one giant config
  blob.
- The N-upstream attempt-order generalization in step 4 (the master reference only fully
  specifies the 2-upstream case) — decide and document the rule, e.g. "cycle through all
  configured upstreams in order, repeating from the start, for `retries + 1` total
  attempts" as the simplest generalization of the existing `[U0, U1, U0]` behavior.
- Whether `DNS.Pipeline`'s new whitelist-predicate parameter (step 3) gets a named type
  alias (e.g. `type IsAllowed = [ByteString] -> Bool`) or stays an inline function type —
  pick whichever reads more clearly at the call sites in `decide`/`handleMessage`/
  `app/Main.hs`.
- Exact filesystem location for the systemd unit file and sample config (step 8) — `docs/`
  is the obvious candidate given it already holds the master reference, but confirm there's
  no existing convention this should follow (check `ai-context/guidelines/` for any
  packaging/release guideline before inventing a new directory).
- Whether `DNS.Config`'s and `DNS.Whitelist`'s line-parsing logic (both: strip BOM, handle
  `CRLF`, skip blank/comment lines, trim) should be factored into a tiny shared helper —
  resolve during step 5 per the note there; default to duplicating the few lines unless
  the extraction is obviously small and correct (same standard the Milestone 4 plan applied
  to the TCP-framing extraction).

## Navigation

- ← Back to [Implementation Roadmap](../briefs/2026-06-12-implementation-roadmap.md)
- → Master reference sections used: §8 (whitelist matching/loading, all subsections — note
  §8.6 "hot reload" is explicitly **not** implemented per decision #2), §9.3–§9.4 (upstream
  addresses, timeout, retries — now configurable), §10 (phase 8 row and gate), §12 Phase 4
  and Phase 8 (acceptance vectors) (`docs/dns-whitelist-proxy-master-reference.md`)
- → Related plans: [Milestone 1 plan](2026-06-12-01-milestone-1-plan.md),
  [Milestone 2 plan](2026-06-17-00-milestone-2-plan.md),
  [Milestone 3 plan](2026-06-17-01-milestone-3-plan.md),
  [Milestone 4 plan](2026-06-18-00-milestone-4-plan.md)
- → Haskell patterns: `ai-context/guidelines/HASKELL_GUIDELINES.md`
- → Existing module decisions: `ai-context/architecture/02-module-decisions.md`
- → Daemonization/restart-to-apply scope: this document's "Decisions made during plan
  review" section #1–#2 — these are new ground not covered by the master reference; do not
  search the master reference for guidance on them, it has none.
- → Manual verification results (step 7) and the `docs/whitelist.txt.example` addition:
  [Milestone 5 manual verification](2026-06-20-00-milestone-5-manual-verification.md)
