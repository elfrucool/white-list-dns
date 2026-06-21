# Installation Guide

## Table of Contents

- [Prerequisites](#prerequisites)
- [1. Get the binary](#1-get-the-binary)
- [2. Install the binary](#2-install-the-binary)
- [3. Create the dedicated system user](#3-create-the-dedicated-system-user)
- [4. Create the configuration directory](#4-create-the-configuration-directory)
- [5. Install the configuration file](#5-install-the-configuration-file)
- [6. Install the whitelist file](#6-install-the-whitelist-file)
- [7. Install the systemd unit file](#7-install-the-systemd-unit-file)
- [8. Enable and start the service](#8-enable-and-start-the-service)
- [9. Verify it is working](#9-verify-it-is-working)
- [10. Applying configuration or whitelist changes](#10-applying-configuration-or-whitelist-changes)
- [11. (Optional) Use this proxy as the default DNS for this machine](#11-optional-use-this-proxy-as-the-default-dns-for-this-machine)
  - [Option A — NetworkManager](#option-a--networkmanager-ubuntu-desktop-fedora-most-modern-desktops)
  - [Option B — systemd-resolved without NetworkManager](#option-b--systemd-resolved-without-networkmanager-servers-minimal-installs)
  - [Option C — static /etc/resolv.conf](#option-c--static-etcresolvconf-headless-servers-containers-minimal-distros)
- [Troubleshooting](#troubleshooting)

---

Step-by-step instructions for installing `white-list-dns` as a systemd service on a
Linux machine. The service runs as an unprivileged dedicated user and binds port 53 via
`CAP_NET_BIND_SERVICE` — no root required at runtime.

All configuration lives under `/etc/white-list-dns/`.

### Prerequisites

**`install`** — a standard Unix tool (part of GNU coreutils) that copies files and sets
permissions and ownership in one step. It is used throughout this guide instead of
`cp` + `chmod` + `chown` for brevity. Run `man install` for full details.

**systemd** — the service manager used by most modern Linux distributions (Ubuntu, Debian,
Fedora, Arch, etc.). It starts, stops, and restarts background processes, captures their
logs, and can launch them automatically at boot. If you are not familiar with it, a good
starting point is the [DigitalOcean systemd essentials guide](https://www.digitalocean.com/community/tutorials/systemd-essentials-working-with-services-units-and-the-journal);
the authoritative reference is `man systemd.service`. The commands used in this guide are:

| Command                            | What it does                                             |
| ---------------------------------- | -------------------------------------------------------- |
| `systemctl daemon-reload`          | Tell systemd to re-read unit files after a change        |
| `systemctl enable --now <service>` | Start now and automatically at every future boot         |
| `systemctl status <service>`       | Show whether the service is running and recent log lines |
| `systemctl restart <service>`      | Stop and immediately restart (apply config changes)      |
| `journalctl -u <service> -n 50`    | Show the last 50 log lines for the service               |

---

## 1. Get the binary

Build on the target machine (requires GHC 9.10 and cabal-install):

```sh
task build
# binary will be at ./bin/white-list-dns
```

Or build a fully static binary suitable for copying to any Linux machine:

```sh
task build-static
# binary will be at ./bin/white-list-dns-static
```

The static binary has no shared-library dependencies and can be copied directly to the
target machine without installing GHC or any Haskell runtime.

---

## 2. Install the binary

```sh
sudo install -m 755 ./bin/white-list-dns /usr/local/bin/white-list-dns
```

If you used `build-static`, substitute `./bin/white-list-dns-static`:

```sh
sudo install -m 755 ./bin/white-list-dns-static /usr/local/bin/white-list-dns
```

Verify:

```sh
/usr/local/bin/white-list-dns --help
```

---

## 3. Create the dedicated system user

The service runs as a dedicated unprivileged user — it never needs root:

```sh
sudo useradd --system --no-create-home --shell /usr/sbin/nologin white-list-dns
```

---

## 4. Create the configuration directory

```sh
sudo mkdir -p /etc/white-list-dns
sudo chown root:white-list-dns /etc/white-list-dns
sudo chmod 750 /etc/white-list-dns
```

---

## 5. Install the configuration file

Copy the example config and edit it to match your network:

```sh
sudo install -m 640 -o root -g white-list-dns \
    docs/white-list-dns.conf.example \
    /etc/white-list-dns/white-list-dns.conf
sudo $EDITOR /etc/white-list-dns/white-list-dns.conf
```

Key settings to review:

| Key               | Default in example | Notes                                                                  |
| ----------------- | ------------------ | ---------------------------------------------------------------------- |
| `port`            | `53`               | Standard DNS port — requires `CAP_NET_BIND_SERVICE`                    |
| `whitelist`       | `./whitelist.txt`  | **Use an absolute path** (relative = relative to CWD, not config file) |
| `upstream`        | `8.8.8.8:53` etc.  | Set to your preferred public or local resolvers                        |
| `timeout-seconds` | `2`                | Per-upstream-attempt timeout                                           |
| `retries`         | `2`                | Additional attempts after the first                                    |

> **Important:** set `whitelist` to an absolute path, e.g.
> `whitelist = /etc/white-list-dns/whitelist.txt`. A relative path is resolved from the
> process working directory (set by systemd to `/`), not from the config file's location.

---

## 6. Install the whitelist file

Copy the example whitelist and replace it with the domains your network should be able
to resolve:

```sh
sudo install -m 640 -o root -g white-list-dns \
    docs/whitelist.txt.example \
    /etc/white-list-dns/whitelist.txt
sudo $EDITOR /etc/white-list-dns/whitelist.txt
```

Whitelist format — one domain per line, `#` comments and blank lines ignored:

```
# Exact match + all subdomains (www.example.com also allowed)
example.com

# Subdomains only — the bare name itself is NOT allowed
.internal.example.com
```

The process reads the whitelist once at startup. To apply changes, restart the service
(see step 9).

---

## 7. Install the systemd unit file

```sh
sudo install -m 644 docs/white-list-dns.service /etc/systemd/system/white-list-dns.service
sudo systemctl daemon-reload
```

The unit file runs the binary as `User=white-list-dns` with
`AmbientCapabilities=CAP_NET_BIND_SERVICE` so it can bind port 53 without root. Review
it before enabling:

```sh
cat /etc/systemd/system/white-list-dns.service
```

---

## 8. Enable and start the service

```sh
sudo systemctl enable --now white-list-dns
```

Check it started cleanly:

```sh
sudo systemctl status white-list-dns
sudo journalctl -u white-list-dns -n 50
```

---

## 9. Verify it is working

```sh
# A whitelisted name should resolve
dig @127.0.0.1 google.com A +short

# A non-whitelisted name should return NXDOMAIN immediately (no upstream contact)
dig @127.0.0.1 notallowed.test A +short
```

The proxy-synthesized NXDOMAIN has no `ra` (recursion available) flag in the DNS
response header; a forwarded answer does. Use `+noall +comments` to see the difference:

```sh
dig @127.0.0.1 google.com +noall +comments       # shows 'ra' flag — forwarded
dig @127.0.0.1 notallowed.test +noall +comments   # no 'ra' flag — proxy NXDOMAIN
```

---

## 10. Applying configuration or whitelist changes

The proxy reads its config file and whitelist **once at startup**. There is no hot-reload
and no reload signal. To apply any change — adding a domain, changing an upstream,
adjusting the port — restart the service:

```sh
sudo systemctl restart white-list-dns
```

---

## 11. (Optional) Use this proxy as the default DNS for this machine

Once the service is running you can point the host itself at it so all local processes
use the whitelist too. **How to do this depends on which network stack your distro
uses.** Check which one applies before making changes.

```sh
# Which manager owns DNS on this machine?
ls -l /etc/resolv.conf        # symlink target tells you who manages it
systemctl is-active systemd-resolved 2>/dev/null
systemctl is-active NetworkManager 2>/dev/null
```

For a deeper reference on all three approaches see the
[Linux DNS configuration guide (2026)](https://thelinuxcode.com/how-to-configure-dns-on-linux-2026-systemd-resolved-networkmanager-resolvconf-and-bind/).

---

### Option A — NetworkManager (Ubuntu desktop, Fedora, most modern desktops)

List your active connections, then set DNS for the one connected to your LAN:

```sh
nmcli connection show                          # find your connection name
CON="Wired connection 1"                       # replace with yours

# Set the proxy as DNS (add a fallback after it if you want)
sudo nmcli connection modify "$CON" ipv4.dns '127.0.0.1'

# Stop NetworkManager from overwriting it with the DHCP-provided DNS
sudo nmcli connection modify "$CON" ipv4.ignore-auto-dns yes

# Apply (brief network interruption)
sudo nmcli connection down "$CON" && sudo nmcli connection up "$CON"

# Verify
resolvectl status
```

**To undo:**

```sh
sudo nmcli connection modify "$CON" ipv4.dns ''
sudo nmcli connection modify "$CON" ipv4.ignore-auto-dns no
sudo nmcli connection down "$CON" && sudo nmcli connection up "$CON"
```

---

### Option B — systemd-resolved without NetworkManager (servers, minimal installs)

Drop a per-interface override or edit the global fallback DNS:

```sh
# Check the current resolver
resolvectl status

# Set a global fallback (used when no per-link DNS is configured)
sudo mkdir -p /etc/systemd/resolved.conf.d
sudo tee /etc/systemd/resolved.conf.d/white-list-dns.conf <<'EOF'
[Resolve]
DNS=127.0.0.1
EOF

sudo systemctl restart systemd-resolved
resolvectl status
```

**To undo:**

```sh
sudo rm /etc/systemd/resolved.conf.d/white-list-dns.conf
sudo systemctl restart systemd-resolved
```

---

### Option C — static `/etc/resolv.conf` (headless servers, containers, minimal distros)

Used on servers and systems without NetworkManager or systemd-resolved.

> First check whether `/etc/resolv.conf` is a symlink managed by something else:
>
> ```sh
> ls -l /etc/resolv.conf
> ```
>
> If it is a symlink (e.g. to `/run/systemd/resolve/stub-resolv.conf`) use Option A or B
> instead, or the symlink target will be regenerated and overwrite your edit.

If it is a plain file you can edit it directly:

```sh
# Back up first
sudo cp /etc/resolv.conf /etc/resolv.conf.bak

# Replace (or prepend) the nameserver line
# Keep at least one fallback in case white-list-dns is not running
sudo tee /etc/resolv.conf <<'EOF'
nameserver 127.0.0.1
nameserver 8.8.8.8
EOF
```

**To undo:**

```sh
sudo cp /etc/resolv.conf.bak /etc/resolv.conf
```

---

### After pointing DNS at the proxy

Remember: the proxy only resolves domains on your whitelist. Any domain not in
`/etc/white-list-dns/whitelist.txt` will return NXDOMAIN — including system package
managers, update services, and anything else running on the machine. Add every domain
you need to the whitelist before switching, or keep a fallback resolver in place.

---

## Troubleshooting

**Service fails to start — "cannot read config file"**
: Check the path passed to `--config` in the unit file and that the file exists and is
readable by the `white-list-dns` user.

**Service fails to start — "missing required config value: whitelist"**
: The `whitelist` key is absent from the config file and no `--whitelist` flag was given.
Add it to `/etc/white-list-dns/white-list-dns.conf`.

**Service fails to start — whitelist parse error**
: A line in the whitelist file is malformed (empty label, label > 63 characters, name

> 255 characters). The error message names the offending line number. Fix the file and
> restart.

**"Permission denied" binding port 53**
: Confirm `AmbientCapabilities=CAP_NET_BIND_SERVICE` is present in the unit file and the
kernel supports ambient capabilities (Linux ≥ 4.3). Alternatively, change `port` to
an unprivileged value (e.g. `15353`) and remove the capabilities lines from the unit.

**Queries time out instead of returning NXDOMAIN for non-whitelisted names**
: Non-whitelisted queries return an immediate NXDOMAIN — no timeout. If clients time out,
check that the client is actually sending queries to this proxy's address and port, not
bypassing it.
