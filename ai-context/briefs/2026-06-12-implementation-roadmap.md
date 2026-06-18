# Implementation Roadmap Brief

**Period**: 2026-06-12 (planning) — ongoing
**Status**: Planning

## What is this?

This brief defines the sequential implementation roadmap for the DNS whitelist proxy. It
breaks the design in `docs/dns-whitelist-proxy-master-reference.md` into milestones, each
of which is a runnable program with a small, test-covered increment of behaviour. Detailed
design/planning for each milestone happens separately (in its own plan/session files) when
work on that milestone begins; this document only fixes the **order** and the **global
scope** of each step.

## Roadmap Principles

- **Sequential, not waterfall.** Each milestone is buildable, runnable, and demonstrable on
  its own. Milestones are additive — a later milestone never requires changing the
  observable behaviour promised by an earlier one, only extending it.
- **Easy/independent → hard/dependent.** Earlier milestones rely on nothing but the wire
  format itself; later milestones layer whitelist logic, then networking to an upstream,
  then optional dynamic behaviour, then configuration.
- **Every milestone ships with unit tests for its logic** (parsing, matching, decision,
  and bookkeeping functions), independent of sockets/IO where practical.
- **No low-level detail here.** Byte layouts, algorithms, and data structures are left to
  the master reference document and to each milestone's own planning session.

## Milestones

### Milestone 1 — Scaffolding: always-NXDOMAIN listener

**Detailed plan**: [2026-06-12-01-milestone-1-plan.md](../sessions/2026-06-12-01-milestone-1-plan.md)

A minimal running program that binds to a hard-coded local port and answers **every** UDP
and TCP query with a well-formed NXDOMAIN response, regardless of content, as if no domain
ever existed. No whitelist, no upstream, no configuration yet — this milestone is purely
about scaffolding the project and proving the wire format round-trips.

Covers: 12-byte header decoding, question-section decoding (no compression/EDNS needed for
this slice), echoing the question into a self-built NXDOMAIN response, and TCP 2-byte
length-prefix framing alongside the UDP listener.

Unit tests: header field decode/encode, question echo, and NXDOMAIN byte construction,
checked against the master reference's Phase 1/2 acceptance vectors (Q1 → R1-NX).

References: master reference §1, §2 (basic name decoding), §4, §7;
RFC 1035 §4.1, §4.1.1, §4.1.2, §4.2.2; RFC 2308 §2.1 ("TYPE 3" no-SOA negative response).

### Milestone 2 — Protocol completeness: error responses and EDNS(0) pass-through

**Detailed plan**: [2026-06-17-00-milestone-2-plan.md](../sessions/2026-06-17-00-milestone-2-plan.md)

Same always-negative behaviour as Milestone 1, but now correct across the protocol's edge
cases, so the program behaves like a well-formed DNS responder even before it has any
policy to enforce.

Covers: rejecting unsupported opcodes with NOTIMP, rejecting QDCOUNT > 1 with FORMERR,
detecting an EDNS(0) OPT record in a query and echoing it in self-generated responses,
rejecting messages with more than one OPT record, and answering BADVERS for an
unsupported EDNS version. (The QDCOUNT = 0 "forward verbatim" behaviour described in the
master reference is noted here but only becomes observable once Milestone 4 adds
forwarding; until then such queries fall into the general response path.)

Unit tests: response construction for FORMERR / NOTIMP / BADVERS and for OPT-bearing vs.
OPT-less NXDOMAIN, checked against the master reference's Phase 2 and Phase 6 acceptance
vectors.

