# white-list-dns

A whitelist-filtering DNS proxy for home local networks. It forwards DNS queries to an
upstream resolver only for domains explicitly listed in a whitelist file; everything else
gets an immediate NXDOMAIN response. No domain that is not on the list can be resolved.

## How it works

1. A client on your network sends a DNS query to this proxy instead of directly to the
   internet.
2. The proxy checks the query name against the whitelist (exact match or subdomain).
3. **Whitelisted** — the query is forwarded to a configured upstream resolver (e.g.
   8.8.8.8) and the real answer is relayed back.
4. **Not whitelisted** — an NXDOMAIN response is returned immediately; the upstream is
   never contacted.

Both UDP and TCP are supported on the same port. TCP fallback is handled automatically
when an upstream UDP response is truncated (TC flag set).

## Whitelist format

One domain per line. Lines starting with `#` and blank lines are ignored. A listed name
matches the query exactly **or** any subdomain of it:

```
# allow Google and all its subdomains (maps.google.com, etc.)
google.com

# allow only this exact name and its subdomains
haskell.org
```

See [`docs/whitelist.txt.example`](./docs/whitelist.txt.example) for a full example.

## Configuration

Configuration is a simple `key = value` file. All keys are required unless noted.

| Key               | Description                                                  | Example           |
| ----------------- | ------------------------------------------------------------ | ----------------- |
| `port`            | Listening port (53 requires elevated privilege)              | `53`              |
| `whitelist`       | Path to the whitelist file — **relative to CWD**             | `./whitelist.txt` |
| `upstream`        | Upstream resolver `host:port`; repeatable, in priority order | `8.8.8.8:53`      |
| `timeout-seconds` | Per-upstream-attempt timeout                                 | `2`               |
| `retries`         | Additional attempts after the first                          | `2`               |

IPv6 upstream addresses must be bracketed: `[2001:4860:4860::8888]:53`.

> **Important:** the `whitelist` path is resolved relative to the **working directory**
> of the process, not relative to the config file. Use an absolute path in the config
> file to avoid surprises.

See [`docs/white-list-dns.conf.example`](./docs/white-list-dns.conf.example) for a full
annotated example.

## Building

Requires [GHC](https://www.haskell.org/ghc/) and
[cabal-install](https://cabal.readthedocs.io/). The project targets GHC 9.10.

```sh
# Standard development build — output goes to ./bin/white-list-dns
task build

# Statically linked binary (suitable for deployment to another Linux machine)
# Output: ./bin/white-list-dns-static
task build-static
```

`build-static` passes `-optl-static -optl-pthread` to GHC. For a truly portable binary
(no glibc dependency) build inside an Alpine/musl environment or use the Docker workflow
below.

## Running

```sh
white-list-dns --config /etc/white-list-dns/white-list-dns.conf
```

All config-file values can be overridden on the command line:

```sh
white-list-dns --config ./white-list-dns.conf \
               --whitelist /etc/white-list-dns/whitelist.txt \
               --port 15353
```

For local development without root (port 53 requires `CAP_NET_BIND_SERVICE` or root):

```sh
# Uses ./etc/whitelist.conf which already sets port = 15353
task run -- --config ./etc/whitelist.conf --whitelist ./etc/whitelist.txt
```

Verify it is working:

```sh
dig @127.0.0.1 -p 15353 google.com A +short   # should resolve
dig @127.0.0.1 -p 15353 evil.example A +short  # should return NXDOMAIN
```

## Docker

```sh
# Build the image (Alpine/musl — fully static binary, scratch-based image)
task docker-build

# Run (host port 5353 → container port 53, extra flags via CLI_ARGS)
task docker-run CLI_ARGS="--config /etc/white-list-dns/white-list-dns.conf"
```

The resulting image is minimal (binary only, based on `scratch`).

## Windows cross-compilation

Build Windows binaries from Linux using Docker + Wine:

```sh
# Build Windows executable (output: ./bin/white-list-dns.exe)
task build-windows
```

This approach uses a Docker container with Wine to run the Windows version of GHC and Cabal, providing a clean, isolated environment for cross-compilation. The Windows binary will be statically linked and suitable for deployment on Windows systems.

**Requirements:**
- Docker (with ability to run containers)
- ~2GB disk space for Docker image
- Build time: ~10-20 minutes (first build), ~5 minutes (cached)

For detailed setup and troubleshooting, see [`cross-compilation/windows/README.md`](./cross-compilation/windows/README.md).

## systemd deployment

For a complete step-by-step walkthrough see
**[docs/installation-guide.md](./docs/installation-guide.md)**.

A ready-to-use unit file is provided at
[`docs/white-list-dns.service`](./docs/white-list-dns.service). It runs the proxy as an
unprivileged dedicated user with only `CAP_NET_BIND_SERVICE` so it can bind port 53
without root.

```sh
# Install
sudo install -m 755 ./bin/white-list-dns /usr/local/bin/
sudo install -m 644 docs/white-list-dns.service /etc/systemd/system/
sudo useradd --system --no-create-home white-list-dns
sudo mkdir -p /etc/white-list-dns
sudo install -m 644 docs/white-list-dns.conf.example /etc/white-list-dns/white-list-dns.conf
sudo install -m 644 docs/whitelist.txt.example /etc/white-list-dns/whitelist.txt
# Edit /etc/white-list-dns/white-list-dns.conf and whitelist.txt to taste, then:
sudo systemctl enable --now white-list-dns
```

> Config and whitelist are read once at startup. To apply changes:
> `sudo systemctl restart white-list-dns`

## Development tasks

| Task                | Description                                               |
| ------------------- | --------------------------------------------------------- |
| `task build`        | Build and copy binary to `./bin/`                         |
| `task build-static` | Statically linked binary to `./bin/white-list-dns-static` |
| `task build-windows`| Windows binary using Docker + Wine cross-compilation      |
| `task test`         | Run the test suite                                        |
| `task run`          | `cabal run` (pass flags with `task run -- --flag`)        |
| `task docker-build` | Build Docker image                                        |
| `task docker-run`   | Run Docker container (must create the image first)        |
| `task clean`        | Remove `./bin/` and cabal build artifacts                 |
| `task fmt`          | Format Haskell sources and YAML/Markdown                  |

## Reference documentation

- [`docs/installation-guide.md`](./docs/installation-guide.md) —
  step-by-step installation as a systemd service
- [`docs/dns-whitelist-proxy-master-reference.md`](./docs/dns-whitelist-proxy-master-reference.md) —
  wire-protocol details, RFC decisions, acceptance test vectors
- [`docs/dns-whitelist-master-document-prompt.md`](./docs/dns-whitelist-master-document-prompt.md) —
  the original design prompt
