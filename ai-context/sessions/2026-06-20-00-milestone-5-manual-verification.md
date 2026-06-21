# Milestone 5 — Manual Verification & Whitelist Example File

**Date**: 2026-06-20
**Status**: Completed

## Overview

Followed up on the Milestone 5 implementation (`2026-06-19-00-milestone-5-plan.md`)
with the manual end-to-end verification step that plan's Step 7 called for, plus
one small documentation gap it left open: there was no shipped example
whitelist file to pair with `docs/white-list-dns.conf.example`, only an
example config. Added `docs/whitelist.txt.example` containing the three
names that were hard-coded directly in `DNS.Whitelist`'s source through
Milestone 4 (`example.com`, `google.com`, `haskell.org`), then used it as
the actual whitelist for a real-binary, real-`dig` verification run on a
non-privileged port.

## Key Decisions

- **`docs/whitelist.txt.example` documents the pre-Milestone-5 hard-coded
  entries**, not arbitrary placeholder names — keeps the example
  traceable to a known-correct prior state rather than inventing new
  domains with no history.
- **Verification ran on port 15353** (the milestone 1-4 hardcoded port),
  set via `port = 15353` in the test config file — avoids needing root/
  `CAP_NET_BIND_SERVICE` for a manual check, consistent with how prior
  milestones' manual verification was done.
- **Restart-to-apply was tested by editing the whitelist file while the
  server was still running**, confirming the _old_ state still applies
  (no hot-reload), then restarting and confirming the _new_ state takes
  over — this distinguishes "config didn't reload" from "config never
  loaded the change at all," which a restart-only test wouldn't catch.

## Technical Details

- Test fixture lived in `/tmp/wld-verify/` (config file pointing at a
  copy of `docs/whitelist.txt.example`, port 15353, upstreams
  8.8.8.8/1.1.1.1) — removed after the run, nothing persisted to the repo
  from this directory.
- Server started via `nohup <binary> --config ... & disown`, queried with
  `dig @127.0.0.1 -p 15353 <name> +noall +comment`, distinguishing
  "forwarded to real upstream" (the `ra` flag present, real NOERROR/
  NXDOMAIN from the resolver) from "proxy-synthesized NXDOMAIN" (no `ra`
  flag) — same diagnostic signal used in the prior Milestone 5 session.
- `pkill -f "white-list-dns --config /tmp/wld-verify"` reliably stops the
  background server even though the compound `pkill; sleep; ps` command
  itself reports a misleading "Exit code 144" in this sandbox (a job-
  control artifact, not a real failure) — confirmed each time via a
  separate `ps aux` call.

## Current State

- `cabal build all`: clean.
- Manual verification (real binary, real `dig`, port 15353):

  | Step | Query             | Whitelist state                                      | Expected                            | Observed (header flags / status)  | Result  |
  | ---- | ----------------- | ---------------------------------------------------- | ----------------------------------- | --------------------------------- | ------- |
  | 1    | `example.com`     | Initial (`example.com`, `google.com`, `haskell.org`) | Forwarded, resolves                 | NOERROR, answers returned         | ✅ Pass |
  | 2    | `notallowed.test` | Initial                                              | Proxy NXDOMAIN, no upstream contact | NXDOMAIN, flags `qr rd` (no `ra`) | ✅ Pass |
  | 3    | `google.com`      | Initial                                              | Forwarded, resolves                 | NOERROR, `ra` flag present        | ✅ Pass |
  | 4    | `facebook.com`    | Initial (not yet added)                              | Proxy NXDOMAIN                      | NXDOMAIN, no `ra`                 | ✅ Pass |
  | 5    | `facebook.com`    | Edited on disk (added) — **server not restarted**    | Still NXDOMAIN (no hot-reload)      | NXDOMAIN, no `ra`                 | ✅ Pass |
  | 6    | `google.com`      | Edited on disk (removed) — **server not restarted**  | Still resolves (no hot-reload)      | NOERROR, `ra` present             | ✅ Pass |
  | 7    | `facebook.com`    | After server restart                                 | Now resolves                        | NOERROR, `ra` present             | ✅ Pass |
  | 8    | `google.com`      | After server restart                                 | Now NXDOMAIN                        | NXDOMAIN, no `ra`                 | ✅ Pass |
  | 9    | `example.com`     | After server restart                                 | Still resolves                      | NOERROR, `ra ad`                  | ✅ Pass |
  | 10   | `haskell.org`     | After server restart                                 | Still resolves                      | NOERROR, `ra ad`                  | ✅ Pass |

  Confirms the full Milestone 5 contract end-to-end: config-driven
  port/upstreams work, the whitelist file controls forwarding vs.
  proxy-synthesized NXDOMAIN, and changes only take effect after a
  restart — matching the documented systemd `Restart=on-failure`-only
  posture (`docs/white-list-dns.service`).
- Test fixture directory and server process cleaned up after the run;
  no leftover processes or temp files.

## Follow-up / TODO

None — this closes out Milestone 5's Step 7 (manual verification) and
Step 8 (documentation) loose end. No commit has been made yet for any
Milestone 5 work; per project convention, commits happen only when
explicitly requested.