References: master reference §3.1, §3.2, §5, §11 (#6, #8, #9, #10);
RFC 3425 §3; RFC 6891 §6.1.1–§6.1.4, §6.2.3, §6.2.5, §7; RFC 9619 §4.

### Milestone 3 — Whitelist-based decision

**Detailed plan**: [2026-06-17-01-milestone-3-plan.md](../sessions/2026-06-17-01-milestone-3-plan.md)

Introduces the proxy's actual policy: a whitelist file loaded once at startup, with the
normalisation and matching rules from the master reference, and a decision step that
chooses between the "blocked" and "allowed" branches for each query.

Covers: loading and validating the whitelist file (refusing to start on any malformed
entry), normalising query names and whitelist entries the same way, exact and
suffix/subdomain matching, and wiring the decision into the existing listener so blocked
names get Milestone 1/2's NXDOMAIN and allowed names get a placeholder response (the
"forward" branch is stubbed until Milestone 4 exists).

Unit tests: whitelist file parsing and validation (good and bad inputs), name
normalisation, and exact/suffix matching, checked against the master reference's Phase 4
acceptance vectors.

References: master reference §2.5, §8, §3.5; RFC 1035 §3.1, §2.3.3, §5.2 (load-or-refuse
pattern).

### Milestone 4 — Upstream forwarding: end-to-end resolution

**Detailed plan**: [2026-06-18-00-milestone-4-plan.md](../sessions/2026-06-18-00-milestone-4-plan.md)

The proxy becomes a fully functional resolver for whitelisted names: allowed queries are
forwarded to a configured upstream resolver and the response is relayed back
byte-transparently, while blocked names continue to receive NXDOMAIN.

Covers: UDP forwarding with a timeout/retry policy across one or more upstream addresses,
TCP fallback when an upstream UDP response is truncated, a query-ID rewrite/demultiplex
table so concurrent client queries don't collide, and synthesising SERVFAIL when all
upstream attempts are exhausted.

Unit tests: the decision logic around forwarding — ID table bookkeeping, retry/fallback
sequencing, and SERVFAIL-vs-relay choice — exercised against simulated upstream behaviour
rather than real sockets, checked against the master reference's Phase 5 acceptance
criteria.

References: master reference §3.6, §9; RFC 1035 §4.2.1, §7.2, §7.3; RFC 2181 §9.

### Milestone 5 — CNAME dynamic allowlist (optional, config-gated, default off)

Adds the optional "phase 5b" behaviour: read-only inspection of relayed answers for
allowed queries to learn CNAME targets, so a direct follow-up query for an alias target of
an allowed name isn't spuriously blocked. Disabled by default; when disabled, behaviour is
byte-identical to Milestone 4.

Covers: a TTL-bounded, in-memory dynamic allowlist populated from CNAME chains in relayed
answers, chain-link validation so unrelated records can't seed the allowlist, and
extending the Milestone 3 decision to also accept unexpired dynamic entries.

Unit tests: chain-link validation, TTL/cap/floor expiry arithmetic, and dynamic-table
lookup/eviction, exercised with crafted answer sections, checked against the master
reference's §15.6 acceptance criteria.

References: master reference §8.7, §15; RFC 1034 §3.6.2, §4.3.2 (3.a); RFC 2181 §5.4.1,
§10.1; RFC 2308 §1.

### Milestone 6 — Configuration and orchestration

Ties everything together into the deployable proxy: every hard-coded value introduced in
Milestones 1–5 (listening port, whitelist path, upstream addresses, timeout/retry counts,
the dynamic-allowlist flag) becomes configurable via CLI flags and/or a config file, with
documented defaults and clean startup failure on invalid configuration.

Covers: configuration parsing and validation, default resolution, and startup
diagnostics, wired into the components built in earlier milestones without changing their
behaviour.

Unit tests: configuration parsing/validation logic, default resolution, and error
diagnostics, checked against the master reference's Phase 8 acceptance criteria.

References: master reference §10 (phase 8), §8.5, §15.3, §12 (Phase 8).

## Related Documentation

- Master reference: `docs/dns-whitelist-proxy-master-reference.md`
- Architecture / domain overview: [Domain Explanation](../architecture/01-domain-explanation.md)
