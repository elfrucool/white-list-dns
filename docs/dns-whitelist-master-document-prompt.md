# Agent 2 Prompt — DNS Whitelist Server: RFC Research & Master Reference Document

## Table of Contents

- [Your Role](#your-role)
- [Project Description](#project-description)
- [RFCs to Read](#rfcs-to-read)
- [What to Extract from Each RFC](#what-to-extract-from-each-rfc)
- [Expected Output: The Master Reference Document](#expected-output-the-master-reference-document)
- [Output Rules](#output-rules)
- [Constraints](#constraints)
- [Deliverable](#deliverable)

---

## Your Role

You are a technical research agent. Your sole task in this session is to read a specific set of
IETF RFCs, extract the information needed to implement a DNS whitelist proxy server, and produce
a single self-contained **Master Reference Document** that will drive all subsequent
implementation sessions (Agents 3…n).

Those agents will be cold — they will have no memory of this session. They **may** have access to
the RFC texts, but fetching and reading RFCs is expensive in tokens and time. The master document
you produce is therefore the **primary source of truth**: downstream agents must be able to
implement the entire server using only your document, consulting a specific RFC section only as a
last resort when they need to verify a detail you flagged as uncertain. Everything else must be in
your output.

---

## Project Description

The goal is to implement a **whitelist DNS proxy server** that runs locally on Linux. Its
behavior:

- Listens for DNS queries (UDP, with TCP fallback) on a configurable local port.
- Checks the queried hostname against a configurable whitelist.
- If the name **matches the whitelist**: forwards the query to an upstream resolver (e.g.
  `8.8.8.8:53`) and relays the response verbatim to the client.
- If the name **does not match**: returns a well-formed `NXDOMAIN` negative response as if the
  domain does not exist.

**Implementation language and technology stack are not yet decided** and are out of scope for
this session. Your document must be language-agnostic. Do not reference any specific language,
runtime, library, or framework. No DNS libraries or protocol helpers of any kind will be used —
wire protocol handling will be implemented from scratch — but the document must not assume which
language will do that work.

This is a deliberate learning/control project. The master document you produce will be the input
to a separate tech-stack selection session before any code is written.

---

## RFCs to Read

Read each of the following RFCs in full, in the order listed. The order matters — later documents
build on earlier ones.

| # | RFC      | Title                                              | URL                                    |
| - | -------- | -------------------------------------------------- | -------------------------------------- |
| 1 | RFC 1034 | Domain Names — Concepts and Facilities             | https://www.rfc-editor.org/rfc/rfc1034 |
| 2 | RFC 1035 | Domain Names — Implementation and Specification    | https://www.rfc-editor.org/rfc/rfc1035 |
| 3 | RFC 2181 | Clarifications to the DNS Specification            | https://www.rfc-editor.org/rfc/rfc2181 |
| 4 | RFC 2308 | Negative Caching of DNS Queries (DNS NCACHE)       | https://www.rfc-editor.org/rfc/rfc2308 |
| 5 | RFC 6891 | Extension Mechanisms for DNS (EDNS(0))             | https://www.rfc-editor.org/rfc/rfc6891 |
| 6 | RFC 3597 | Handling of Unknown DNS Resource Record (RR) Types | https://www.rfc-editor.org/rfc/rfc3597 |
| 7 | RFC 3425 | Obsoleting IQUERY                                  | https://www.rfc-editor.org/rfc/rfc3425 |
| 8 | RFC 9619 | In the DNS, QDCOUNT Is (Usually) One               | https://www.rfc-editor.org/rfc/rfc9619 |

If any URL is unreachable, fall back to `https://datatracker.ietf.org/doc/html/rfcXXXX`.

---

## What to Extract from Each RFC

For each RFC, extract and record:

1. **Normative rules** relevant to this project (MUST / MUST NOT / SHOULD). Quote the rule
   exactly and cite the section number.
2. **Wire format definitions**: every field name, bit width, encoding, and allowed values needed
   to parse a DNS query or construct a DNS response.
3. **Behavioral rules** specific to a forwarding proxy: what the proxy itself must do vs. what it
   can leave to the upstream resolver.
4. **Error handling**: what to return and how to construct the response when blocking a name
   (NXDOMAIN) or receiving a malformed query.
5. **Ambiguities or conflicts** between RFCs and the resolution you choose to adopt, with
   justification.
6. **Sections explicitly out of scope** for this project (zone transfer, DNSSEC signing, dynamic
   update, authoritative serving, etc.) — name them so downstream agents do not waste time on
   them.

---

## Expected Output: The Master Reference Document

Produce a single Markdown document. It must be entirely self-contained and language-agnostic.
Structure it exactly as follows.

---

### Document Structure

#### 0. Project Summary

One paragraph restating the project goal and scope. State explicitly that the implementation
language and tech stack are undecided and will be chosen in a later session. List the 8 RFCs
covered with their IETF status (Internet Standard / Proposed Standard / Best Current Practice).
State which topics are explicitly out of scope.

#### 1. DNS Message Wire Format (RFC 1034 + RFC 1035)

A complete field-by-field breakdown of the DNS message wire format:

- **Header section**: all 12 bytes, every field, every bit flag, allowed values, and the RFC
  section that defines each.
- **Question section**: QNAME encoding (label format, length-octet prefix, null terminator,
  compression pointer rules), QTYPE, QCLASS.
- **Answer / Authority / Additional sections**: generic RR wire format (NAME, TYPE, CLASS, TTL,
  RDLENGTH, RDATA).

For each field, state: name, byte offset or bit position within the section, width in bits or
bytes, allowed values, and the RFC §section reference.

Include an ASCII byte-layout diagram of the 12-byte header.

Do not reference any language type system. Describe fields in terms of unsigned integers, signed
integers, bit fields, and byte arrays only.

#### 2. Name Encoding and Compression (RFC 1035 §3.1, §4.1.4)

- How to parse a wire-format domain name: labels, length octets, null terminator.
- Compression pointer detection: top two bits = `11`, offset field, pointer loop guard
  (max-pointer-depth or visited-offsets set).
- How to encode a domain name for a response you construct (when not compressing).
- Normalisation required before whitelist matching: lowercase, strip trailing dot.
- Expressed as an algorithm, not code. Use pseudocode only if it aids clarity.

#### 3. Query Handling — The Forwarding Path (RFC 1034 + RFC 1035 + RFC 2181 + RFC 3425 + RFC 9619)

- Opcode gate: only QUERY (opcode=0) must be handled; all others must be rejected (RFC 3425).
  Specify the correct RCODE for an unsupported opcode.
- QDCOUNT invariant (RFC 9619): the proxy may assert QDCOUNT=1 and drop or refuse queries that
  violate it. State the recommended behavior.
- How to extract the queried name and QTYPE from the question section.
- Whitelist decision point: where in the processing pipeline the name is checked.
- Forwarding path: relay the raw query bytes to the upstream resolver and relay the raw response
  bytes back to the client, with the minimum necessary field rewrites.
- Fields the proxy MUST rewrite (e.g. query ID mapping if rewriting IDs).
- Fields the proxy MUST NOT modify (pass-through verbatim).

#### 4. NXDOMAIN Response Construction (RFC 1035 + RFC 2308)

Complete, byte-level specification for building a syntactically valid NXDOMAIN response for a
blocked name:

- Header field values: QR=1, OPCODE=0, AA=0, TC=0, RD=copy from query, RA=0, Z=0, RCODE=3.
  ANCOUNT=0, ARCOUNT=0.
- Question section: echo the question section from the incoming query verbatim.
- Answer section: empty.
- Authority section: RFC 2308 §3 — document whether a SOA record in the authority section is
  required, recommended, or optional for a non-authoritative proxy, and if recommended, specify
  the minimal synthetic SOA field values.
- Additional section: empty (or minimal OPT echo if EDNS is present — see §5).
- Describe the byte construction sequence as an ordered list of write operations (field name,
  value, width) suitable for any language that can write to a byte buffer.

#### 5. EDNS(0) Handling (RFC 6891)

- How to detect the OPT pseudo-RR in the additional section (TYPE=41).
- Proxy behavior: what to do with the client's OPT record when forwarding (pass through, strip,
  or rewrite — state the correct behavior with RFC citation).
- What to include in the OPT record of a self-generated response (NXDOMAIN case).
- Payload size negotiation: what size to advertise and why.
- EDNS version handling: if VERSION > 0 in the query, what to return (BADVERS / extended RCODE
  16) and how to construct that response.
- Flag: mark any sub-point where you are uncertain and recommend the implementation agent
  re-read RFC 6891 §6 or §7 before coding.

#### 6. Unknown RR Types (RFC 3597)

- Core rule: a proxy MUST pass through RR types it does not recognise, unmodified.
- Implication: the forwarding path requires no RR-type dispatch table.
- Exception: the proxy's own self-generated responses (NXDOMAIN) contain no RDATA, so unknown
  types are irrelevant there.

#### 7. TCP Fallback (RFC 1035 §4.2.2)

- When TC=1 in a UDP response from the upstream, the client retries over TCP.
- The proxy must listen on TCP on the same port as UDP.
- TCP framing: every DNS message is prefixed with a 2-byte big-endian unsigned integer giving
  the message length (not including the 2-byte prefix itself).
- Describe the read sequence (read 2-byte length, then read exactly that many bytes) and the
  write sequence (write 2-byte length, then write message bytes) as ordered steps.
- Note: the proxy must apply TCP framing on both the client-facing and upstream-facing TCP
  connections.

#### 8. Whitelist Matching Logic (implementation-defined)

This section is not derived from RFCs. It defines the matching semantics that downstream agents
must implement.

- **Matching modes** to support (in order of complexity — implement in this order):
  1. Exact match: `example.com` matches only `example.com`.
  2. Suffix/subdomain match: `example.com` in the whitelist also allows `*.example.com`.
  3. (Optional, phase 2) Wildcard patterns.
- **Normalisation before comparison**: lowercase the queried name; strip any trailing dot.
- **Configuration format**: plain UTF-8 text file, one entry per line, `#` introduces a comment,
  blank lines ignored. Each entry is a hostname (exact) or a hostname prefixed with `.` to denote
  suffix match (e.g. `.example.com` matches `foo.example.com` and `bar.example.com` but not
  `example.com` itself).
- **Data structure**: describe the abstract data structure (e.g. hash set for exact entries, trie
  or sorted prefix list for suffix entries) without naming any language-specific type.
- **Startup loading**: read the file at startup; fail loudly if the file is missing or
  unparseable.
- **Hot reload**: out of scope for phase 1; note it as a future extension point.

#### 9. Upstream Resolver Communication

- Protocol: send the query over UDP; if the upstream response has TC=1, retry the same query
  over TCP.
- Query ID handling: two strategies — (a) relay the original ID unchanged (simpler, acceptable
  for a single-client local proxy), or (b) rewrite to a fresh random ID on forward and restore
  the original on the reply (required for concurrent multi-client use). Document both; recommend
  (b) for correctness.
- Timeout and retry: recommended values (2 s timeout, up to 2 retries) with rationale.
- Upstream address: configurable IP and port (default `8.8.8.8:53`); support at least two
  upstream addresses for fallback.
- Describe the communication sequence as numbered steps (send, wait, receive, check TC, retry if
  needed) without language specifics.

#### 10. Component Map and Implementation Phases

List the discrete logical components and their suggested build order. Use generic component names
(module, handler, parser, builder, loader, listener) — not class names, package names, or any
language-specific term.

| Phase | Component             | Responsibility                                                  | Depends on (doc §) |
| ----- | --------------------- | --------------------------------------------------------------- | ------------------ |
| 1     | Message parser        | Parse raw bytes into structured DNS message (header + question) | §1, §2             |
| 2     | NXDOMAIN builder      | Construct a valid NXDOMAIN response byte sequence               | §4                 |
| 3     | UDP listener          | Accept UDP datagrams, dispatch to pipeline                      | §3                 |
| 4     | Whitelist loader      | Load and query the whitelist file                               | §8                 |
| 5     | Upstream forwarder    | Send query upstream, receive response (UDP + TCP fallback)      | §9, §3             |
| 6     | EDNS(0) handler       | Detect and handle OPT records in both directions                | §5                 |
| 7     | TCP listener          | Accept TCP connections, apply length-prefix framing             | §7                 |
| 8     | Orchestrator + config | Wire all components; parse config file or CLI flags             | all                |

For each phase, state the minimum viable behavior needed before the next phase can begin.

#### 11. RFC Ambiguities and Resolutions

A table of every conflict, gap, or underspecification found across the 8 RFCs that affects this
project, with the resolution adopted.

| #                          | Issue | RFCs involved | Resolution chosen | Rationale |
| -------------------------- | ----- | ------------- | ----------------- | --------- |
| (populate during research) |       |               |                   |           |

There must be at least one entry per RFC where an ambiguity or scoping decision was made. If a
document is unambiguous in all relevant areas, state that explicitly.

#### 12. Acceptance Criteria per Phase

For each phase in §10, define a minimal set of test cases that confirm correct behavior, expressed
as input → expected output pairs. No code. No testing framework. Just the observable contract.

Example format:

> **Phase 1 — Message parser**
>
> - Input: the 29-byte hex sequence `...` (a valid A query for `example.com`). Expected: header
>   fields parsed as QR=0, OPCODE=0, QDCOUNT=1; question QNAME=`example.com`, QTYPE=1, QCLASS=1.
> - Input: a 12-byte message with QDCOUNT=0. Expected: parser rejects as malformed.

Provide at least 3 test cases per phase.

#### 13. RFC Quick-Reference Index

A reverse index: for each RFC section cited anywhere in this document, list it with a one-line
description and the document sections (§1–§12 above) where it is used. This is the lookup table
downstream agents use to find the right RFC section if they need to verify a detail.

Format:

| RFC      | Section | One-line description  | Used in doc § |
| -------- | ------- | --------------------- | ------------- |
| RFC 1035 | §4.1.1  | Header section format | §1, §3, §4    |
| …        |         |                       |               |

#### 14. Glossary

Every DNS term used in this document, defined in plain language, with the RFC section that
formally defines it.

---

## Output Rules

- The document must be **entirely self-contained and language-agnostic**. A downstream agent
  reading only this document must have everything needed to implement each phase without choosing
  a language yet.
- Every normative statement must carry a citation in the form `(RFC XXXX §Y.Z)`.
- Do not use any language-specific syntax, type names, or API names anywhere in the document.
  Pseudocode, if used, must be generic (assignment, conditionals, loops, byte reads/writes).
- Do not summarise the RFCs generically. Extract only what is relevant to this specific project.
- Explicitly name and exclude all out-of-scope topics (zone transfer, DNSSEC, dynamic update,
  recursive resolution, authoritative serving). Future agents must not explore those paths.
- Flag sections where your extraction is uncertain with a callout block:
  > ⚠️ **Verify**: [description of what to check and which RFC §section to read].
- Completeness over brevity. This document is the primary source of truth for all downstream
  sessions; it must make RFC lookups the exception, not the rule.

---

## Constraints

- Do not write any implementation code in this session. The output is the reference document
  only.
- Do not skip any of the 8 RFCs.
- Read each RFC from the URL provided, not from training memory — normative language must be
  quoted accurately.
- Do not reference any implementation language, library, or runtime anywhere in the document.

---

## Deliverable

A single Markdown document titled **"DNS Whitelist Proxy — Master Reference Document"**,
following the structure above exactly. This is your only output for this session.
