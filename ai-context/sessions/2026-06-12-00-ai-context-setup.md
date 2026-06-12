# AI Context Setup and Project Scaffolding

**Date**: 2026-06-12
**Status**: Completed

## Overview

Populated the `ai-context/` directory templates for the `white-list-dns` project and
restructured the Cabal file. The project is a whitelist DNS proxy written in Haskell,
with its protocol specification already fully documented in `docs/dns-whitelist-proxy-master-reference.md`.
No implementation code was written; this session focused entirely on AI context and build scaffolding.

## Key Decisions

- **Tech stack confirmed**: Haskell (GHC 9.10.3, GHC2024, Cabal 3.x, Nix/devenv); the master
  reference deferred the choice but the project structure made it unambiguous.
- **Target platform**: Linux initially; Windows cross-compilation deferred to a later phase.
- **Cabal structure**: `library` (`src/`), `executable` (`app/`), `test-suite` (`test/`).
  The library stanza has no exposed modules yet — to be populated phase by phase.
- **Test libraries**: `tasty` + `tasty-hunit` (unit tests) + `tasty-quickcheck` (property tests).
- **`date -I` convention**: all dated files in `ai-context/` must be named using the output of
  `date -I` run immediately before file creation, not from conversation context.
- **`dprint fmt`**: required after writing or editing any `.md` or `.yaml`/`.yml` file.
- **`git config` for Signed-off-by**: commit signature must use `git config user.name` /
  `git config user.email`, never guessed or hard-coded.
- **Preferred CLI tools**: `fd`, `ag`, `eza`, `bat` over their traditional equivalents;
  documented in `CLAUDE.md` and added to `devenv.nix` so they are available to all contributors.

## Technical Details

- `ai-context/architecture/01-domain-explanation.md` — filled in with purpose, key DNS
  concepts glossary, data flow diagram, phase status table, and tech stack.
- `ai-context/architecture/00-architecture-index.md` — added pointer to master reference doc.
- `ai-context/guidelines/HASKELL_GUIDELINES.md` — new file: module layout (one module per
  phase), library choices (`ByteString`, `Builder`, `network`, `async`/`stm`), byte parsing
  patterns, test framework, error handling conventions.
- `ai-context/CLAUDE.md` — added: Haskell guidelines pointer, `dprint fmt` rule, `git config`
  for Signed-off-by, `date -I` convention.
- `ai-context/guidelines/DEVELOPMENT_PROCESS.md` — added `date -I` note to File Naming
  section and `dprint fmt` to the during-implementation checklist.
- `ai-context/0-index.md` — added date convention section next to `sessions/` and `til/`
  naming descriptions.
- `white-list-dns.cabal` — added `library` stanza, updated `executable` to depend on it,
  updated `test-suite` with tasty dependencies.
- `Taskfile.yaml` — new file with `clean`, `build`, `test`, `run`, `fmt` tasks.
- `devenv.nix` — added `fourmolu`, `fd`, `silver-searcher` (`ag`), `eza`, `bat` to `packages`.
- `fourmolu.yaml` — added by user with style preferences.
- `ai-context/CLAUDE.md` — added Preferred CLI Tools section.

## Current State

- `ai-context/` is fully documented and ready for implementation sessions.
- Cabal file, `Taskfile.yaml`, `devenv.nix`, and `fourmolu.yaml` are all in place.
- `src/` directory created; `cabal clean/build/test/run` all pass.
- No Haskell implementation code exists yet; `app/Main.hs` and `test/Main.hs` are stubs.

## Follow-up / TODO

- [ ] Begin phase 1: `DNS.Parser` module with the §2.3 name-parsing algorithm
- [ ] Add `tasty`, `tasty-hunit`, `tasty-quickcheck` to `devenv.nix` if not resolved
      automatically by Cabal
