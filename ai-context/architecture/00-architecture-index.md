# Architecture Documentation Index

Stable reference documentation for system architecture, design patterns, and core concepts.
These documents change infrequently and serve as authoritative sources.

## Architecture Documents

| Document                                       | Purpose                                                 |
| ---------------------------------------------- | ------------------------------------------------------- |
| [Domain Explanation](01-domain-explanation.md) | Core concepts & terminology — fill in for your project  |
| [Module Decisions](02-module-decisions.md)     | Why module boundaries/interfaces are shaped as they are |

## Quick Reference

- **New to the project?** Start with [Domain Explanation](01-domain-explanation.md)
- **Why is this module shaped this way?** See [Module Decisions](02-module-decisions.md)
- **Wire-protocol details & RFC decisions?** See `docs/dns-whitelist-proxy-master-reference.md`
  (§1–§9 protocol, §10 phase map, §11 RFC ambiguity resolutions, §12 acceptance test vectors)
- **Upstream resolver communication (forwarding, retries, TC/TCP fallback)?**
  See master reference §9 (protocol sequence, ID handling, timeout/retry, upstream
  addresses) and [Module Decisions](02-module-decisions.md)'s `DNS.Forwarder` entries
- **Whitelist matching logic?** See master reference §8 (`DNS.Whitelist`'s
  exact/suffix matching rules and normalisation)
- **Configuration loading (config file, CLI flags, systemd)?** See
  `docs/white-list-dns.conf.example`, `docs/white-list-dns.service`, and
  [Module Decisions](02-module-decisions.md)'s `DNS.Config` entries
  (Milestone 5)

## Relationship to Other Documentation

- **Briefs/**: High-level feature summaries (see [briefs index](../briefs/00-about-briefs.md))
- **Guidelines/**: Development processes and coding standards
- **Sessions/**: Active work and implementation details
