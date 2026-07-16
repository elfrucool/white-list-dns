# Haskell Cross-Compilation for Windows Research

## Project Context

This research document analyzes cross-compilation options for the **white-list-dns** project - a whitelist-filtering DNS proxy written in Haskell. The project targets GHC 9.10 and uses Cabal 3.0+ for build management. It's a network service that:

- Listens for DNS queries on UDP/TCP port 53 (or alternative ports)
- Filters queries against a whitelist file
- Forwards whitelisted queries to upstream resolvers
- Returns NXDOMAIN for non-whitelisted domains
- Uses pure Haskell dependencies (network, bytestring, async, stm, optparse-applicative)

**Current build system**: Cabal with static linking support via `-optl-static -optl-pthread`

## Cross-Compilation Landscape: Current State (2024-2025)

### Executive Summary

Cross-compiling Haskell for Windows remains **challenging and experimental**. While the ecosystem is improving with new tools like `ghc-toolchain`, there is no straightforward, production-ready solution for most projects. The main approaches are:

1. **Native cross-compilation** (experimental, complex)
2. **Wine-based compilation** (most practical currently)
3. **Docker/Container approaches** (reliable but heavy)
4. **Future ghc-toolchain** (promising but not ready)

### 1. Native Cross-Compilation Status

#### Current Challenges

