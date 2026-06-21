# DNS Whitelist Proxy — Master Reference Document

> **Provenance note.** This document was produced by reading the eight RFCs listed in §0 from
> their canonical rfc-editor.org texts. Normative rules are restated faithfully, preserving the
> exact RFC 2119 keywords (MUST / MUST NOT / SHOULD / MAY) and citing the defining section in the
> form `(RFC XXXX §Y.Z)`, rather than reproduced as long verbatim extracts. Where a rule's exact
> wording matters to an implementation decision, the citation gives the precise section to
> consult. Points of residual uncertainty carry a ⚠️ **Verify** callout.

---

## Table of Contents

- [0. Project Summary](#0-project-summary)
- [1. DNS Message Wire Format](#1-dns-message-wire-format-rfc-1034--rfc-1035)
  - [1.1 Header section](#11-header-section--12-bytes-rfc-1035-411)
  - [1.2 Question section](#12-question-section-rfc-1035-412)
  - [1.3 Answer / Authority / Additional sections](#13-answer--authority--additional-sections--generic-rr-format-rfc-1035-413)
- [2. Name Encoding and Compression](#2-name-encoding-and-compression-rfc-1035-31-414)
  - [2.1 Wire-format names](#21-wire-format-names-rfc-1035-31)
  - [2.2 Compression pointers](#22-compression-pointers-rfc-1035-414)
  - [2.3 Parsing algorithm](#23-parsing-algorithm-normative-for-this-project)
  - [2.4 Encoding a name (uncompressed)](#24-encoding-a-name-uncompressed)
  - [2.5 Normalisation before whitelist matching](#25-normalisation-before-whitelist-matching)
- [3. Query Handling — The Forwarding Path](#3-query-handling--the-forwarding-path-rfc-1034--rfc-1035--rfc-2181--rfc-3425--rfc-9619)
  - [3.1 Opcode gate](#31-opcode-gate-rfc-3425)
  - [3.2 QDCOUNT invariant](#32-qdcount-invariant-rfc-9619)
  - [3.3 QDCOUNT = 0](#33-qdcount--0-rfc-9619)
  - [3.4 Extracting the question](#34-extracting-the-question)
  - [3.5 Whitelist decision point](#35-whitelist-decision-point)
  - [3.6 Forwarding path](#36-forwarding-path-what-is-rewritten-and-what-is-not)
- [4. NXDOMAIN Response Construction](#4-nxdomain-response-construction-rfc-1035--rfc-2308)
  - [4.1 Header field values](#41-header-field-values)
  - [4.2 Question section](#42-question-section)
  - [4.3 Authority section: the SOA question](#43-authority-section-the-soa-question)
  - [4.4 Byte construction sequence](#44-byte-construction-sequence)
  - [4.5 Compatibility note on AA](#45-compatibility-note-on-aa)
- [5. EDNS(0) Handling](#50-edns0-handling-rfc-6891)
  - [5.1 Detecting the OPT pseudo-RR](#51-detecting-the-opt-pseudo-rr)
  - [5.2 Proxy behavior when forwarding](#52-proxy-behavior-when-forwarding)
  - [5.3 Payload size handling](#53-payload-size-handling)
  - [5.4 OPT in self-generated responses](#54-opt-in-self-generated-responses-nxdomain-formerr-notimp-badvers)
  - [5.5 EDNS VERSION > 0 → BADVERS](#55-edns-version--0--badvers)
  - [5.6 OPT processing errors](#56-opt-processing-errors)
- [6. Unknown RR Types](#6-unknown-rr-types-rfc-3597)
- [7. TCP Fallback](#7-tcp-fallback-rfc-1035-422)
  - [7.1 Framing](#71-framing)
  - [7.2 Connection management](#72-connection-management-rfc-1035-422-recommendations)
- [8. Whitelist Matching Logic](#8-whitelist-matching-logic-implementation-defined)
  - [8.1 Matching modes](#81-matching-modes-implement-in-this-order)
  - [8.2 Normalisation before comparison](#82-normalisation-before-comparison)
  - [8.3 Configuration file format](#83-configuration-file-format)
  - [8.4 Abstract data structure](#84-abstract-data-structure)
  - [8.5 Startup loading](#85-startup-loading)
  - [8.6 Hot reload](#86-hot-reload)
  - [8.7 Dynamic entries (CNAME targets)](#87-dynamic-entries-cname-targets--configuration-gated)
- [9. Upstream Resolver Communication](#9-upstream-resolver-communication)
  - [9.1 Protocol sequence](#91-protocol-sequence)
  - [9.2 Query ID handling](#92-query-id-handling--two-strategies)
  - [9.3 Timeout and retry](#93-timeout-and-retry)
  - [9.4 Upstream addresses](#94-upstream-addresses)
- [10. Component Map and Implementation Phases](#10-component-map-and-implementation-phases)
- [11. RFC Ambiguities and Resolutions](#11-rfc-ambiguities-and-resolutions)
- [12. Acceptance Criteria per Phase](#12-acceptance-criteria-per-phase)
- [13. RFC Quick-Reference Index](#13-rfc-quick-reference-index)
- [14. Glossary](#14-glossary)
- [15. CNAME Targets of Allowed Names — Dynamic Allowlisting](#15-cname-targets-of-allowed-names--dynamic-allowlisting-phase-5b)
  - [15.1 The scenario](#151-the-scenario)
  - [15.2 When the problem actually bites](#152-when-the-problem-actually-bites-important-scoping-fact)
  - [15.3 Configuration gate](#153-configuration-gate-default-disabled)
  - [15.4 Mechanism (when enabled)](#154-mechanism-when-enabled)
  - [15.5 Costs, risks, and open edges](#155-costs-risks-and-open-edges-why-this-is-not-small)
  - [15.6 Acceptance criteria (phase 5b)](#156-acceptance-criteria-phase-5b)
  - [15.7 Index and glossary additions](#157-index-and-glossary-additions)

---

## 0. Project Summary

This project implements a **whitelist DNS proxy server** that runs locally on the user's
machine. It listens
for DNS queries on a configurable local port over UDP, with TCP on the same port for fallback. For
each query it extracts the queried name and checks it against a configurable whitelist. If the
name matches, the proxy forwards the raw query to a configurable upstream resolver (default
`8.8.8.8:53`) and relays the raw response back to the client. If the name does not match, the
proxy synthesizes a well-formed negative response with RCODE 3 (NXDOMAIN, "Name Error"), as if the
domain did not exist. All wire-protocol handling is implemented from scratch; no DNS libraries or
protocol helpers are used. **The implementation language and technology stack are deliberately
undecided** and will be chosen in a later session, **and so is the target operating system**:
nothing in this document assumes a particular OS. Everything is expressed in terms of
unsigned/signed integers, bit fields, byte arrays, ordered byte read/write operations, and
generic OS capabilities only (the ability to bind UDP and TCP sockets on a configurable port,
read a local text file, and obtain wall-clock time for §15 expiry). The DNS protocol itself is
transport-defined and OS-neutral (RFC 1035 §4.2), so no section of this document is
OS-conditional; OS choice affects only the eventual build, packaging, and socket-API surface,
which belong to the tech-stack session.

### RFCs covered

| # | RFC      | Title                                              | IETF status                |
| - | -------- | -------------------------------------------------- | -------------------------- |
| 1 | RFC 1034 | Domain Names — Concepts and Facilities             | Internet Standard (STD 13) |
| 2 | RFC 1035 | Domain Names — Implementation and Specification    | Internet Standard (STD 13) |
| 3 | RFC 2181 | Clarifications to the DNS Specification            | Proposed Standard          |
| 4 | RFC 2308 | Negative Caching of DNS Queries (DNS NCACHE)       | Proposed Standard          |
| 5 | RFC 6891 | Extension Mechanisms for DNS (EDNS(0))             | Internet Standard (STD 75) |
| 6 | RFC 3597 | Handling of Unknown DNS Resource Record (RR) Types | Proposed Standard          |
| 7 | RFC 3425 | Obsoleting IQUERY                                  | Proposed Standard          |
| 8 | RFC 9619 | In the DNS, QDCOUNT Is (Usually) One               | Proposed Standard          |

### Explicitly out of scope — downstream agents MUST NOT explore these paths

- **Zone transfer** (AXFR/IXFR; RFC 1034 §4.3.5, RFC 1035 §6.3) — the proxy holds no zones.
  QTYPE 252 (AXFR) arriving in a question is treated like any other QTYPE: whitelist-check the
  name, then forward or block. (An upstream public resolver will refuse it anyway.)
- **DNSSEC** (signing, validation, DO-bit semantics beyond bit pass-through; RFC 2535/4033–4035
  lineage). The proxy relays DNSSEC material opaquely inside forwarded responses and never
  validates or generates signatures.
- **Dynamic update** (opcode 5, RFC 2136) — rejected at the opcode gate (§3.1).
- **Recursive resolution** (iterative resolution against the authority tree, SLIST/SBELT
  machinery of RFC 1034 §5 / RFC 1035 §7) — the proxy delegates all resolution to the upstream.
- **Authoritative serving** (zones, master files, SOA maintenance; RFC 1035 §5, §6) — the proxy
  is authoritative for nothing, which drives the §4 design.
- **Caching** (positive caching per RFC 1034 §5 / RFC 1035 §7.4, negative caching per RFC 2308
  §5–§6 _as performed by a cache_). Phase 1 caches nothing; RFC 2308 is used only to construct
  responses that downstream resolvers can interpret correctly.
- **Inverse queries** (opcode 1) — obsolete (RFC 3425); rejected at the opcode gate.
- **Internationalized domain names (IDNA)** — the whitelist operates on the wire-format
  (A-label / raw octet) form of names; no Unicode processing.

---

## 1. DNS Message Wire Format (RFC 1034 + RFC 1035)

All communication is carried in a single **message** format with five sections in this order:
Header, Question, Answer, Authority, Additional (RFC 1035 §4.1). The header is always present;
the four count fields in it state how many entries each later section holds. All multi-octet
numeric fields are transmitted **big-endian** (most significant octet first), and within a
diagram bit 0 is the most significant bit (RFC 1035 §2.3.2).

Size limits (RFC 1035 §2.3.4):

- labels: 63 octets or less
- names: 255 octets or less (total of all label octets and label-length octets)
- TTL: positive values of a signed 32-bit number as originally written; **clarified by RFC 2181
  §8** to be an unsigned value in the range 0 to 2³¹−1, carried in the low 31 bits with the most
  significant bit zero; receivers should treat a TTL with the MSB set as if the entire value were
  zero (RFC 2181 §8)
- UDP messages: 512 octets or less, unless extended by EDNS(0) (RFC 1035 §2.3.4, §4.2.1;
  RFC 6891 §4.3)

### 1.1 Header section — 12 bytes (RFC 1035 §4.1.1)

```
                                1  1  1  1  1  1
  0  1  2  3  4  5  6  7  8  9  0  1  2  3  4  5
+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+
|                      ID                       |   bytes 0–1
+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+
|QR|   Opcode  |AA|TC|RD|RA|   Z    |   RCODE   |   bytes 2–3
+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+
|                    QDCOUNT                    |   bytes 4–5
+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+
|                    ANCOUNT                    |   bytes 6–7
+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+
|                    NSCOUNT                    |   bytes 8–9
+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+
|                    ARCOUNT                    |   bytes 10–11
+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+--+
```

| Field   | Position                     | Width             | Meaning / allowed values                                                                                                                                                                                                                                                                                         | Defined in                   |
| ------- | ---------------------------- | ----------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------- |
| ID      | bytes 0–1                    | 16 bits, unsigned | Identifier assigned by the query originator; copied into the corresponding reply so the requester can match replies to outstanding queries                                                                                                                                                                       | RFC 1035 §4.1.1              |
| QR      | byte 2, bit 0 (mask 0x80)    | 1 bit             | 0 = query, 1 = response                                                                                                                                                                                                                                                                                          | RFC 1035 §4.1.1              |
| OPCODE  | byte 2, bits 1–4 (mask 0x78) | 4 bits            | 0 = standard query (QUERY); 1 = inverse query (IQUERY) — **obsolete per RFC 3425 §3**; 2 = server status (STATUS); 3–15 reserved. Set by the query originator and copied into the response                                                                                                                       | RFC 1035 §4.1.1; RFC 3425 §3 |
| AA      | byte 2, bit 5 (mask 0x04)    | 1 bit             | Authoritative Answer — valid in responses; the responder is an authority for the domain name in the question section                                                                                                                                                                                             | RFC 1035 §4.1.1              |
| TC      | byte 2, bit 6 (mask 0x02)    | 1 bit             | TrunCation — the message was truncated because it exceeded the channel's permitted length. RFC 2181 §9 narrows this: set TC only when a _required_ RRSet could not be included in its entirety; a client receiving TC=1 should ignore that response and re-query via a mechanism permitting larger replies (TCP) | RFC 1035 §4.1.1; RFC 2181 §9 |
| RD      | byte 2, bit 7 (mask 0x01)    | 1 bit             | Recursion Desired — may be set in a query and is copied into the response; directs the server to pursue the query recursively (optional service)                                                                                                                                                                 | RFC 1035 §4.1.1              |
| RA      | byte 3, bit 0 (mask 0x80)    | 1 bit             | Recursion Available — set or cleared by the responder; signals whether recursive service is available                                                                                                                                                                                                            | RFC 1035 §4.1.1              |
| Z       | byte 3, bits 1–3 (mask 0x70) | 3 bits            | Reserved; must be zero in all queries and responses                                                                                                                                                                                                                                                              | RFC 1035 §4.1.1              |
| RCODE   | byte 3, bits 4–7 (mask 0x0F) | 4 bits            | Response code, set in responses (values below)                                                                                                                                                                                                                                                                   | RFC 1035 §4.1.1              |
| QDCOUNT | bytes 4–5                    | 16 bits, unsigned | Number of entries in the question section. **For OPCODE = 0 the value MUST NOT exceed 1** (RFC 9619 §4)                                                                                                                                                                                                          | RFC 1035 §4.1.1; RFC 9619 §4 |
| ANCOUNT | bytes 6–7                    | 16 bits, unsigned | Number of RRs in the answer section                                                                                                                                                                                                                                                                              | RFC 1035 §4.1.1              |
| NSCOUNT | bytes 8–9                    | 16 bits, unsigned | Number of name-server RRs in the authority section                                                                                                                                                                                                                                                               | RFC 1035 §4.1.1              |
| ARCOUNT | bytes 10–11                  | 16 bits, unsigned | Number of RRs in the additional section (this is where an EDNS OPT pseudo-RR lives — §5)                                                                                                                                                                                                                         | RFC 1035 §4.1.1              |

RCODE values (RFC 1035 §4.1.1; extended-RCODE mechanism in RFC 6891 §6.1.3):

| Value | Name                    | Meaning for this project                                                                                                                                                                                                                                         |
| ----- | ----------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 0     | NOERROR                 | No error condition                                                                                                                                                                                                                                               |
| 1     | FORMERR                 | Format error — the server could not interpret the query. Returned by the proxy for malformed queries, for OPCODE=0 with QDCOUNT>1 (RFC 9619 §4), for a message containing more than one OPT RR (RFC 6891 §6.1.1), and for a badly formatted OPT RR (RFC 6891 §7) |
| 2     | SERVFAIL                | Server failure — used by the proxy when the upstream is unreachable/times out (§9)                                                                                                                                                                               |
| 3     | NXDOMAIN ("Name Error") | The domain name referenced in the query does not exist; RFC 1035 §4.1.1 describes it as meaningful from an authoritative server, and RFC 2308 §1 names this RCODE "NXDOMAIN". This is the blocking response (§4; see ambiguity #5 in §11)                        |
| 4     | NOTIMP                  | Not Implemented — the server does not support the requested kind of query. Returned by the proxy for any OPCODE other than 0 (RFC 3425 §3)                                                                                                                       |
| 5     | REFUSED                 | The server refuses to perform the operation for policy reasons. A legitimate alternative blocking signal, but NOT the behavior chosen for this project (§4, §11 #5)                                                                                              |
| 6–15  | —                       | Reserved (RFC 1035); later RFCs assign some — out of scope here                                                                                                                                                                                                  |
| 16    | BADVERS                 | Extended RCODE (12-bit) signaled via the OPT record's EXTENDED-RCODE field; returned when the query's EDNS VERSION is higher than implemented (RFC 6891 §6.1.3; §5.5 below)                                                                                      |

### 1.2 Question section (RFC 1035 §4.1.2)

The question section contains QDCOUNT entries, each laid out as:

| Field  | Width                                     | Meaning                                                                                                                                                                                                                                                                            | Defined in              |
| ------ | ----------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------- |
| QNAME  | variable, odd lengths allowed, no padding | The queried domain name as a sequence of labels, each a length octet followed by that many octets, terminated by a zero-length octet for the root (full encoding rules in §2)                                                                                                      | RFC 1035 §4.1.2, §3.1   |
| QTYPE  | 16 bits, unsigned                         | Type of the query; superset of TYPE codes. Common TYPEs: A=1, NS=2, CNAME=5, SOA=6, PTR=12, MX=15, TXT=16 (RFC 1035 §3.2.2); QTYPE-only codes: AXFR=252, MAILB=253, MAILA=254, *=255 (RFC 1035 §3.2.3); OPT=41 is a pseudo-RR TYPE that never appears as a QTYPE (RFC 6891 §6.1.1) | RFC 1035 §3.2.2, §3.2.3 |
| QCLASS | 16 bits, unsigned                         | Class of the query; superset of CLASS codes: IN=1, CH=3, HS=4 (RFC 1035 §3.2.4), *=255 (RFC 1035 §3.2.5). The proxy only meaningfully serves IN, but the whitelist decision is class-independent                                                                                   | RFC 1035 §3.2.4, §3.2.5 |

### 1.3 Answer / Authority / Additional sections — generic RR format (RFC 1035 §4.1.3)

All three sections share one format: a concatenated list of resource records, each:

| Field    | Offset within RR | Width             | Meaning                                                                                                                                                                                                                 | Defined in                                    |
| -------- | ---------------- | ----------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------- |
| NAME     | 0                | variable          | Owner name; same encoding as QNAME, and in messages received it may use compression pointers (§2.2)                                                                                                                     | RFC 1035 §4.1.3, §4.1.4                       |
| TYPE     | after NAME       | 16 bits, unsigned | RR type code; selects the meaning of RDATA                                                                                                                                                                              | RFC 1035 §4.1.3                               |
| CLASS    | +2               | 16 bits, unsigned | Class of the RDATA. Exception: in an OPT pseudo-RR this field carries the requestor's UDP payload size instead (RFC 6891 §6.1.2)                                                                                        | RFC 1035 §4.1.3; RFC 6891 §6.1.2              |
| TTL      | +4               | 32 bits           | Cache lifetime in seconds; unsigned 0..2³¹−1 per RFC 2181 §8; zero means use only for the transaction in progress. Exception: in an OPT pseudo-RR this field carries extended RCODE + version + flags (RFC 6891 §6.1.3) | RFC 1035 §4.1.3; RFC 2181 §8; RFC 6891 §6.1.3 |
| RDLENGTH | +8               | 16 bits, unsigned | Length in octets of RDATA                                                                                                                                                                                               | RFC 1035 §4.1.3                               |
| RDATA    | +10              | RDLENGTH octets   | Type- and class-dependent payload; when a compressed domain name appears inside RDATA, RDLENGTH counts the compressed length (RFC 1035 §4.1.4)                                                                          | RFC 1035 §4.1.3, §4.1.4                       |

The proxy never interprets RDATA of relayed records (§6). It needs the generic RR frame only to
_skip over_ records correctly — e.g., to locate an OPT record in the additional section of a
client query (§5.1).

---

## 2. Name Encoding and Compression (RFC 1035 §3.1, §4.1.4)

### 2.1 Wire-format names (RFC 1035 §3.1)

A domain name on the wire is a sequence of **labels**. Each label is one length octet followed by
that many data octets. Every name ends with the root's null label, so a zero length octet
terminates the name. The high-order two bits of every _length_ octet must be `00`, leaving six
bits that bound a label at 63 octets (RFC 1035 §3.1). The total of all label octets plus
label-length octets is at most 255 (RFC 1035 §3.1; restated by RFC 2181 §11: label length 1–63,
full name ≤ 255 including separators, the zero-length name being the root).

Labels may contain **any** 8-bit octet values; the preferred letter–digit–hyphen syntax of
RFC 1035 §2.3.1 is a recommendation for _choosing_ names, not a wire-format constraint, and
RFC 2181 §11 states that DNS protocol implementations must not restrict which binary labels they
will carry. **Consequence for the proxy: the name parser must accept arbitrary octets in labels,
including dots, spaces, and non-ASCII bytes, and the whitelist matcher must not assume printable
ASCII.**

Comparisons are case-insensitive for ASCII letters only: servers and resolvers must compare
labels case-insensitively assuming ASCII (A=a), and non-alphabetic codes must match exactly
(RFC 1035 §3.1; RFC 1034 §3.1).

### 2.2 Compression pointers (RFC 1035 §4.1.4)

To avoid repeating names, a message may replace an entire name, or the trailing labels of a name,
with a **pointer**: a two-octet sequence whose first two bits are `11`; the remaining 14 bits are
an unsigned OFFSET counted from the start of the message (offset 0 = first octet of the header ID
field). The bit patterns `10` and `01` in the top two bits of a label octet are reserved
(RFC 1035 §4.1.4); RFC 6891 §5 deprecates the `01` extended-label scheme and says implementations
MUST NOT generate or pass Binary Labels — the proxy should treat `10` and `01` as malformed.

So a wire-format name is one of (RFC 1035 §4.1.4):

1. a sequence of labels ending in a zero octet,
2. a pointer, or
3. a sequence of labels ending with a pointer.

All programs are required to understand arriving messages containing pointers, even though
generating pointers is optional (RFC 1035 §4.1.4). The proxy must therefore _parse_ compression
(the upstream and clients may use it) but never needs to _emit_ it: every name the proxy itself
writes is the echoed question, copied verbatim, plus the root name of an OPT record.

### 2.3 Parsing algorithm (normative for this project)

Inputs: `msg` (the whole message as a byte array), `pos` (offset of the first octet of the name).
Outputs: the name as an ordered list of label byte-strings, and `next` (offset of the first octet
after the name _in its original location_ — pointers must not advance this).

```
labels       := empty list
next         := undefined
jumped       := false
visited      := empty set of offsets        # loop guard
total_len    := 0                           # accumulated name length check
loop:
    if pos is in visited: FAIL (pointer loop)
    add pos to visited                      # also bounds iterations to message size
    if pos >= length(msg): FAIL (truncated name)
    len := msg[pos]
    if (len AND 0xC0) == 0xC0:              # compression pointer
        if pos+1 >= length(msg): FAIL (truncated pointer)
        if not jumped: next := pos + 2
        target := ((len AND 0x3F) << 8) OR msg[pos+1]
        # optional stricter guard (see note): require target < pos
        pos := target
        jumped := true
        continue loop
    if (len AND 0xC0) != 0x00: FAIL (reserved label type 0b10/0b01; RFC 1035 §4.1.4, RFC 6891 §5)
    if len == 0:                            # root: end of name
        if not jumped: next := pos + 1
        return (labels, next)
    if pos + 1 + len > length(msg): FAIL (label runs past end of message)
    total_len := total_len + 1 + len
    if total_len + 1 > 255: FAIL (name exceeds 255 octets; RFC 1035 §3.1)
    append msg[pos+1 .. pos+len] to labels
    pos := pos + 1 + len
```

Loop-guard note: the `visited` set is sufficient and simple. A common stricter variant requires
every pointer to target an offset numerically lower than the offset where the pointer itself was
read; RFC 1035 §4.1.4 only says a pointer references a _prior_ occurrence of the name, so the
strictly-decreasing rule is a safe, conforming tightening. Either guard is acceptable; one of
them is mandatory, because a hostile message can otherwise loop forever. A maximum pointer-depth
counter (e.g., 64 hops) is an acceptable third alternative.

### 2.4 Encoding a name (uncompressed)

For each label in order: write one octet = label length (1–63), then the label octets. After the
last label write one zero octet. The proxy uses this only when it must write a name it did not
copy verbatim — in practice only the root name (a single `0x00` octet) in a self-generated OPT
record (§5.4). The echoed question in an NXDOMAIN response is copied byte-for-byte from the query
(§4.2), which preserves whatever (necessarily pointer-free, since the question is the first name
in the message) encoding the client used.

### 2.5 Normalisation before whitelist matching

1. Decode the QNAME into labels (§2.3).
2. Join labels with `.` only as an _internal canonical text form_; equivalently, compare
   label-by-label. (Joining with dots is convenient but remember labels may themselves contain
   `.` octets; a label-list comparison is the robust form. For a whitelist of ordinary hostnames
   the dotted string is adequate — decide once, in the parser, and document it.)
3. Lowercase ASCII `A`–`Z` (0x41–0x5A → 0x61–0x7A) **only**; all other octets are untouched
   (RFC 1035 §3.1, §2.3.3; RFC 1034 §3.1).
4. The wire form has no trailing dot to strip — the root label is the terminator consumed by the
   parser. Trailing-dot stripping applies to the **whitelist file entries** (text form), where
   `example.com.` and `example.com` must be treated identically (RFC 1034 §3.1 absolute-name
   convention).

---

## 3. Query Handling — The Forwarding Path (RFC 1034 + RFC 1035 + RFC 2181 + RFC 3425 + RFC 9619)

Processing pipeline for every datagram/stream message received from a client, in order:

```
receive raw bytes
  → 1. sanity: length >= 12, QR bit == 0          (else drop, or FORMERR if parseable)
  → 2. opcode gate                                 (NOTIMP for opcode != 0)
  → 3. QDCOUNT gate                                (FORMERR for QDCOUNT > 1; see 3.3)
  → 4. parse question (QNAME, QTYPE, QCLASS)       (FORMERR on parse failure)
  → 5. detect EDNS OPT in additional section       (§5; FORMERR on >1 OPT or bad OPT)
  → 6. WHITELIST DECISION on normalized QNAME
        match    → 7a. forward raw query upstream (§9), relay raw response to client
        no match → 7b. build NXDOMAIN (§4) and send to client
```

### 3.1 Opcode gate (RFC 3425)

Only OPCODE = 0 (QUERY) is handled. RFC 3425 §3 redefines opcode 1 (IQUERY) as obsolete and
specifies that name servers SHOULD return a "Not Implemented" error (RCODE 4, NOTIMP) when an
IQUERY request is received; RFC 1035 §6.4 already required at least that error for servers not
supporting it. Opcode 2 (STATUS) is experimental/undefined (RFC 1034 §3.8) and opcodes 3–15 are
reserved or assigned to operations out of scope (NOTIFY, UPDATE, DSO).

**Proxy rule:** for any received message with QR=0 and OPCODE ≠ 0, respond with a header-plus-
echoed-question message with QR=1, RCODE=4 (NOTIMP), copying ID, OPCODE, and RD from the query,
all counts as in §4.3 but with the question echoed only if it parses cleanly (if it does not,
QDCOUNT=0 and no question bytes). Construction mechanics are identical to §4.4 with RCODE=4
substituted.

### 3.2 QDCOUNT invariant (RFC 9619)

- A DNS message with OPCODE = 0 MUST NOT include a QDCOUNT greater than 1, and its question
  section MUST NOT contain more than one question (RFC 9619 §4).
- A message with OPCODE = 0 and QDCOUNT > 1 MUST be treated as incorrectly formatted, and the
  response RCODE MUST be set to 1, FORMERR (RFC 9619 §4).

**Recommended proxy behavior: respond FORMERR (do not silently drop).** Responding is what
RFC 9619 §4 prescribes for processors of the message, and it is also what the same section
recommends for middleboxes filtering unwanted traffic. Echo no question (QDCOUNT=0) in the
FORMERR response to avoid committing to which of several questions is "the" question.

### 3.3 QDCOUNT = 0 (RFC 9619)

QDCOUNT = 0 with OPCODE = 0 is _legal_ (e.g., DNS-cookie probes and AXFR continuation responses;
RFC 9619 Appendix A.1), and RFC 9619 §4 states that filtering middleboxes MUST NOT treat
OPCODE=0, QDCOUNT=0 messages as malformed. There is no QNAME to filter, and no name can be
resolved through such a message.

**Recommended proxy behavior: forward the message upstream verbatim** (it cannot leak a
non-whitelisted lookup, because it asks for nothing), and relay the upstream's answer. A stricter
deployment MAY instead answer REFUSED (RCODE 5); it must not answer FORMERR. This is decision #9
in §11.

### 3.4 Extracting the question

After the 12-byte header, parse one QNAME with the §2.3 algorithm (in a query, the QNAME is the
first name in the message and cannot legally contain a pointer, since there is no prior name to
point at — but running the full pointer-aware parser is harmless and uniform). Then read QTYPE
(2 bytes) and QCLASS (2 bytes). Record the byte range `[12, end_of_question)` — the NXDOMAIN
builder echoes exactly these bytes (§4.2). If ARCOUNT > 0, continue parsing RRs in the additional
section to find an OPT (§5.1); answer/authority sections in a query (ANCOUNT/NSCOUNT > 0) are
abnormal for OPCODE=0 — treat as FORMERR.

### 3.5 Whitelist decision point

The decision is taken on the **normalized QNAME only** (§2.5, §8). QTYPE and QCLASS do not affect
the decision in phase 1: a blocked name is NXDOMAIN for every type and class, which is
self-consistent — NXDOMAIN asserts the _name_ does not exist, an assertion independent of QTYPE
(RFC 2308 §1, §5: name errors are cached per <QNAME, QCLASS>, not per type).

### 3.6 Forwarding path: what is rewritten and what is not

The forwarding model is **byte-transparent relay**:

- **Query to upstream:** send the client's raw query bytes unchanged, except (strategy b of §9.2)
  the 2-byte ID field MAY be rewritten to a proxy-chosen random ID. Nothing else is modified.
- **Response to client:** relay the upstream's raw response bytes unchanged, except restoring the
  original ID if it was rewritten. Nothing else is modified.

Fields the proxy MUST NOT modify in relayed messages:

- The OPT record contents, in either direction — a forwarding middlebox MUST NOT modify and MUST
  NOT delete them (RFC 6891 §6.2.6).
- RDATA of any RR — implementations must treat RDATA of unknown types as unstructured binary,
  transmitting it without change, and must exactly preserve RDATA of known types too, including
  character case of uncompressed embedded names (RFC 3597 §3).
- AA, TC, RA, RCODE, Z, counts, all RRs — the answer's truthfulness (TTLs, RRSet completeness,
  TC semantics per RFC 2181 §5, §9) is the upstream's responsibility; any rewrite risks breaking
  RRSet and DNSSEC invariants the proxy cannot check.

Why ID is the only legal rewrite: the ID exists purely so the _requester_ can match replies to
its outstanding queries (RFC 1035 §4.1.1), and the proxy is the requester on the upstream leg. A
verbatim relay of the response with the original ID restored is indistinguishable, to the client,
from a direct upstream answer.

Byte-transparency caveat: phase 5b (§15) adds **read-only inspection** of relayed answer
sections to learn CNAME targets of allowed names. Inspection never modifies the relayed bytes,
so every MUST-NOT-modify rule above still holds; only the "no RR-type dispatch needed" claim of
§6 is narrowed (the relay path must now _recognize_ TYPE 5 in answers it forwards).

Note on TC in relayed responses: if the upstream's UDP response has TC=1 the proxy first retries
upstream over TCP (§9.1). If the final response that the proxy can deliver to a UDP client is
larger than the client can accept (512 bytes without EDNS, or the client's advertised OPT payload
size), the _upstream_ will already have truncated and set TC accordingly only for its own limit —
see ⚠️ in §5.3 about the payload-size mismatch case.

---

## 4. NXDOMAIN Response Construction (RFC 1035 + RFC 2308)

This is the byte-level recipe for the response to a blocked name. It produces a syntactically
valid negative response of RFC 2308's "TYPE 3" shape (empty answer, empty authority, no SOA),
extended with an OPT record when the query carried one (§5.4).

### 4.1 Header field values

| Field   | Value                                 | Rationale                                                                                                                        |
| ------- | ------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| ID      | copy from query                       | RFC 1035 §4.1.1: identifier copied into the corresponding reply                                                                  |
| QR      | 1                                     | response                                                                                                                         |
| OPCODE  | 0 (copy from query)                   | RFC 1035 §4.1.1: set by originator, copied into the response                                                                     |
| AA      | 0                                     | the proxy is not an authority for any name (RFC 1034 §2.4 / RFC 2181 §6.1); see §4.5                                             |
| TC      | 0                                     | the response is small and complete (RFC 2181 §9)                                                                                 |
| RD      | copy from query                       | RFC 1035 §4.1.1: RD is copied into the response                                                                                  |
| RA      | 0                                     | per project specification; see ambiguity #5b in §11 — RA=1 is a defensible alternative since the proxy does answer with finality |
| Z       | 0                                     | must be zero (RFC 1035 §4.1.1)                                                                                                   |
| RCODE   | 3 (NXDOMAIN)                          | RFC 1035 §4.1.1 Name Error; RFC 2308 §1, §2.1                                                                                    |
| QDCOUNT | 1                                     | the echoed question                                                                                                              |
| ANCOUNT | 0                                     | answer section empty                                                                                                             |
| NSCOUNT | 0                                     | no SOA supplied — see §4.3                                                                                                       |
| ARCOUNT | 0, or 1 if the query contained an OPT | §5.4                                                                                                                             |

### 4.2 Question section

Echo the question section from the incoming query **verbatim**: copy the exact bytes from offset
12 up to the end of QCLASS, preserving the client's original character case (case must be
preserved when data enters the system; RFC 1035 §2.3.3). The question in a response identifies
what was asked (RFC 1035 §4.1; RFC 1034 §6.2.1 shows the response question matching the query
question), and resolvers verify that the question section corresponds to what they asked
(RFC 1035 §7.3) — an echo that differs in case or encoding risks rejection by paranoid clients.

### 4.3 Authority section: the SOA question

RFC 2308 §3: name servers **authoritative for a zone** MUST include the zone's SOA record in the
authority section when reporting NXDOMAIN, with TTL = min(SOA.MINIMUM, SOA's own TTL); that TTL is
how long resolvers may cache the negative answer (RFC 2308 §4, §5).

The proxy is authoritative for nothing, so this MUST does not bind it. The consequences of each
choice:

- **No SOA (chosen).** NSCOUNT=0. RFC 2308 §5: negative responses without SOA records SHOULD NOT
  be cached. Downstream resolvers will therefore re-ask for every blocked name — correct and even
  desirable for a policy filter (unblocking a name takes effect immediately), at the cost of one
  round-trip per repeated query to a local process. This is RFC 2308's response TYPE 3, a form
  the RFC explicitly catalogues, so well-written resolvers handle it.
- **Synthetic SOA (rejected for phase 1).** Inventing an SOA (e.g., owner = QNAME's parent or
  root, MNAME/RNAME = dummy names, small MINIMUM) makes clients negative-cache the block and
  reduces re-query chatter. It is what several blocking resolvers do in practice, but it
  fabricates data for zones the proxy does not own, and RFC 2308 §3's field semantics (the SOA
  _of the zone_) cannot be met honestly. If later adopted as an optimization, the minimal
  synthetic record would be: NAME = root (1 octet 0x00), TYPE=6, CLASS=1, TTL = chosen
  negative-cache seconds, RDATA = MNAME root (0x00) + RNAME root (0x00) + SERIAL 0 + REFRESH 0 +
  RETRY 0 + EXPIRE 0 + MINIMUM = chosen seconds (RDLENGTH = 22). Keep TTL/MINIMUM small
  (RFC 2308 §5 reports one to three hours working well for negative TTLs generally; for a policy
  filter, tens of seconds is saner). Decision #5 in §11.

### 4.4 Byte construction sequence

Ordered write operations into an output buffer (all multi-byte values big-endian):

| # | Field                          | Value                                                                        | Width    |
| - | ------------------------------ | ---------------------------------------------------------------------------- | -------- |
| 1 | ID                             | query bytes 0–1                                                              | 2 bytes  |
| 2 | flags byte 1                   | 0x80 OR (query byte 2 AND 0x01) — i.e. QR=1, OPCODE=0, AA=0, TC=0, RD copied | 1 byte   |
| 3 | flags byte 2                   | 0x03 — RA=0, Z=0, RCODE=3                                                    | 1 byte   |
| 4 | QDCOUNT                        | 0x0001                                                                       | 2 bytes  |
| 5 | ANCOUNT                        | 0x0000                                                                       | 2 bytes  |
| 6 | NSCOUNT                        | 0x0000                                                                       | 2 bytes  |
| 7 | ARCOUNT                        | 0x0000 (no EDNS) or 0x0001 (query had OPT)                                   | 2 bytes  |
| 8 | question echo                  | query bytes 12 .. end_of_question                                            | variable |
| 9 | (only if ARCOUNT=1) OPT record | the 11-byte sequence of §5.4                                                 | 11 bytes |

If instead the response signals FORMERR for an unparseable question (§3.2/§3.4 failure), steps
4 and 8 change to QDCOUNT=0x0000 and no echo, and step 3 carries RCODE=1; for NOTIMP (§3.1),
step 2 additionally copies the query's OPCODE bits and step 3 carries RCODE=4.

### 4.5 Compatibility note on AA

RFC 2308 §2.1.1 records that some legacy resolvers loop unless AA is set on NXDOMAIN responses,
and that forcing AA on for NXDOMAIN has caused no problems in practice (BIND has defaulted to it
since 4.9.3). Phase 1 keeps AA=0 (honest for a non-authoritative responder). If field testing
surfaces a looping legacy client, flipping AA to 1 for self-generated NXDOMAIN is the documented,
low-risk mitigation. Decision #5c in §11.

---

## 5. EDNS(0) Handling (RFC 6891)

### 5.1 Detecting the OPT pseudo-RR

The OPT pseudo-RR has RR TYPE 41 and MAY be placed anywhere within the **additional data
section** of a request (RFC 6891 §6.1.1–§6.1.2). Detection procedure: after parsing the question,
for each of ANCOUNT + NSCOUNT + ARCOUNT records, parse the generic RR frame (§1.3: name → fixed
10 bytes → skip RDLENGTH octets) and, for records belonging to the additional section, test
TYPE == 41.

Rules (RFC 6891 §6.1.1–§6.1.2):

- The OPT NAME MUST be 0 (root domain) — a single 0x00 octet.
- At most one OPT may appear in a message; if a query contains more than one OPT RR, a FORMERR
  (RCODE 1) MUST be returned.
- OPT RRs MUST NOT be cached, forwarded (as records in their own right), or stored.
- The OPT fixed part reinterprets the RR frame: CLASS carries the requestor's UDP payload size;
  TTL carries EXTENDED-RCODE (8 bits), VERSION (8 bits), DO flag (1 bit), Z (15 bits, zero);
  RDATA holds {OPTION-CODE, OPTION-LENGTH, OPTION-DATA} triples whose codes MUST be ignored when
  not understood (RFC 6891 §6.1.2–§6.1.4).

### 5.2 Proxy behavior when forwarding

**Pass through, unmodified.** The proxy on the forwarding path is exactly RFC 6891 §6.2.6's
middlebox that forwards requests to a recursive resolver: it MUST NOT modify and MUST NOT delete
the OPT record contents in either direction, and conformant middleboxes MUST NOT limit DNS
messages over UDP to 512 bytes. Byte-transparent relay (§3.6) satisfies all of this for free.
EDNS is hop-by-hop in general (RFC 6891 §1), but a transparent forwarder that rewrites nothing is
permitted and is the simplest conforming behavior; the moment the proxy starts answering from its
own data (the NXDOMAIN path) it becomes a responder and §5.4 applies.

### 5.3 Payload size handling

The requestor's UDP payload size lives in the OPT CLASS field; values below 512 MUST be treated
as 512 (RFC 6891 §6.2.3). The proxy does not act on the client's advertised size when relaying —
the upstream reads it from the relayed OPT and sizes its response accordingly.

⚠️ **Verify**: there is a residual mismatch case — the upstream may emit a UDP response sized to
the _client's_ advertised payload (since the OPT was relayed verbatim) that nonetheless exceeds
what the path between proxy and client, or the proxy's own receive buffer, can carry. Size the
proxy's UDP receive buffers to 65535 octets so the proxy itself never truncates silently, and
re-read RFC 6891 §6.2.3–§6.2.5 and §7 before coding the buffer-management and any
proxy-initiated truncation logic. The proxy must never set or clear TC in a relayed response.

### 5.4 OPT in self-generated responses (NXDOMAIN, FORMERR, NOTIMP, BADVERS)

If an OPT record is present in a received request, compliant responders MUST include an OPT
record in their respective responses (RFC 6891 §6.1.1); conversely, if the request had no OPT,
the responder MUST NOT include one (RFC 6891 §7). The minimal response in error cases MUST still
be header + question + OPT (RFC 6891 §7).

Minimal 11-byte OPT to append (write operations, big-endian):

| #   | Field                       | Value                                                                                                                                                              | Width   |
| --- | --------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------- |
| 1   | NAME                        | 0x00 (root)                                                                                                                                                        | 1 byte  |
| 2   | TYPE                        | 41 (0x0029)                                                                                                                                                        | 2 bytes |
| 3   | CLASS (payload size)        | the proxy's true receive capability; 1232 (0x04D0) recommended — see note                                                                                          | 2 bytes |
| 4   | TTL byte 1 (EXTENDED-RCODE) | 0x00 (0x01 for BADVERS — §5.5)                                                                                                                                     | 1 byte  |
| 5   | TTL byte 2 (VERSION)        | 0x00                                                                                                                                                               | 1 byte  |
| 6   | TTL bytes 3–4 (DO + Z)      | 0x0000 (DO=0: the proxy's self-generated answers carry no DNSSEC data; echoing the client's DO bit is also acceptable and arguably friendlier — pick one and test) | 2 bytes |
| 7   | RDLENGTH                    | 0x0000                                                                                                                                                             | 2 bytes |
| (8) | RDATA                       | none                                                                                                                                                               | 0 bytes |

Payload-size note: 4096 is RFC 6891 §6.2.5's suggested starting compromise, with 1280–1410
recommended as the fallback band that fits one Ethernet frame. The specific value 1232 is the
post-2020 operational consensus ("DNS Flag Day 2020" default), **not** taken from any of the
eight RFCs — flagged here so downstream agents know its provenance. Any value ≥ 512 that the
proxy can actually receive is conformant (RFC 6891 §6.2.3). For self-generated responses the
advertised size is nearly moot (the responses are tiny), but the field must contain something
honest.

### 5.5 EDNS VERSION > 0 → BADVERS

If a responder does not implement the VERSION level of the request, it MUST respond with
RCODE=BADVERS, and responses MUST be limited in format to the request's VERSION level while the
response's VERSION SHOULD be the responder's highest implemented level (RFC 6891 §6.1.3). The
proxy implements version 0 only. BADVERS is extended RCODE 16: the 12-bit RCODE's upper 8 bits go
in the OPT EXTENDED-RCODE field and the lower 4 bits in the header RCODE (RFC 6891 §6.1.3), so
16 = `0b0001 0000` encodes as OPT EXTENDED-RCODE = 0x01 and header RCODE = 0x0.

Construction: identical to §4.4 with: header RCODE nibble = 0, question echoed, ARCOUNT=1, and
the §5.4 OPT with byte 4 (EXTENDED-RCODE) = 0x01 and VERSION = 0x00.

⚠️ **Verify**: whether the BADVERS check belongs _before_ the whitelist decision (a version-0
proxy cannot reliably interpret a hypothetical version-1 message at all, so answering BADVERS
before doing anything else is the defensible order). Re-read RFC 6891 §6.1.3 and §7 before coding
this branch; the interaction between "limited in format to the VERSION of the request" and a
version the proxy by definition does not know is the one genuinely under-specified corner here.
Note also that whether to forward (rather than answer) a VERSION>0 query from a client is a
design choice: pass-through would let an EDNS1-capable upstream serve an EDNS1 client. Phase 1
answers BADVERS itself; revisit only if a real VERSION>0 client ever appears (none exist today —
version 0 is the only defined version).

### 5.6 OPT processing errors

If there is a problem processing the OPT itself (badly formatted option, out-of-range values), a
FORMERR MUST be returned and that response MUST include an OPT record, so the requestor can
distinguish an EDNS-aware server's format complaint from a non-EDNS server (RFC 6891 §7).

---

## 6. Unknown RR Types (RFC 3597)

- Core rule: name servers and resolvers MUST handle RRs of unknown type transparently — treat the
  RDATA as unstructured binary data, storing and transmitting it without change (RFC 3597 §3).
  They MUST also exactly preserve the RDATA of _known_ types, including the character case of
  uncompressed embedded domain names (RFC 3597 §3).
- **Implication: the forwarding path requires no RR-type dispatch table.** The proxy relays
  responses byte-for-byte; it never decodes, re-encodes, or compresses RDATA, so the entire
  type-specific compression/decompression regime (RFC 3597 §4: servers MUST NOT compress names in
  RDATA of types that are not "well-known", where well-known = the RFC 1035 types; receivers MUST
  decompress names in well-known-type RDATA) is satisfied vacuously. These rules become binding
  only if a future phase rewrites messages (e.g., a caching layer that reassembles responses) —
  flag for that phase, not this one.
- Exception: the proxy's own self-generated responses (NXDOMAIN/FORMERR/NOTIMP/BADVERS) contain
  no RRs with RDATA other than the empty-RDATA OPT, so unknown types are irrelevant there.
- The only RR TYPE the proxy must _recognize_ at all is 41 (OPT, §5); every other TYPE value,
  known or unknown, assigned or not, is skipped via the generic frame (§1.3) and relayed.

---

## 7. TCP Fallback (RFC 1035 §4.2.2)

DNS runs over TCP on the same port as UDP — server port 53 in the standard deployment; for this
proxy, the same configurable local port for both transports (RFC 1035 §4.2). Truncation drives
the fallback: messages carried by UDP without EDNS are limited to 512 octets; longer messages are
truncated and TC is set (RFC 1035 §4.2.1), and a client receiving a reply with TC set should
ignore that response and query again via a mechanism permitting larger replies, i.e. TCP
(RFC 2181 §9). The proxy therefore MUST listen on TCP: when it relays an upstream UDP response
with TC=1 that survived the proxy's own upstream-TCP retry (§9.1), or when the client simply
prefers TCP, the client will connect over TCP and expects identical query semantics.

### 7.1 Framing

Over TCP, every DNS message is prefixed with a two-byte length field giving the message length,
**excluding** the two-byte length field itself (RFC 1035 §4.2.2). The prefix is an unsigned
16-bit big-endian integer (data transmission order, RFC 1035 §2.3.2). This framing applies on
**both** TCP legs: client⇄proxy and proxy⇄upstream.

Read sequence (per message):

1. Read exactly 2 octets; if the stream ends first, the peer closed — abandon the message.
2. Let N = (octet0 << 8) OR octet1.
3. Read exactly N octets, looping until N octets have accumulated (TCP may deliver them in any
   number of segments).
4. Hand the N-octet message to the same pipeline as a UDP datagram (§3).

Write sequence (per message):

1. Let N = length of the DNS message in octets (N ≤ 65535).
2. Write octet (N >> 8), then octet (N AND 0xFF).
3. Write the N message octets.
4. (Writing the prefix and body in one buffered operation avoids a small-packet performance
   pathology; behaviorally equivalent.)

### 7.2 Connection management (RFC 1035 §4.2.2 recommendations)

- The server should not block other activities while waiting for TCP data, and should support
  multiple connections (RFC 1035 §4.2.2) — i.e., concurrent TCP handling is required behavior,
  whatever concurrency primitive the eventual language offers.
- Multiple request messages may arrive sequentially on one connection; process each framed
  message independently and write each framed response back on the same connection.
- The server should assume the client initiates connection close, delay closing its end until
  outstanding requests are satisfied, and may reap connections idle on the order of two minutes
  (RFC 1035 §4.2.2).

---

## 8. Whitelist Matching Logic (implementation-defined)

This section is not derived from the RFCs; it defines the matching semantics downstream agents
must implement. The only RFC-derived inputs are the normalisation rules (§2.5) and the
arbitrary-binary-label caveat (RFC 2181 §11).

### 8.1 Matching modes (implement in this order)

1. **Exact match.** Whitelist entry `example.com` matches query name `example.com` only.
2. **Suffix/subdomain match.** Whitelist entry `example.com` also allows every name ending in
   `.example.com` (i.e., `example.com` itself plus all subdomains) — _when entered in plain
   form_. The configuration syntax below additionally allows suffix-only semantics: an entry
   written `.example.com` (leading dot) matches `foo.example.com` and `bar.example.com` but NOT
   `example.com` itself.
3. **(Optional, phase 2) Wildcard patterns** (e.g., `api-*.example.com`). Out of scope for
   phase 1; reserve no syntax beyond noting that `*` is illegal in phase-1 entries and should be
   rejected at load time.

Matching is on whole labels, never substrings: `example.com` must not match
`notexample.com`. Implemented over the dotted canonical form, the suffix test is "equal to the
entry, or ends with `.` + entry"; implemented over label lists, it is "the entry's label list is
a suffix of the query's label list" — the label-list form is immune to labels containing literal
dot octets and is the recommended formulation.

### 8.2 Normalisation before comparison

Both the query name and every whitelist entry pass through the same canonicalisation:
ASCII-lowercase A–Z only; strip one trailing dot from file entries; the wire-name parser supplies
the query side already rootless (§2.5). Reject (at load time) entries with empty labels
(`a..b.com`), labels over 63 octets, or total length over 255 octets — they could never match a
legal QNAME (RFC 1035 §3.1).

### 8.3 Configuration file format

- Plain UTF-8 text file, one entry per line. For OS neutrality (§0), the loader accepts both
  `LF` and `CRLF` line endings and tolerates (skips) a leading UTF-8 BOM, since the file may be
  authored with any platform's editor.
- `#` introduces a comment (to end of line); blank/whitespace-only lines ignored.
- Surrounding whitespace on an entry is trimmed.
- Each entry is a hostname (exact + subdomains per mode 2 policy chosen) or a hostname prefixed
  with `.` for suffix-only matching as defined in 8.1.
- Duplicate entries are tolerated (set semantics); an entry that is both present in plain and
  dotted form keeps the more permissive (plain) behavior.

### 8.4 Abstract data structure

- A **hash set** of canonical strings for exact entries: O(1) membership.
- For suffix entries, either:
  - a **reversed-label trie** (root → `com` → `example` → …), walked from the query's last label
    backwards; a terminal marker anywhere along the walk = match; or
  - a sorted list of reversed entry strings with binary search; or
  - the simple loop: for a query of k labels, generate its k candidate suffixes and probe a hash
    set of suffix entries — O(k) probes, k ≤ 127, perfectly adequate for a local proxy and the
    least code. **Recommended for phase 1**; the trie is the phase-2 upgrade if entry counts grow
    large.

### 8.5 Startup loading

Read the file once at startup. Fail loudly — refuse to start, with a diagnostic naming the file
and offending line number — if the file is missing, unreadable, or contains an unparseable or
illegal entry. (Mirrors the zone-loading principle of RFC 1035 §5.2: suppress the load when any
error is found, because a single bad entry can have widespread, silent consequences.)

### 8.6 Hot reload

Out of scope for phase 1. Note as a future extension point: the loader should be a pure function
file → immutable matcher structure, so a later phase can build a new structure and swap a single
reference atomically (the same swap-on-refresh pattern RFC 1035 §6.1.2 recommends for zone
reloads).

### 8.7 Dynamic entries (CNAME targets) — configuration-gated

From phase 5b onward, **and only when the §15 feature is enabled in configuration** (it is
disabled by default), the decision in §3.5 becomes: _allow if the normalized QNAME matches the
static whitelist (§8.1) OR the TTL-bounded dynamic allowlist of learned CNAME targets (§15)._
When the feature is disabled, the decision is static-only and the dynamic table does not exist.
The static structures above are immutable after load; the dynamic table is a separate, mutable,
expiring structure so the two lifetimes never mix.

---

## 9. Upstream Resolver Communication

### 9.1 Protocol sequence

1. Send the (possibly ID-rewritten, §9.2) query bytes as one UDP datagram to the configured
   upstream address/port.
2. Wait up to the timeout (§9.3) for a UDP datagram from that upstream address whose ID matches
   the outstanding query and whose question section matches what was sent — matching responses on
   ID alone is insufficient; verify the question corresponds (RFC 1035 §7.3). Discard
   non-matching datagrams and keep waiting.
3. On timeout: retry per §9.3 (same upstream, then fallback upstream).
4. On receipt: if the response's TC bit is 0, deliver it (restore original ID if rewritten) to
   the client.
5. If TC = 1: open a TCP connection to the same upstream, send the same query with the 2-byte
   length prefix (§7.1), read one length-prefixed response, close (or pool) the connection, and
   deliver that response to the client. This is the RFC 2181 §9 client behavior — the truncated
   UDP response is ignored, not relayed.
6. If all upstreams and retries are exhausted: synthesize SERVFAIL (RCODE 2) to the client using
   the §4.4 mechanics with RCODE=2 (question echoed; OPT appended per §5.4 if the client sent
   one). Silently dropping is acceptable DNS behavior (clients retransmit; RFC 1035 §4.2.1) but
   an explicit SERVFAIL gives faster client failover — recommended.

### 9.2 Query ID handling — two strategies

- **(a) Relay the original ID unchanged.** Simpler; acceptable for a single-client local proxy
  where at most one query per (client port, ID) is in flight.
- **(b) Rewrite to a fresh, uniformly random ID on forward; restore the original on the reply.**
  Required for correct demultiplexing with concurrent clients: two clients may independently use
  the same ID, and the upstream's replies are matched by (address, port, ID). The proxy keeps a
  pending-query table keyed by its outgoing ID → {client address/port, original ID, original
  question, timestamp}. Random (not sequential) IDs also resist off-path response spoofing of the
  proxy↔upstream leg. Entries expire with the timeout.

**Recommendation: (b),** for correctness under concurrency; (a) is permissible only as a
stepping-stone while the pipeline is single-threaded. Either way, send each upstream query from
an OS-assigned ephemeral source port per pending query where practical (source-port randomness is
the second anti-spoofing factor; convention, not from the eight RFCs).

### 9.3 Timeout and retry

- Per-attempt timeout: **2 seconds**. RFC 1035 §4.2.1 recommends a minimum retransmission
  interval of 2–5 seconds and warns that over-aggressive retransmission slows responses for
  everyone; for a well-connected host talking to an anycast public resolver, the bottom of that
  band is appropriate.
- Retries: up to **2 additional attempts** after the first (3 sends total worst-case), preferring
  to try the _other_ configured upstream before re-asking the same address — try other servers
  and addresses before repeating a query to a specific address (RFC 1035 §4.2.1, §7.2).
- Overall budget ≈ 6 s worst case, below typical stub-resolver overall timeouts, so the client
  sees SERVFAIL before giving up on its own.

### 9.4 Upstream addresses

Configurable list of (IP, port) pairs; default `8.8.8.8:53`; at least two entries supported for
fallback (e.g., add `1.1.1.1:53` or a second Google address). Selection: first address is
primary; on timeout rotate to the next; optionally remember the last-working address as the new
first choice (the batting-average idea of RFC 1035 §7.2, reduced to its simplest useful form).

---

## 10. Component Map and Implementation Phases

| Phase | Component                                                                  | Responsibility                                                                                                                                   | Depends on (doc §)  |
| ----- | -------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------- |
| 1     | Message parser                                                             | Parse raw bytes into structured DNS message (header + question + RR-frame skipper + OPT locator)                                                 | §1, §2, §5.1        |
| 2     | NXDOMAIN builder                                                           | Construct valid NXDOMAIN / FORMERR / NOTIMP / BADVERS / SERVFAIL response byte sequences                                                         | §4, §5.4–§5.6       |
| 3     | UDP listener                                                               | Bind configurable port, receive datagrams, dispatch to pipeline, send replies                                                                    | §3                  |
| 4     | Whitelist loader                                                           | Load, validate, and query the whitelist file                                                                                                     | §8                  |
| 5     | Upstream forwarder                                                         | Send query upstream, receive response, ID table, UDP + TCP fallback, timeouts                                                                    | §9, §3.6, §7.1      |
| 5b    | CNAME chaser (dynamic allowlist) — **optional, config-gated, default OFF** | Inspect relayed answers of allowed queries; learn CNAME targets into a TTL-bounded dynamic allowlist consulted by the §3.5 decision when enabled | §15, §2, §1.3, §8.7 |
| 6     | EDNS(0) handler                                                            | OPT detection on ingest; OPT append on self-generated responses; BADVERS branch                                                                  | §5                  |
| 7     | TCP listener                                                               | Accept TCP connections on the same port, apply length-prefix framing, feed the same pipeline                                                     | §7                  |
| 8     | Orchestrator + config                                                      | Wire components; parse config file / CLI flags (port, whitelist path, upstreams, timeout)                                                        | all                 |

Minimum viable behavior gates between phases:

- **After phase 1:** given any byte array, the parser either yields {header fields, question
  bytes-range, QNAME labels, QTYPE, QCLASS, OPT presence/fields or none} or a typed failure
  (truncated / bad pointer / reserved label / trailing garbage tolerated-or-flagged — pick and
  document). No I/O yet; pure function, fully unit-testable with §12 vectors.
- **After phase 2:** given a parsed query (or raw query bytes + parse result), the builder emits
  the exact §4.4 byte sequence; output re-parses cleanly with the phase-1 parser.
- **After phase 3:** a running process answers every UDP query with NXDOMAIN (no whitelist, no
  upstream yet) and real clients (standard diagnostic tools such as `dig`, or whatever query
  utility the chosen OS provides) accept the answers.
- **After phase 4:** the §3 pipeline takes the block/forward branch correctly; "forward" may
  still be stubbed to SERVFAIL.
- **After phase 5:** whitelisted names resolve end-to-end over UDP, including upstream-TC TCP
  retry; blocked names still NXDOMAIN; concurrent queries demultiplex correctly (strategy b).
- **After phase 5b:** with the feature **disabled (the default)**, behavior is byte-for-byte
  identical to phase 5 — no answer-section parsing on the relay path, no dynamic table. With the
  feature **enabled**, a direct query for the CNAME target of a previously resolved allowed name
  is forwarded (not NXDOMAINed) while the learned entry is unexpired, is NXDOMAINed again after
  expiry, and relayed bytes remain byte-identical to the upstream's in both modes.
- **After phase 6:** EDNS queries get OPT-bearing self-generated responses; double-OPT queries
  get FORMERR; VERSION>0 gets BADVERS; large EDNS responses relay intact.
- **After phase 7:** the full behavior is identical over TCP, including multiple sequential
  queries on one connection.
- **After phase 8:** zero-hardcoded-values operation from a config file/flags; clean startup
  failure on bad whitelist; documented defaults.

---

## 11. RFC Ambiguities and Resolutions

| #  | Issue                                                                                                                                                                               | RFCs involved    | Resolution chosen                                                                              | Rationale                                                                                                                                                                                                                                                                                                                                                                                    |
| -- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- | ---------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1  | RFC 1034 §4.3.4 describes negative caching with the SOA in the **additional** section; RFC 1034 §3.7 and the §6.2.5 example put it in the **authority** section                     | 1034, 2181, 2308 | Authority section is correct                                                                   | RFC 2181 §7.1 explicitly resolves this in favor of the authority section, and RFC 2308 replaces RFC 1034 §4.3.4 entirely. Affects the proxy only if the synthetic-SOA option (§4.3) is ever adopted                                                                                                                                                                                          |
| 2  | TTL declared "a 32 bit signed integer" in RFC 1035 §3.2.1 but "32 bit unsigned" in §4.1.3                                                                                           | 1035, 2181       | Unsigned, range 0..2³¹−1; values with the MSB set are treated as 0 when received               | RFC 2181 §8 is the controlling clarification                                                                                                                                                                                                                                                                                                                                                 |
| 3  | RFC 1035 §3.2.1 says SOA records are always distributed with TTL 0 to prohibit caching                                                                                              | 1035, 2181       | Ignore; never assume SOA TTL = 0, never required to send 0                                     | RFC 2181 §7.2 calls the original line a throw-away that was never implemented                                                                                                                                                                                                                                                                                                                |
| 4  | RFC 2181 uses no RFC 2119 capitalized keywords, which can read as optional guidance                                                                                                 | 2181             | Treat every behavioral statement in RFC 2181 as binding                                        | RFC 2181 §3 says exactly that: mild wording is still a fundamental aspect of the specification                                                                                                                                                                                                                                                                                               |
| 5  | RCODE 3 is defined as meaningful only from an **authoritative** server (RFC 1035 §4.1.1), yet the blocking proxy — authoritative for nothing — answers RCODE 3 with AA=0 and no SOA | 1035, 2181, 2308 | Answer NXDOMAIN, AA=0, no SOA (RFC 2308 response TYPE 3)                                       | RFC 2308 §2.1 treats the RCODE itself, regardless of authority-section contents, as the NXDOMAIN signal, and catalogues the SOA-less TYPE 3 form; clients then simply won't negative-cache (RFC 2308 §5), which suits a policy filter. REFUSED (RCODE 5) would be the more "honest" policy signal per RFC 1035 §4.1.1 but defeats the project goal of behaving as if the name does not exist |
| 5b | RA bit on self-generated NXDOMAIN: project spec says RA=0, yet the proxy does provide full resolution service for allowed names                                                     | 1035             | RA=0 as specified for phase 1                                                                  | RFC 1035 §4.1.1 defines RA as signaling recursive-service availability; an argument exists for RA=1 (the proxy answers with finality, backed by a recursive upstream). Stub resolvers ignore RA in practice. Revisit only if a client misbehaves                                                                                                                                             |
| 5c | Some legacy resolvers loop on NXDOMAIN unless AA=1                                                                                                                                  | 2308             | AA=0 by default; AA=1 documented as the known mitigation                                       | RFC 2308 §2.1.1: forcing AA on for NXDOMAIN has caused no problems in practice; honesty preferred until evidence demands otherwise                                                                                                                                                                                                                                                           |
| 6  | What payload size a version-0 responder should advertise, and how to build BADVERS, given EXTENDED-RCODE/VERSION packing in the OPT TTL                                             | 6891             | Advertise 1232; BADVERS = header RCODE 0x0 + OPT EXTENDED-RCODE 0x01                           | RFC 6891 §6.2.5 suggests 4096 with 1280–1410 fallback; 1232 is post-RFC operational consensus (provenance flagged in §5.4). BADVERS arithmetic follows §6.1.3's 12-bit split. ⚠️ Verify §5.5 before coding                                                                                                                                                                                    |
| 7  | RFC 3597's compression prohibitions read as obligations on every server, but a byte-transparent relay never re-encodes RDATA                                                        | 3597             | Rules satisfied vacuously by verbatim relay; binding only for a future message-rewriting phase | RFC 3597 §3–§4 constrain transformation; relaying without change is the strongest possible compliance                                                                                                                                                                                                                                                                                        |
| 8  | RFC 3425 obsoletes opcode 1 only; opcodes 2 (STATUS, never specified) and 3–15 have no prescribed rejection rule in the eight RFCs                                                  | 1034, 1035, 3425 | Return NOTIMP (RCODE 4) for every OPCODE ≠ 0                                                   | Extends RFC 3425 §3's SHOULD-return-NOTIMP for IQUERY, and RFC 1035 §6.4's at-least-NOTIMP precedent, to all unsupported opcodes; uniform and safe                                                                                                                                                                                                                                           |
| 9  | QDCOUNT = 0 with OPCODE = 0 is legal (cookies, RFC 9619 App. A.1) but gives the whitelist nothing to match                                                                          | 9619             | Forward verbatim upstream; never FORMERR; REFUSED is the permitted strict alternative          | RFC 9619 §4: filtering middleboxes MUST NOT treat OPCODE=0/QDCOUNT=0 as malformed. A question-less query cannot leak a blocked lookup                                                                                                                                                                                                                                                        |
| 10 | RFC 9619 prescribes FORMERR for QDCOUNT > 1 but not whether the FORMERR response echoes any question                                                                                | 9619, 1035       | Respond with QDCOUNT=0, no question echoed                                                     | No single question can be identified as "the" question; an empty question section is unambiguous and parseable                                                                                                                                                                                                                                                                               |

RFC-by-RFC ambiguity coverage: 1034 → #1; 1035 → #2, #3, #5, #8; 2181 → #4; 2308 → #5, #5c;
6891 → #6; 3597 → #7; 3425 → #8; 9619 → #9, #10. No RFC in the set was unambiguous in all areas
relevant to this project.

---

## 12. Acceptance Criteria per Phase

Reference vectors used below:

- **Q1** (29 bytes) — a valid A/IN query for `example.com`, ID 0x1234, RD=1:
  `12 34 01 00 00 01 00 00 00 00 00 00 07 65 78 61 6D 70 6C 65 03 63 6F 6D 00 00 01 00 01`
- **R1-NX** (29 bytes) — the NXDOMAIN response to Q1 per §4.4:
  `12 34 81 03 00 01 00 00 00 00 00 00 07 65 78 61 6D 70 6C 65 03 63 6F 6D 00 00 01 00 01`
- **Q1E** (40 bytes) — Q1 with ARCOUNT=1 and a minimal OPT (payload 1232, version 0):
  Q1 with bytes 10–11 = `00 01`, followed by `00 00 29 04 D0 00 00 00 00 00 00`

**Phase 1 — Message parser**

- Input: Q1. Expected: QR=0, OPCODE=0, RD=1, QDCOUNT=1, ANCOUNT=NSCOUNT=ARCOUNT=0;
  QNAME labels = [`example`, `com`] (canonical `example.com`), QTYPE=1, QCLASS=1; no OPT;
  question byte-range = [12, 29).
- Input: a 12-byte header-only message with QDCOUNT=1 (question missing). Expected: typed
  failure "truncated name".
- Input: a message whose QNAME contains the two octets `C0 0C` pointing at offset 12 — i.e., a
  self-pointing name. Expected: typed failure "pointer loop", terminating (no hang).
- Input: a response-shaped message whose answer NAME is `C0 0C` (pointer to the question name at
  offset 12). Expected: name resolves to `example.com`; parser's `next` lands 2 bytes after the
  pointer (frame skipping continues correctly).
- Input: Q1 with the label length octet 0x07 replaced by 0x47 (top bits `01`). Expected: typed
  failure "reserved label type" (RFC 6891 §5).
- Input: Q1E. Expected: OPT detected; payload size 1232; VERSION 0; EXTENDED-RCODE 0; DO=0;
  RDLENGTH 0.

**Phase 2 — NXDOMAIN builder**

- Input: parsed Q1, decision = block. Expected output: exactly R1-NX.
- Input: parsed Q1E, decision = block. Expected: R1-NX with header bytes 10–11 = `00 01` and the
  11-octet OPT of §5.4 appended (CLASS = proxy's advertised size, EXTENDED-RCODE 0, VERSION 0,
  RDLENGTH 0).
- Input: Q1 modified to OPCODE=2 (byte 2 = `11`). Expected: NOTIMP response — bytes 2–3 =
  `91 04`, question echoed.
- Input: a query with OPCODE=0, QDCOUNT=2. Expected: FORMERR — bytes 2–3 = `81 01` (RD copied),
  QDCOUNT=0, total length 12 (+ OPT if the query carried one).
- Property: every builder output fed back into the phase-1 parser parses without error and
  round-trips its header fields.

**Phase 3 — UDP listener**

- Input: Q1 sent as a UDP datagram to the configured port. Expected: one datagram back from the
  same port, equal to R1-NX (whitelist empty at this phase).
- Input: 100 distinct queries (unique IDs) sent concurrently. Expected: 100 responses, each ID
  matching its query, none dropped or cross-wired.
- Input: a 4-byte garbage datagram. Expected: no crash; no response (or a parseable FORMERR if
  ≥12 bytes — per the documented choice); next valid query still answered.
- Input: response-shaped datagram (QR=1) to the listener. Expected: silently ignored (RFC 1035
  §7.3: discard queries-vs-responses mismatches).

**Phase 4 — Whitelist loader**

- Input file: `example.com\n# comment\n\n.allowed.org\n`. Expected: load succeeds;
  `example.com` → match; `www.example.com` → match (mode-2 plain-entry policy);
  `allowed.org` → NO match; `api.allowed.org` → match; `notexample.com` → NO match;
  `EXAMPLE.COM` (query side, post-normalisation) → match.
- Input file: missing path. Expected: process exits non-zero at startup with a diagnostic naming
  the path.
- Input file containing `bad..entry.com`. Expected: startup failure naming the line number.
- Input entry `example.com.` (trailing dot). Expected: identical behavior to `example.com`.
- Input file with `CRLF` line endings and a leading UTF-8 BOM, containing `example.com`.
  Expected: load succeeds; matching behavior identical to the `LF`, BOM-less file (§8.3
  OS-neutrality).

**Phase 5 — Upstream forwarder**

- With `example.com` whitelisted and a reachable upstream: Q1 in → response out with ID 0x1234,
  QR=1, ANCOUNT ≥ 1, question echoing `example.com A IN`; bytes (apart from ID restoration)
  identical to what the upstream sent.
- Two clients send queries with the **same** ID 0x1234 for different whitelisted names
  concurrently. Expected: each client receives the answer to its own question (strategy-b
  demultiplexing), verified by question-section contents.
- Upstream is a black hole (drops everything). Expected: client receives SERVFAIL (`RCODE=2`,
  question echoed) after ≈ timeout × attempts, not an indefinite hang.
- Simulated upstream UDP reply with TC=1. Expected: proxy opens TCP to the upstream, resends the
  same query with `00 1D` length prefix (for the 29-byte Q1), and relays the TCP response to the
  client over the client's original transport; the truncated UDP response is never relayed.

**Phase 6 — EDNS(0) handler**

- Input: Q1E, name blocked. Expected: NXDOMAIN with exactly one OPT in the additional section
  (per the phase-2 test vector).
- Input: Q1 (no OPT), name blocked. Expected: NXDOMAIN with ARCOUNT=0 — no OPT may be added
  (RFC 6891 §7).
- Input: Q1E with two OPT records appended (ARCOUNT=2). Expected: FORMERR, response includes one
  OPT (RFC 6891 §6.1.1, §7).
- Input: Q1E with OPT VERSION byte = 0x01. Expected: BADVERS — header RCODE nibble 0, OPT
  EXTENDED-RCODE 0x01, VERSION 0x00, question echoed.
- Input: whitelisted query with OPT advertising 4096, upstream returns a 2000-byte UDP response.
  Expected: the 2000-byte response is relayed to the client intact over UDP.

**Phase 7 — TCP listener**

- Input over TCP: `00 1D` + Q1, name blocked. Expected: `00 1D` + R1-NX on the same connection.
- Input over one TCP connection: two framed queries back-to-back in a single segment. Expected:
  two framed responses, in order, connection still open; proxy closes only after client
  half-closes or ~2 min idle.
- Input: prefix `00 1D` followed by only 10 bytes, then the client stalls. Expected: proxy waits
  (until its read timeout), never treats the partial message as complete, never crashes.
- Input: prefix `00 00` (zero-length message). Expected: treated as malformed; connection
  dropped or FORMERR-with-no-question per documented choice; listener keeps serving others.

**Phase 8 — Orchestrator + config**

- Start with `--port 5353 --whitelist /path/wl.txt --upstream 8.8.8.8:53 --upstream 1.1.1.1:53`
  (or config-file equivalents). Expected: UDP and TCP both answer on 5353; both upstreams used
  in fallback order when the first is blackholed.
- Start with no whitelist argument and no default file present. Expected: non-zero exit, usage
  diagnostic.
- Start with all defaults except whitelist. Expected: defaults documented in `--help` match
  actual behavior (port, upstream `8.8.8.8:53`, timeout 2 s, retries 2, `cname-dynamic-allow`
  off — §15.3).

---

## 13. RFC Quick-Reference Index

| RFC      | Section       | One-line description                                                                                       | Used in doc §        |
| -------- | ------------- | ---------------------------------------------------------------------------------------------------------- | -------------------- |
| RFC 1034 | §2.4          | Authority / zones / resolver roles — why the proxy is non-authoritative                                    | §0, §4.1             |
| RFC 1034 | §3.1          | Name space, labels, case-insensitive comparison, 255-octet limit                                           | §2.1, §2.5, §8.2     |
| RFC 1034 | §3.7          | Query sections; authority section may carry the SOA                                                        | §11 #1               |
| RFC 1034 | §3.8          | STATUS queries "to be defined" (experimental)                                                              | §3.1                 |
| RFC 1034 | §4.3.4        | Original (superseded) negative-caching description                                                         | §11 #1               |
| RFC 1034 | §6.2.5        | Example authoritative name-error response with SOA in authority                                            | §11 #1               |
| RFC 1035 | §2.3.2        | Data transmission order: big-endian, bit 0 = MSB                                                           | §1, §7.1             |
| RFC 1035 | §2.3.3        | Character case: compare case-insensitively, preserve case of data                                          | §2.5, §4.2           |
| RFC 1035 | §2.3.4        | Size limits: labels 63, names 255, UDP 512                                                                 | §1                   |
| RFC 1035 | §3.1          | Wire label encoding; high 2 bits of length octet zero; non-alphabetic octets match exactly                 | §2.1, §2.3, §2.5     |
| RFC 1035 | §3.2.2–§3.2.5 | TYPE / QTYPE / CLASS / QCLASS code points                                                                  | §1.2                 |
| RFC 1035 | §3.3.13       | SOA RDATA field layout (only needed for the optional synthetic SOA)                                        | §4.3                 |
| RFC 1035 | §4.1          | Five-section message structure                                                                             | §1                   |
| RFC 1035 | §4.1.1        | Header: every field, flag, opcode, and RCODE                                                               | §1.1, §3, §4.1       |
| RFC 1035 | §4.1.2        | Question section format                                                                                    | §1.2, §3.4           |
| RFC 1035 | §4.1.3        | Generic RR wire format                                                                                     | §1.3, §5.1           |
| RFC 1035 | §4.1.4        | Compression pointers; reserved label types; RDLENGTH counts compressed length                              | §2.2, §2.3           |
| RFC 1035 | §4.2.1        | UDP usage: 512-byte limit, TC on truncation, 2–5 s retransmission guidance                                 | §1, §7, §9.3         |
| RFC 1035 | §4.2.2        | TCP usage: 2-byte length prefix; connection-management recommendations                                     | §7                   |
| RFC 1035 | §5.2          | Suppress zone load on any master-file error (pattern reused for whitelist)                                 | §8.5                 |
| RFC 1035 | §6.1.2        | Swap-pointer zone reload pattern (reused for hot reload note)                                              | §8.6                 |
| RFC 1035 | §6.4          | Inverse queries optional; servers must at least return NOTIMP                                              | §3.1                 |
| RFC 1035 | §7.2          | Server-selection / batting-average guidance                                                                | §9.4                 |
| RFC 1035 | §7.3          | Response processing: match by ID _and_ question; discard mismatches                                        | §3.6, §9.1, §12 ph.3 |
| RFC 2181 | §3            | All statements binding despite absence of RFC 2119 keywords                                                | §11 #4               |
| RFC 2181 | §5            | RRSets; TTL uniformity; TC required when an RRSet cannot be fully included                                 | §3.6                 |
| RFC 2181 | §6.1          | Zone authority; AA semantics at zone cuts                                                                  | §4.1                 |
| RFC 2181 | §7.1–§7.2     | SOA placement in authority section; SOA TTL not necessarily zero                                           | §11 #1, #3           |
| RFC 2181 | §8            | TTL is unsigned, 0..2³¹−1; MSB-set values treated as zero                                                  | §1, §1.3             |
| RFC 2181 | §9            | TC bit semantics; client re-queries via TCP on TC=1                                                        | §1.1, §7, §9.1       |
| RFC 2181 | §10.1         | What may coexist with a CNAME at a name (background for QNAME chasing)                                     | §14 (QNAME)          |
| RFC 2181 | §11           | Any binary string is a legal label; implementations must not restrict                                      | §2.1, §8             |
| RFC 2308 | §1            | Terminology: NXDOMAIN, NODATA, QNAME-after-CNAME-chain, FORWARDER                                          | §1.1, §3.5, §14      |
| RFC 2308 | §2.1          | NXDOMAIN response types 1–4; RCODE alone distinguishes NXDOMAIN from referral                              | §4, §11 #5           |
| RFC 2308 | §2.1.1        | Legacy-resolver quirks; AA forcing as mitigation; prefer TYPE 2 when authoritative                         | §4.5                 |
| RFC 2308 | §3            | Authoritative servers MUST include SOA in authority on NXDOMAIN/NODATA                                     | §4.3                 |
| RFC 2308 | §4            | SOA MINIMUM redefined as the negative-response TTL                                                         | §4.3                 |
| RFC 2308 | §5            | Negative-answer caching rules; no-SOA responses SHOULD NOT be cached                                       | §4.3, §3.5           |
| RFC 2308 | §6            | Serving negative answers from a cache (out of scope; cited for completeness)                               | §0                   |
| RFC 2308 | §7.1          | SERVFAIL caching limits (≤ 5 min) if ever cached                                                           | §9.1                 |
| RFC 6891 | §5            | Extended/binary labels deprecated; MUST NOT generate or pass                                               | §2.2, §12 ph.1       |
| RFC 6891 | §6.1.1        | OPT basics: TYPE 41, additional section, one per message, respond-with-OPT rule, never cache/forward/store | §5.1, §5.4           |
| RFC 6891 | §6.1.2        | OPT wire format: CLASS = payload size; RDATA option triples                                                | §5.1, §5.4           |
| RFC 6891 | §6.1.3        | TTL field reuse: EXTENDED-RCODE, VERSION, BADVERS rule                                                     | §5.5, §1.1           |
| RFC 6891 | §6.1.4        | DO and Z flags                                                                                             | §5.4                 |
| RFC 6891 | §6.2.3        | Requestor payload size; <512 treated as 512                                                                | §5.3, §5.4           |
| RFC 6891 | §6.2.5        | Payload size selection guidance (4096 / 1280–1410 / 512)                                                   | §5.4                 |
| RFC 6891 | §6.2.6        | Middleboxes MUST NOT modify/delete OPT; MUST NOT cap UDP at 512                                            | §3.6, §5.2           |
| RFC 6891 | §7            | Transport: no OPT in → no OPT out; FORMERR cases; minimal response = header+question+OPT                   | §5.4–§5.6            |
| RFC 3597 | §3            | Transparency: unknown RDATA is opaque binary; preserve known RDATA exactly                                 | §3.6, §6             |
| RFC 3597 | §4            | No compression in non-well-known RDATA; decompression duties                                               | §6                   |
| RFC 3425 | §3            | Opcode 1 obsolete; servers SHOULD return NOTIMP for IQUERY                                                 | §3.1, §1.1           |
| RFC 9619 | §4            | OPCODE=0: QDCOUNT MUST NOT exceed 1; QDCOUNT>1 ⇒ FORMERR; middleboxes MUST NOT reject QDCOUNT=0            | §3.2, §3.3           |
| RFC 9619 | App. A.1      | Legitimate QDCOUNT=0 uses (cookies, AXFR continuation)                                                     | §3.3                 |

---

## 14. Glossary

| Term                 | Plain-language definition                                                                                                                                   | Formal definition                                     |
| -------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------- |
| AA                   | Header bit: the responder is an authority for the queried name                                                                                              | RFC 1035 §4.1.1                                       |
| Additional section   | Fourth message section: helper RRs related to the answer; also where OPT lives                                                                              | RFC 1035 §4.1; RFC 6891 §6.1.1                        |
| Answer section       | Second message section: RRs that directly answer the question                                                                                               | RFC 1035 §4.1                                         |
| Authoritative        | Holding complete, zone-derived data for a part of the name space (this proxy never is)                                                                      | RFC 1034 §2.4; RFC 2181 §6.1                          |
| Authority section    | Third message section: RRs pointing toward authority; carries the SOA in negative answers                                                                   | RFC 1035 §4.1; RFC 2308 §3                            |
| BADVERS              | Extended RCODE 16: the request's EDNS VERSION is not implemented by the responder                                                                           | RFC 6891 §6.1.3                                       |
| Compression pointer  | Two-octet `11`-prefixed reference replacing a name (suffix) with an offset to a prior occurrence                                                            | RFC 1035 §4.1.4                                       |
| DO bit               | "DNSSEC OK" flag in the OPT TTL field; pass-through only in this project                                                                                    | RFC 6891 §6.1.4                                       |
| EDNS(0)              | Backward-compatible extension mechanism adding payload-size negotiation, extended RCODEs, and flags via the OPT pseudo-RR                                   | RFC 6891                                              |
| FORMERR              | RCODE 1: the server could not interpret the query                                                                                                           | RFC 1035 §4.1.1                                       |
| Forwarder            | A name server used to resolve queries instead of the authoritative chain — this proxy's upstream role                                                       | RFC 2308 §1                                           |
| IQUERY               | Obsolete inverse-query opcode 1; must be answered NOTIMP                                                                                                    | RFC 1035 §6.4; RFC 3425 §3                            |
| Label                | One component of a domain name: a length octet (1–63) plus that many data octets; the root's label is empty                                                 | RFC 1034 §3.1; RFC 1035 §3.1                          |
| Message              | The single top-level DNS protocol unit: header + question + answer + authority + additional                                                                 | RFC 1035 §4.1                                         |
| NODATA               | Pseudo-RCODE (inferred, not on the wire): the name exists but has no records of the requested type — distinct from NXDOMAIN and not produced by this proxy  | RFC 2308 §1, §2.2                                     |
| NOTIMP               | RCODE 4: the requested kind of query is not supported                                                                                                       | RFC 1035 §4.1.1                                       |
| NXDOMAIN             | RCODE 3 ("Name Error"): the queried domain name does not exist; the blocking response                                                                       | RFC 1035 §4.1.1; RFC 2308 §1                          |
| Opcode               | 4-bit header field selecting the operation; only 0 (QUERY) is in scope                                                                                      | RFC 1035 §4.1.1                                       |
| OPT pseudo-RR        | TYPE-41 meta-record in the additional section carrying EDNS control data; not real DNS data; never cached or stored                                         | RFC 6891 §6.1.1                                       |
| Pseudo-RR / meta-RR  | A record that carries transaction control information rather than name-space data (OPT)                                                                     | RFC 6891 §6.1.1                                       |
| QDCOUNT              | Header count of question entries; ≤ 1 for OPCODE 0                                                                                                          | RFC 1035 §4.1.1; RFC 9619 §4                          |
| QNAME                | The queried domain name in the question section (RFC 2308 extends the term to the end of a CNAME chain; this project uses the plain question-section sense) | RFC 1035 §4.1.2; RFC 2308 §1                          |
| QTYPE / QCLASS       | 16-bit question fields: supersets of RR TYPE and CLASS codes                                                                                                | RFC 1035 §3.2.3, §3.2.5                               |
| Question section     | First section after the header: QNAME + QTYPE + QCLASS describing what is asked                                                                             | RFC 1035 §4.1.2                                       |
| RA / RD              | Recursion Available (response) / Recursion Desired (query, copied to response) header bits                                                                  | RFC 1035 §4.1.1                                       |
| RCODE                | 4-bit header response code; extensible to 12 bits via OPT                                                                                                   | RFC 1035 §4.1.1; RFC 6891 §6.1.3                      |
| Resolver             | The client-side agent that sends queries and interprets responses; the proxy's clients are resolvers (usually stubs)                                        | RFC 1034 §2.4                                         |
| Resource record (RR) | One unit of named data: NAME, TYPE, CLASS, TTL, RDLENGTH, RDATA                                                                                             | RFC 1034 §3.6; RFC 1035 §4.1.3                        |
| RRSet                | All RRs sharing name, class, and type; transmitted whole or with TC set                                                                                     | RFC 2181 §5                                           |
| SERVFAIL             | RCODE 2: the server was unable to process the query due to its own problem (used when the upstream is unreachable)                                          | RFC 1035 §4.1.1                                       |
| SOA                  | Start-of-authority RR (TYPE 6) describing a zone; its MINIMUM field is the negative-caching TTL                                                             | RFC 1035 §3.3.13; RFC 2308 §4                         |
| Stub resolver        | A minimal resolver that delegates all resolution to a recursive server — the proxy's typical client                                                         | RFC 1034 §5.3.1                                       |
| TC                   | Truncation header bit; triggers client retry over TCP                                                                                                       | RFC 1035 §4.1.1; RFC 2181 §9                          |
| TTL                  | Seconds an RR may be cached; unsigned 0..2³¹−1                                                                                                              | RFC 1035 §4.1.3; RFC 2181 §8                          |
| Upstream resolver    | The recursive server (e.g., 8.8.8.8) to which the proxy forwards whitelisted queries                                                                        | (project term; role per RFC 2308 §1 FORWARDER target) |
| Zone                 | A contiguous, separately administered region of the name tree (out of scope: the proxy holds none)                                                          | RFC 1034 §4.2; RFC 2181 §6                            |

---

## 15. CNAME Targets of Allowed Names — Dynamic Allowlisting (phase 5b)

### 15.1 The scenario

`foo.com` is whitelisted. The client queries `A foo.com`; the proxy forwards it; the upstream
answers that `foo.com` is an alias: the answer section contains
`foo.com CNAME bar.com` (possibly a chain `foo.com CNAME baz.net`, `baz.net CNAME bar.com`).
`bar.com` is not in the static whitelist. If the client (or another local client) later queries
`bar.com` directly, a static-only proxy answers NXDOMAIN for a name the user's policy clearly
intended to allow — `bar.com` is reachable only _because_ `foo.com` points at it.

### 15.2 When the problem actually bites (important scoping fact)

In the dominant deployment — stub-resolver clients behind a **recursive** upstream — the
follow-up query for `bar.com` usually never happens. A name server that finds a CNAME and a
non-CNAME QTYPE includes the CNAME RR in the response, restarts the query at the canonical name,
and (when recursive service is in effect) returns the CNAME chain _and_ the final answer RRs in
one response (RFC 1034 §3.6.2, §4.3.2 step 3.a; RFC 2308 §1 notes the chain is returned in
order). The client gets `bar.com`'s addresses without ever asking for `bar.com`, and the
byte-transparent relay of §3.6 already handles this perfectly.

Direct queries for the canonical name do occur with: (a) caching clients re-validating after the
final RRSet's TTL expires before the CNAME's (RRs in a chain may carry different TTLs —
RFC 2181 §5.2 binds TTLs only _within_ one RRSet); (b) DNSSEC-validating or otherwise paranoid
clients re-querying the target per RFC 2181 §5.4.1 (authoritative data for the alias is the CNAME
RR only; the rest of the chain may be cache-derived, so clients seeking authoritative answers
should query again using the canonical name); (c) applications that extract the canonical name
and resolve it themselves; (d) chains the upstream could not finish in one response. So the
feature is **conditionally necessary**: correct deployments hit it rarely, but when they hit it
the failure (spurious NXDOMAIN) is confusing and intermittent — which justifies specifying it.

### 15.3 Configuration gate (default: disabled)

This feature MUST be controlled by configuration (CLI flag or config file — same mechanism as
the rest of §10 phase 8; suggested name `cname-dynamic-allow`, boolean, **default `false`**).
Rationale, given the target deployment (a single end-user workstation behind a recursive
upstream): §15.2 shows the follow-up query for the canonical name usually never happens — the
one response the proxy relays already carries the chain _and_ the final addresses — so the
common case gains nothing from the feature while still paying its costs (§15.5): answer-section
parsing on the hot relay path, mutable expiring state, and the trust-amplification surface.
Operating model: run disabled; if a whitelisted site intermittently fails with the §15.2(a)–(d)
symptom (direct queries for a CNAME target answered NXDOMAIN — visible in logs as blocks of
names the user never typed, immediately after an allowed CNAME-bearing answer), enable the flag
and restart.

Behavior when disabled: the relay path performs **no** answer-section inspection (full §3.6
byte-opacity, §6's no-dispatch-table property fully intact), no dynamic table is allocated, and
the §3.5 decision is static-only. Behavior when enabled: §15.4. The flag is read at startup
only; runtime toggling is out of scope (same posture as §8.6 hot reload).

### 15.4 Mechanism (when enabled)

Maintain a **dynamic allowlist**: a mutable map `canonical-name (normalized, §2.5) → expiry
timestamp`, separate from the immutable static structures of §8.4.

Learning (on the relay path, §3.6, for responses to queries that were _allowed_):

1. Applies only when the response is about to be relayed to a client (never learn from blocked
   traffic — blocked queries are never forwarded, so no response exists to learn from).
2. Parse the answer section RRs with the generic frame (§1.3). For each RR with TYPE = 5 (CNAME):
   decode its RDATA as a single wire-format name using the §2.3 parser — CNAME is a "well-known"
   RFC 1035 type, so its RDATA **may legally arrive compressed** and the parser must follow
   pointers here (RFC 1035 §3.3 allows compression of domain names in the RDATA of the standard
   RRs; RFC 3597 §4 obliges receivers to decompress well-known-type RDATA).
3. **Chain-link validation (mandatory):** accept a CNAME RR only if its owner NAME equals the
   query's QNAME or equals a canonical name already accepted from an earlier CNAME RR in this
   same response (the in-order chain shape of RFC 2308 §1). A CNAME RR whose owner links to
   nothing in the chain is unrelated data and MUST NOT seed the allowlist — without this check,
   any response to any allowed query could smuggle in arbitrary allow entries.
4. For each accepted target: insert/refresh `target → now + min(TTL_of_that_CNAME_RR, cap)`.
   The CNAME RR's own TTL is the natural bound — it is precisely how long the alias relationship
   may be believed (RFC 1035 §4.1.3). Apply a configurable cap (suggested default 1 hour;
   RFC 2308 §5's observation that negative/derived state beyond a few hours is problematic
   generalizes well) and a small floor (suggested 5 s) so TTL=0 chains (use-once semantics,
   RFC 1035 §4.1.3) still survive the client's immediate follow-up.
5. Learn every intermediate target in a chain, not just the last one.

Matching (§3.5 / §8.7): allow if static-match OR (`name` in dynamic table AND not expired).
Expired entries are removed lazily on lookup plus an occasional sweep; the table is bounded in
practice by (whitelist size × average chain length), but enforce a hard cap (e.g., 10k entries,
LRU eviction) against pathological upstreams.

Dynamic entries are **exact-match only** — the alias relationship attested by the upstream is for
that one name; do not grant subdomain/suffix semantics to learned entries.

Persistence: none. The table is in-memory only and empties on restart; the first post-restart
query for `foo.com` repopulates it before any client can need `bar.com` (learning happens while
relaying the very response that teaches the client about `bar.com`, so there is no startup race
for well-behaved clients).

### 15.5 Costs, risks, and open edges (why this is not "small")

- **Breaks pure opacity.** The relay must now parse answer-section RRs (with compressed-name
  RDATA) instead of treating responses as bytes — the first place the §6 "no dispatch table"
  property is narrowed. Relayed bytes are still never modified.
- **Introduces expiring mutable state** into an otherwise stateless data path (the only prior
  state was the §9.2 pending-ID table): expiry, capacity, eviction, and (if the pipeline is
  concurrent) synchronized access all become test surface.
- **Trust amplification.** The dynamic allowlist trusts unauthenticated upstream responses (and,
  transitively, whoever controls the DNS of any whitelisted domain): a compromised or malicious
  whitelisted zone can CNAME itself to anything and thereby open the proxy to that target for
  TTL seconds. Chain-link validation (15.4.3) blocks third-party smuggling but cannot block the
  legitimately-asked zone itself. This is inherent: the policy "allow what allowed names point
  at" delegates that much authority by definition. DNSSEC validation would harden it and is out
  of scope (§0).
- **It is the allow-side mirror of a known blocklist technique.** Blockers inspect CNAME chains
  so a tracker hiding behind `cdn.firstparty.com CNAME tracker.evil.net` gets blocked
  ("CNAME cloaking" is the evasion; "CNAME uncloaking" / "deep CNAME inspection" the
  countermeasure). The same inspection machinery here grants rather than denies, with the
  symmetric risk profile noted above.
- **Generalization deliberately excluded:** MX, SRV, NS, and SVCB/HTTPS RDATA also name hosts
  (often off-domain) that clients subsequently resolve; the same learning pattern would apply
  per-type. Phase 5b handles CNAME only — it is the only type where the _same name's_ resolution
  is being continued; the others start new resolutions and belong, if ever, to a later phase.
- **DNAME (TYPE 39) is not handled**: a DNAME aliases an entire subtree and upstreams typically
  synthesize the corresponding CNAMEs, which 15.3 then learns; raw DNAME RRs are relayed opaquely
  (§6) and not learned.

### 15.6 Acceptance criteria (phase 5b)

- **Default-off:** start with no `cname-dynamic-allow` setting. Static whitelist contains only
  `foo.test`; upstream answers `A foo.test` with `foo.test CNAME bar.test` +
  `bar.test A 192.0.2.1`. Expected: response relayed byte-identical; an immediate direct query
  `A bar.test` is **NXDOMAIN** (nothing was learned); `--help`/docs state the default as
  disabled.
- **Explicit-off equals absent:** same run with `cname-dynamic-allow = false`. Expected:
  behavior identical to the default-off case.
- Static whitelist contains only `foo.test`, feature **enabled**. Upstream answers `A foo.test`
  with `foo.test CNAME bar.test` + `bar.test A 192.0.2.1` (CNAME TTL 60). Expected: response
  relayed byte-identical; an immediate direct query `A bar.test` is forwarded upstream (not
  NXDOMAIN); the same direct query 61+ s later (no intervening refresh) is NXDOMAIN again.
- (The remaining cases assume the feature enabled.) Chain `foo.test CNAME a.test`, `a.test CNAME b.test`, `b.test A …`. Expected: both `a.test`
  and `b.test` learned.
- Upstream answer to `A foo.test` additionally contains the unrelated RR
  `evil.test CNAME attacker.test`. Expected: `attacker.test` is NOT learned (chain-link
  validation), and the response is still relayed unmodified.
- A response whose CNAME RDATA uses a compression pointer back into the question. Expected:
  target decoded correctly via the §2.3 parser; entry learned under the decompressed,
  normalized name.
- Restart the proxy after learning. Expected: direct `A bar.test` is NXDOMAIN until `foo.test`
  is resolved again (no persistence).

### 15.7 Index and glossary additions

| RFC      | Section       | One-line description                                                                    | Used in doc § |
| -------- | ------------- | --------------------------------------------------------------------------------------- | ------------- |
| RFC 1034 | §3.6.2        | CNAME semantics; servers restart the query at the canonical name                        | §15.2         |
| RFC 1034 | §4.3.2 (3.a)  | Algorithm step: copy CNAME into answer, continue at canonical name                      | §15.2         |
| RFC 1035 | §3.3 / §3.3.1 | CNAME RDATA is a domain name; standard-RR RDATA names may be compressed                 | §15.4         |
| RFC 2181 | §5.4.1        | Only the CNAME RR is necessarily authoritative; clients may re-query the canonical name | §15.2         |
| RFC 2308 | §1            | QNAME-after-chain definition; chains returned in order                                  | §15.4         |

Glossary: **Alias** — the owner name of a CNAME RR (RFC 2181 §10.1.1). **Canonical name** — the
RDATA value of a CNAME RR; the "real" name the alias designates (RFC 1034 §3.6.2).
**CNAME chasing** — following a CNAME (chain) to its end, restarting resolution at each canonical
name (RFC 1034 §4.3.2 step 3.a). **CNAME cloaking / uncloaking** — (industry terms, not RFC)
hiding a third-party name behind a first-party CNAME / inspecting chains to apply policy to the
hidden targets; §15 is the allow-side analogue. **Dynamic allowlist** — this project's
TTL-bounded, in-memory set of learned canonical names (§15.4).

_End of Master Reference Document._
