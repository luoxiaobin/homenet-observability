# HomeNet Sentinel

A small, always-on watcher for a home or small-property internet connection. It runs on an old computer you already own, tells you on your phone **when the internet breaks and whose fault it is** (your router, your ISP's box, or the line outside), and keeps a history you can show your provider.

> **Status: pilot / early.** Running day to day on a macOS probe and on a wired Raspberry Pi 3, which passed its acceptance tests (heartbeat, alert path, check engine down, power pull) in December 2026. The Windows package is written but not yet proven on a clean machine (see [What is built, what is next](#what-is-built-and-what-is-next)). Expect rough edges; issues and feedback are welcome.

<!-- TODO before publishing: add a screenshot of the status page at docs/img/dashboard.png (not included in this copy). -->
![HomeNet Sentinel status page](docs/img/dashboard.png)

## Why

Most home-network tools tell you *that* something is down. Sentinel is built to tell you *where*, using the same ideas as production observability:

- **Failure-domain layering.** Checks are grouped by the layer they test: the LAN (is my router answering?), the WAN (is the line carrying traffic?) and DNS (can names be resolved, and are answers being rewritten?). Comparing layers localises the fault.
- **Alert on cause, not noise.** About ten checks run every 30 to 120 seconds, but only **four** can page you, and they are chosen so the combination points at the cause:

  | What fails | Where the fault is |
  |---|---|
  | Gateway ping fails | Inside the house (router, cable, Wi-Fi, power) |
  | Gateway up, internet ping and HTTPS fail | The ISP line or upstream network |
  | Gateway and internet up, gateway DNS fails | The gateway's DNS forwarder (switch devices to 1.1.1.1) |
  | Gateway DNS answers a name that cannot exist | The resolver is rewriting answers (NXDOMAIN check, dashboard only) |

  A line outage therefore sends **two** alerts, not ten.
- **Monitor the monitor.** The thing that watches your line is itself watched by something that is not on your line: a [Healthchecks.io](https://healthchecks.io) heartbeat once a minute. Silence is the alarm.
- **Explain after recovery.** A heartbeat keeps an outage ledger and, when the connection returns, sends one message saying how long it lasted and which layer failed (inside the house / ISP hub / the line beyond / the monitoring host was off).

## Architecture

```mermaid
flowchart LR
  subgraph Property["Property"]
    D["Devices"] --> R["Your router"] --> H["ISP hub (optional)"] --> L["ISP line"] --> I(("Internet"))
    subgraph Probe["Probe host: Mac / Raspberry Pi / Windows PC"]
      G["Gatus in Docker<br/>10 checks, 4 can page"]
      HB["heartbeat.sh<br/>every 60 s<br/>loss, jitter, outage ledger"]
      S["Status page (read-only)<br/>127.0.0.1:8787"]
      F[("CSV state files")]
    end
  end
  G -- "ping, DNS, HTTPS" --> R
  HB -- "ping" --> R
  HB --> F
  S --> F
  S --> G
  G -- "push on failure" --> N["ntfy"]
  HB -- "alive ping, or /fail" --> HC["Healthchecks.io"]
  HB -- "outage report" --> N
  N --> P["Your phone"]
  HC -- "DOWN email if silent" --> P
  S -. "tailscale serve (private)" .-> P
  G -. "Prometheus /metrics (enabled)" .-> C["Central collector (planned)"]
  C -.-> A["Advise-only AI anomaly layer (planned)"]
```

Components:

| Component | What it is |
|---|---|
| `config/config.yaml` + `docker-compose.yml` | [Gatus](https://github.com/TwiN/gatus) in Docker: the 10 checks, ntfy alerts, Prometheus metrics. Identical at every site; per-site values come from `site.env`. |
| `scripts/heartbeat.sh` | POSIX shell, once a minute: Healthchecks ping (or `/fail` if Gatus is down), 10-ping loss/jitter samples to a monthly CSV, the outage ledger and classifier. |
| `dashboard/` | A read-only, stdlib-only Python status page: score, 24-hour latency chart, events, tips, monitor health, a copyable service report. |
| `scripts/setup.sh`, `doctor.sh`, `install.sh`, `detect-network.sh` | Guided setup (macOS), a read-only health check in plain words, the idempotent installer (macOS and Linux/Pi), and a read-only network-position check. |
| `scripts/weekly-digest.sh` | A weekly summary pushed to your phone (Sundays 18:00 via launchd, or cron on Linux). |
| `launchd/`, `pi/`, `windows/` | Packaging for macOS, Raspberry Pi/Linux (cron) and Windows (Docker Desktop). |

More detail: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) (components, data, failure modes, security model), [docs/DATA-AND-API.md](docs/DATA-AND-API.md) (files, columns and the status page API) and [docs/USE-CASES-AND-FEATURES.md](docs/USE-CASES-AND-FEATURES.md) (every feature with its status). Symptom-to-action table: [RUNBOOK.md](RUNBOOK.md).

## What is built and what is next

| | Status |
|---|---|
| Gatus checks (LAN, WAN, DNS, NXDOMAIN rewrite check), ntfy alerts | Built; in daily use on macOS |
| Healthchecks heartbeat, outage ledger and three-way classifier | Built; in daily use on macOS |
| Read-only status page, weekly digest, doctor | Built (macOS and Linux/Pi) |
| Guided setup (`setup.sh`) | Built (macOS); on a Pi, follow the guide |
| Private phone access via Tailscale `serve` | Documented and in use (you run one command) |
| Windows (Docker Desktop) package | Packaged; ICMP through Docker Desktop and a clean install are untested |
| Raspberry Pi / Linux package (cron, systemd user service for the status page) | Tested on a real Pi 3 (Raspberry Pi OS Lite 64-bit, Debian 13): all 10 checks including ICMP, status page, Tailscale access, alert tests and recovery after a power pull. A longer side-by-side comparison with the Mac probe is in progress |
| Prometheus `/metrics` from Gatus | Enabled, ready for a collector |
| **Roadmap: Raspberry Pi probes at more sites** | In progress: one wired probe per property; [pi/README.md](pi/README.md) is the per-property template |
| **Roadmap: private remote access across sites** | Planned: a read-only viewer over a private network |
| **Roadmap: central collector via Prometheus metrics** | Planned |
| **Roadmap: advise-only AI anomaly layer** | Planned, no code yet. It would read summaries and suggest; it would never change anything on the network |

Known limits are listed honestly in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#12-known-limitations-and-technical-debt).

## Quick start

You need: a computer that stays on (Mac, Raspberry Pi or Windows PC; wired is best), a Docker engine, a free [Healthchecks.io](https://healthchecks.io) account (a project **Ping key**, and optionally a read-write API key so the installer can create the check for you) and the [ntfy](https://ntfy.sh) app on your phone.

### macOS

```sh
git clone https://github.com/luoxiaobin/homenet-observability.git homenet-sentinel && cd homenet-sentinel
sh scripts/setup.sh      # finds your router, asks the property name, installs everything, then checks it
sh scripts/doctor.sh     # "is everything working?" in plain words (add --notify to test your phone)
```

Install a Docker engine first ([OrbStack](https://orbstack.dev) or Docker Desktop). `setup.sh --config-only` only detects and writes settings. Re-run setup any time: it keeps your keys. Manual path: `sh scripts/install.sh` (you will be asked for the Healthchecks keys at a hidden prompt).

See it on your phone, privately: install Tailscale on the Mac and the phone, then

```sh
tailscale serve --bg --https=8443 8787
```

and open the `https://<machine>.<tailnet>.ts.net` address it prints. **Never use `tailscale funnel`** (that is the public internet). Details: [dashboard/README.md](dashboard/README.md).

### Raspberry Pi / Linux

Follow [pi/README.md](pi/README.md): Docker Engine, then `sh scripts/install.sh` (installs a cron entry instead of launchd), then `sh dashboard/install-dashboard-linux.sh` (the status page as a systemd user service, plus the weekly digest in cron). `sh scripts/doctor.sh` includes Pi checks: clock sync, under-voltage, temperature and read-only storage.

### Windows

Follow [windows/README.md](windows/README.md): Docker Desktop, `check.ps1` (read-only preflight), then `docker compose --env-file site.env up -d --build`.

### Uninstall (macOS)

```sh
launchctl bootout gui/$(id -u)/com.homenet-sentinel.heartbeat
rm ~/Library/LaunchAgents/com.homenet-sentinel.heartbeat.plist
docker compose --env-file ~/.config/homenet-sentinel/site.env down
# then pause or delete the check in Healthchecks, or it will alert forever
```

## Configuration

One private file per probe: `~/.config/homenet-sentinel/site.env` (mode 600; copy it from [site.env.example](site.env.example)). `setup.sh` writes the non-secret values for you.

| Key | Secret | Purpose |
|---|---|---|
| `SITE` | no | Property name; appears in alerts and the Healthchecks check name |
| `HUB_IP` | no | Your router (the probe's default gateway) |
| `UPSTREAM_HUB_IP` | no | **Optional, double-NAT setups only.** The ISP's hub/modem behind your own router. Enables the three-way outage classification. Leave empty if your router is the only box. Gatus's `upstream-hub-ping` check falls back to `HUB_IP` when empty |
| `GATUS_PORT` | no | Local port of the Gatus UI (loopback only) |
| `NTFY_TOPIC`, `NTFY_URL` | topic: yes | Push destination. The installer generates a random topic; treat it like a password |
| `HC_PING_KEY` | **yes** | Healthchecks project ping key |
| `HB_SIMULATE_DOWN`, `HB_DRY_RUN` | no | Test switches (the doctor warns if left on) |

## Privacy and guardrails

- **No guest or device data.** The probe only sends pings, DNS queries and HTTPS requests *outward* to your router, your ISP hub and a few public targets (1.1.1.1, 8.8.8.8, Google, Apple). It does not scan the network, discover devices, read traffic, or log in to any router or ISP equipment. Traceroute stops at 3 hops. This makes it suitable for a managed or short-term rental where guests' devices must never be touched.
- **Read-only toward the network.** Nothing in this repo changes router or ISP settings.
- **Keys are never served.** The status page never reads `site.env` and never serves keys, the ntfy topic or raw files; the raw public IP stays on disk and only a masked form is shown. Keys are typed at hidden prompts; the Healthchecks API key is used once and not stored.
- **Loopback binding.** Gatus and the status page listen on `127.0.0.1` only. Remote viewing goes through `tailscale serve` (private network); there is no public address, no port forwarding and **no `tailscale funnel`**.
- **GET only.** The status page rejects other HTTP methods and sets a content-security policy.
- **What leaves the property:** a small text body once a minute to Healthchecks.io (property name, host name, loss and delay figures) and ntfy messages. No addresses are included.
- **Advise-only AI (roadmap).** If an AI layer is added, it may only read summaries and make suggestions. A human acts; it never changes the network.

See [SECURITY.md](SECURITY.md) for what to do if a key leaks.

## Repository layout

```
config/config.yaml          Gatus checks (same file at every site)
docker-compose.yml          Gatus, loopback-only, 0.25 CPU / 128 MB
site.env.example            per-site values (copy to site.env; never commit site.env)
scripts/                    setup, doctor, install, heartbeat, detect-network, weekly-digest
dashboard/                  read-only status page (server.py, index.html, icons, launchd plist, Linux installer)
launchd/                    macOS launch agents (heartbeat, weekly digest)
pi/  windows/               Raspberry Pi / Linux and Windows packaging
docs/                       architecture, data and API reference, feature catalogue
RUNBOOK.md                  what each symptom means and what to do
1-preflight.command         macOS read-only preflight (double-click)
```

## License

[MIT](LICENSE).
