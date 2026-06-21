# Taskfile Improvements and Documentation

**Date**: 2026-06-20
**Status**: Completed

## Overview

Added several new tasks to `Taskfile.yaml` to support building a static binary, Docker
workflows, and running the binary with CLI arguments. Created a full set of user-facing
documentation: a `README.md` rewrite, an installation guide, and TOCs for all large
documents in `docs/`.

## Key Decisions

- **`build-static` copies to `./bin/white-list-dns-static`** (not `white-list-dns`) to
  distinguish it from the dynamically-linked dev build — user's choice, made during the
  session.
- **`build` also copies to `./bin/`** — consistent with `build-static`; `clean` removes
  `./bin/` entirely alongside `cabal clean`.
- **`docker-run` does not depend on `docker-build`** — intentional: the image may already
  exist (pulled from a registry); forcing a rebuild on every run would be wrong.
- **`run` uses `cabal run exe:white-list-dns -- {{.CLI_ARGS}}`** — the double `--`
  correctly threads Task's `CLI_ARGS` through cabal's own `--` separator to the
  executable.
- **`Dockerfile` uses Alpine/musl + multi-stage build** (`scratch` final image) to
  produce a fully static binary with no glibc dependency. `ghcup` installs GHC inside
  the builder stage.
- **`/etc/white-list-dns/`** chosen as the config directory — consistent with standard
  Linux service layout (e.g. `/etc/nginx`, `/etc/unbound`).
- **`whitelist` path in config is relative to CWD, not the config file** — discovered by
  reading `DNS.Config` source (`src/DNS/Config.hs:172`); documented prominently in both
  the README and the installation guide.
- **TOCs added only to documents ≥ ~150 lines** — `README.md` (159 lines) was left
  without a TOC as it is short enough to scan; all three `docs/` files received one.

## Technical Details

- **New files**: `Dockerfile`, `.dockerignore`, `docs/installation-guide.md`
- **Modified files**: `Taskfile.yaml`, `README.md`, `docs/dns-whitelist-master-document-prompt.md`,
  `docs/dns-whitelist-proxy-master-reference.md`
- **`etc/` directory**: created by the user during the session (not committed); contains
  `whitelist.conf` (port 15353, absolute-path-free — whitelist path is `./whitelist.txt`)
  and `whitelist.txt`. Used for local dev runs.
- **Verified working**: `cabal run exe:white-list-dns -- --config ./etc/whitelist.conf --whitelist ./etc/whitelist.txt`
  with `dig @127.0.0.1 -p 15353 google.com A +short` returning a real answer.
- **Static binary caveat**: `-optl-static -optl-pthread` works against glibc but is
  fragile for `network` (uses `getaddrinfo`); Alpine/musl via Docker is the robust path.

## Current State

- All Taskfile tasks working: `build`, `build-static`, `run`, `docker-build`, `docker-run`, `clean`, `fmt`
- `README.md` fully rewritten with all sections
- `docs/installation-guide.md` created with 11 steps + prerequisites + troubleshooting
- TOCs added to `docs/installation-guide.md`, `docs/dns-whitelist-master-document-prompt.md`,
  `docs/dns-whitelist-proxy-master-reference.md`
- None of the above is committed yet (per project convention — commits on explicit request)

## Follow-up / TODO

- [ ] Commit all changes (run `/commitmsg` when ready)
- [ ] Update `etc/whitelist.conf` to use an absolute path for `whitelist` to avoid the
      CWD-relative gotcha in production-like local runs