- **GHC 9.x issues**: Cross-compilation from Linux to Windows is broken in GHC 9.x due to stage1 using local RTS headers instead of system ones (Issue #18143)
- **Toolchain complexity**: Requires building GHC from source as a cross-compiler
- **Template Haskell**: Requires emulation infrastructure (Wine) for TH code execution
- **C library dependencies**: Complex when dependencies require C compilers or C library bindings

#### Technical Requirements

```bash
# Required toolchain components
- MinGW-w64 >= 5 (for Windows target)
- Cross-compiled GHC (built from source)
- Target-specific runtime system and libraries
- Wine (for Template Haskell support)
```

#### Current Status by GHC Version

- **GHC 8.x**: Partially works with significant patches (see NixOS/nixpkgs PR #132199)
- **GHC 9.x**: Broken due to RTS header issues (Issue #18143)
- **GHC 9.10**: Introduces `ghc-toolchain` but not enabled by default

### 2. Wine-Based Compilation (Most Practical)

#### Overview

This approach involves running Windows GHC and Cabal under Wine to build Windows binaries from Linux.

#### Advantages

- **Works today**: Proven solution for pure Haskell projects
- **Template Haskell support**: Native Windows GHC handles TH correctly
- **Reliable**: Uses standard Windows toolchain
- **Minimal setup**: Once Wine environment is configured

#### Disadvantages

- **Performance**: Slower than native compilation
- **Complexity**: Requires Wine setup and Windows toolchain installation
- **Dependencies**: C library dependencies become very fiddly

#### Implementation Example

Based on [cross-compile-hs-wine](https://git.usebox.net/cross-compile-hs-wine/):

```bash
# Required components in Wine
- Cabal for Windows
- GHC for Windows  
- MinGW-w64 (Windows port of GCC)
- pkg-config-lite
# Optional: C libraries like SDL2 for projects with C dependencies
```

### 3. Docker/Container Approaches

#### Overview

Use containers to provide either:

- Windows build environment (Windows containers)
- Linux environment with cross-compilation toolchain

#### Advantages

- **Reproducible**: Containerized build environment
- **Isolated**: No host system pollution
- **Scalable**: Easy to integrate into CI/CD

#### Disadvantages

- **Heavy**: Large container images
- **Complex**: Requires container orchestration
- **Windows containers**: Require Windows host or special setup

### 4. Future: ghc-toolchain (GHC 9.10+)

#### Overview

New tool being introduced in GHC 9.10 to simplify cross-compilation toolchain configuration.

#### Current Status

- **GHC 9.10**: Shipped and validated but not enabled by default
- **Goal**: Runtime-retargetable GHC (`ghc --target=x86_64-w64-mingw32`)
- **Validation**: Comparing outputs with existing configure scripts

#### Future Workflow (Planned)

```bash
# Configure toolchain once
ghc-toolchain --triple=x86_64-w64-mingw32

# Use multiple times
ghc --target=x86_64-w64-mingw32 MyProgram.hs
```

#### Open Questions

- How will runtime system and core libraries be provided for multiple targets?
- How will this integrate with ghcup installation story?
- How will cabal handle multiple targets?
- Template Haskell support under runtime retargetability

## Cabal Configuration for Cross-Compilation

### Current Cabal Support

Cabal 3.x has some cross-compilation support but it's **not user-friendly**:

```cabal
-- cabal.project example (complex)
package zlib
  program-options
    ghc-options: -fllvmng
    hsc2hs-options: --cross-compile
  
  program-locations
    gcc-location: armv7-linux-androideabi-clang
    ghc-location: armv7-linux-androideabi-ghc
    ghc-pkg-location: armv7-linux-androideabi-ghc-pkg
    hsc2hs-location: armv7-linux-androideabi-hsc2hs
    ld-location: armv7-linux-androideabi-ld

all-packages
  configure-options: "--host=armv7-linux-androideabi"
  ghc-options: -fllvmng -fast-llvm -fPIC
  hsc2hs-options: --cross-compile
```

### Issues with Current Cabal Support

1. **Program options don't propagate**: `--with-hsc2hs` and options only apply to local packages, not dependencies (Issue #4939)
2. **Complex configuration**: Requires extensive per-package configuration
3. **No simple `--host` flag**: Must configure everything manually

### Windows-Specific Cabal Configuration

For native Windows builds (not cross-compilation), Cabal requires:

```cabal
-- Global cabal config for Windows
installdir: <ghcup-install-dir>
extra-include-dirs: <msys-dir>\<environment>\include
extra-lib-dirs: <msys-dir>\<environment>\lib
extra-prog-path: <msys-dir>\<environment>\bin <msys-dir>\usr\bin
```

Where:

- `<msys-dir>`: MSYS2 installation directory (usually `C:\msys64`)
- `<environment>`: MINGW64 or CLANG64 (depending on GHC version)

## Project-Specific Analysis for white-list-dns

### Compatibility Assessment

**Good news**: The white-list-dns project is well-suited for cross-compilation attempts:

#### ✅ Advantages

1. **Pure Haskell dependencies**: All dependencies are pure Haskell packages
   - `network`, `bytestring`, `async`, `stm`, `optparse-applicative`
   - No C library bindings or foreign function interfaces
2. **Simple I/O**: Uses standard Haskell I/O, no platform-specific code
3. **Network-only**: No GUI, filesystem, or system-specific dependencies
4. **GHC 9.10 target**: Aligns with future ghc-toolchain improvements

#### ⚠️ Potential Issues

1. **Network package**: May have platform-specific optimizations
2. **Runtime system**: Depends on GHC RTS for networking and threading
3. **Static linking**: Current `-optl-static -optl-pthread` flags may need adjustment

### Required Code Changes

**Likely minimal to no changes needed** for pure Haskell cross-compilation:

```haskell
-- No special pragmas should be needed
-- Current code should work as-is for pure Haskell approach

-- Only potential changes might be:
-- 1. CPP guards for platform-specific behavior (if any)
-- 2. Conditional compilation for Windows-specific optimizations
```

### Cabal File Considerations

The current `white-list-dns.cabal` file should work without modifications:

```cabal
-- Current file is cross-compilation friendly:
cabal-version: 3.0
name: white-list-dns
version: 0.1.0.0

-- No platform-specific dependencies or build tools
-- All dependencies are pure Haskell packages
```

No Windows-specific section should be needed unless we add Windows-specific features later.

## Recommended Approaches (Ranked by Practicality)

### 1. Wine-Based Compilation (Recommended for Now)

**Best choice for immediate production use**

#### Setup Process

```bash
# 1. Install Wine
sudo apt install wine

# 2. Install GHCup in Wine
wine ghcup install ghc cabal

# 3. Install MinGW-w64 in Wine (via MSYS2)
# Follow GHCup's MSYS2 setup instructions

# 4. Build project
wine cabal build --enable-executable-static
```

#### Integration with Current Build System

```yaml
# Add to Taskfile.yaml
tasks:
  build-windows:
    desc: Build Windows binary using Wine
    cmds:
      - wine cabal build --enable-executable-static
      - mkdir -p ./bin
      - cp "C:/users/$(whoami)/.cabal/bin/white-list-dns.exe" ./bin/
```

### 2. Nix-Based Cross-Compilation (Advanced)

**For users comfortable with Nix**

```nix
# flake.nix addition
{
  crossSystems.mingwW64 = {
    config = "x86_64-w64-mingw32";
  };
  
  packages.x86_64-linux.white-list-dns-windows = 
    pkgsCross.mingwW64.haskellPackages.white-list-dns;
}
```

### 3. Future ghc-toolchain (Watch for GHC 9.10+)

**Monitor for production readiness**

- Target: GHC 9.12+ for stable ghc-toolchain support
- Watch for: Cabal integration improvements
- Expected workflow: `ghc-toolchain --triple=x86_64-w64-mingw32`

## Implementation Roadmap

### Phase 1: Immediate (Wine Approach)

1. **Set up Wine environment**
   - Install Wine and configure
   - Install GHCup in Wine
   - Install MSYS2/MinGW toolchain

2. **Test cross-compilation**
   - Build white-list-dns under Wine
   - Test Windows binary functionality
   - Optimize build process

3. **Integrate with build system**
   - Add Windows build task to Taskfile.yaml
   - Set up CI/CD pipeline for Windows builds
   - Document the process

### Phase 2: Monitor Ecosystem

1. **Track ghc-toolchain development**
   - Monitor GHC 9.10+ releases
   - Test ghc-toolchain when stable
   - Evaluate Cabal integration improvements

2. **Evaluate native cross-compilation**
   - Test when GHC issues are resolved
   - Compare performance vs Wine approach
   - Assess production readiness

### Phase 3: Future Migration

1. **Migrate to ghc-toolchain** (when ready)
2. **Optimize for multiple targets**
3. **Simplify build process**

## Appendix: LLVM-Backend Cross-Compilation (Explored, Not Adopted)

**Date explored**: 2026-06-24
**Conclusion**: Does not change the recommended approach. Wine-based compilation
(above) remains the plan.

### The idea

Instead of running native Windows GHC under Wine, could we compile Haskell to
LLVM IR on Linux and then cross-compile that IR to a Windows target — the way
LLVM-based toolchains let you retarget bitcode for other platforms?

### Why it doesn't work as a shortcut

GHC's `-fllvm` flag does not produce a target-agnostic intermediate
representation. It only swaps GHC's final codegen step — Cmm → LLVM IR → `opt`
→ `llc` → object code — in place of GHC's native code generator (NCG). The
LLVM IR it emits already bakes in target-specific assumptions from the GHC
that produced it: GHC's custom calling convention (`ghccc`), word size, and
platform ABI. IR emitted by a Linux-targeting GHC cannot be redirected to
`x86_64-w64-mingw32` with `llc -target`; to get IR that actually targets
Windows, GHC itself still has to be **built as a cross-compiler** for that
triple, with its RTS and boot libraries (`base`, `network`, `Win32`, etc.)
built for Windows. The LLVM IR is a side effect of that cross-compiled GHC,
not a substitute for building one.

So this is not a third path distinct from "native cross-compilation" — it's a
variant of it, using LLVM as the codegen backend instead of NCG.

### Why the variant exists

GHC issue #18143 (cited above) is specifically about the **NCG** breaking for
Windows cross-compilation due to RTS header handling. Building a cross GHC
with `-fllvm` is a known workaround for that specific bug. NixOS/nixpkgs has
pursued this (PR #59865): "almost capable of building GHC as an x86-64 Windows
cross compiler... it just needs to use LLVM," producing binaries that run on
Windows 10 and make basic FFI calls, though it still fails for 32-bit i686
targets. zw3rk's cross-compilation pipeline writeups describe the same
LLVM-backend route for Haskell cross targets generally.

### Comparison with Wine-based compilation

|                                                                      | Docker + Wine (adopted)                            | Nix + LLVM-backend cross-compile                                                                            |
| -------------------------------------------------------------------- | -------------------------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| GHC used                                                             | Official prebuilt **Windows** GHC, run under Wine  | Self-built cross-compiling GHC targeting mingw32                                                            |
| Avoids GHC #18143?                                                   | Yes — never touches NCG cross-compilation          | Partially — works around the NCG-specific bug, but stays in the same fragile cross-compiler-build territory |
| Setup complexity                                                     | Docker image + GHCup-in-Wine (already implemented) | Nix flake, `pkgsCross.mingwW64`, version-pinned, manual fixups for Win32/hsc2hs                             |
| Maintenance burden                                                   | Low — widely used, documented pattern              | High — known to break across GHC/nixpkgs version bumps                                                      |
| Risk to our deps (`network`, `async`, `stm`, `optparse-applicative`) | Already validated against real Windows GHC         | `network`'s Winsock FFI is exactly where these efforts have historically hit friction                       |
| Template Haskell                                                     | Works natively (real Windows GHC)                  | Typically needs an emulation/exec server, more moving parts                                                 |

### Decision

Not worth pursuing now: it trades a working, low-maintenance pipeline for a
more "correct-feeling" but historically fragile one, without removing the
actual risk (Windows-specific FFI in `network`/`Win32`). Worth revisiting only
once `ghc-toolchain` (Phase 2/3 above) matures enough to make cross-compiled
GHC builds routine rather than a from-source debugging exercise.

### Sources

- [Improving GHC's configuration and cross-compilation with ghc-toolchain](https://well-typed.com/blog/2023/10/improving-ghc-configuration-and-cross-compilation-with-ghc-toolchain/) — Well-Typed
- [GHC's Cross Compilation Pipeline](https://medium.com/@zw3rk/ghcs-cross-compilation-pipeline-ac88972466ec) — zw3rk
- [GHC Backends (5.10) — LLVM code generator pipeline](https://ghc.gitlab.haskell.org/ghc/doc/users_guide/codegens.html) — GHC User's Guide
- [How to use GHC's LLVM backend](https://minoki.github.io/posts/2025-01-06-ghc-llvm-backend.html) — Mizuki's Blog
- [llvm for windows cross compiler — nixpkgs PR #59865](https://github.com/NixOS/nixpkgs/pull/59865)

## Sources and References

### Primary Sources

1. **Cross-compiling Haskell** - usebox.net
   - https://www.usebox.net/jjm/blog/cross-compiling-haskell/
   - Practical guide with Wine-based approach

2. **Improving GHC's configuration logic with ghc-toolchain** - Well-Typed
   - https://well-typed.com/blog/2023/10/improving-ghc-configuration-and-cross-compilation-with-ghc-toolchain/
   - Authoritative source on ghc-toolchain development

3. **GHC Cross-compilation Wiki** - GitLab
   - https://gitlab.haskell.org/ghc/ghc/-/wikis/building/cross-compiling
   - Official GHC documentation

### Technical Issues and Discussions

4. **Cross-compilation from linux to windows broke** - GHC Issue #18143
   - https://gitlab.haskell.org/ghc/ghc/-/issues/18143
   - Details on GHC 9.x cross-compilation problems

5. **cabal new-build cross-compilation issues** - GitHub Issue #4939
   - https://github.com/haskell/cabal/issues/4939
   - Cabal's cross-compilation limitations

6. **Cross Compiling Haskell to Windows** - NixOS Issue #36200
   - https://github.com/NixOS/nixpkgs/issues/36200
   - Nix-based cross-compilation discussion

### Documentation

7. **Cabal User Guide - Windows**
   - https://cabal.readthedocs.io/en/stable/how-to-run-in-windows.html
   - Official Cabal Windows configuration guide

8. **Cabal Project Reference**
   - https://cabal.readthedocs.io/en/latest/cabal-project-description-file.html
   - Complete cabal.project configuration reference

### Recent Developments

9. **GHC Activities Report** - Well-Typed (Sept-Nov 2024)
   - https://www.well-typed.com/blog/2024/12/ghc-activities-report-september-november-2024/
   - Latest GHC and Cabal developments

10. **LLVM targets for Windows ARM64** - GHC GitLab
    - https://gitlab.haskell.org/ghc/ghc/-/blob/wip/sol/latest-json-schema/llvm-targets
    - Recent Windows ARM64 cross-compilation support

## Conclusion

Cross-compiling Haskell for Windows remains a complex task, but the **Wine-based approach offers the most practical solution today** for the white-list-dns project. The project's pure Haskell dependencies make it an ideal candidate for cross-compilation once the ecosystem matures.

Key takeaways:

1. **Use Wine now**: Most reliable method for immediate production use
2. **Monitor ghc-toolchain**: Promising future solution (GHC 9.10+)
3. **Minimal code changes**: Current codebase should work without modifications
4. **Cabal limitations**: Current cross-compilation support is complex and incomplete
5. **Ecosystem improving**: Active development in GHC and Cabal for better cross-compilation

The investment in setting up Wine-based compilation will pay off immediately, while keeping an eye on ghc-toolchain for future simplification of the process.
