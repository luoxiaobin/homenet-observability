# HomeNet Sentinel: use cases and features

Status of this document: written 2026-12-12. It is the first of the design documents
(next: architecture, then data and API reference). Every feature carries a status so nothing planned is mistaken for something that works.

| Status | Meaning |
|---|---|
| **Shipped** | On `main`, running at the reference site |
| **Built, not merged** | Written and tested on a branch, not on `main` |
| **Packaged, untested on target** | Written for another platform; only tested on a Mac stand-in |
| **Planned** | On the roadmap; no code yet |

## 1. What it is, in one paragraph

HomeNet Sentinel is a small, always-on watcher for a home internet connection. It runs on an old computer you already own,
tells you on your phone when the internet breaks, says whose fault it is (your router, your provider's box, or the line outside),
keeps a history so you can prove it to the provider, and shows trends so you can prevent the next problem.
It never logs in to your router or your provider's equipment, and nothing is sent to a company's cloud except the two things you choose: a "still alive" ping and a push message.

## 2. Who it is for

| Person | Situation | What they need |
|---|---|---|
| **The owner** (technical or willing to follow steps) | Has one or more properties, an old PC, Mac, Pi or mini-PC, and a provider they don't fully trust | Install once in minutes, never think about it again, be told only when it matters |
| **The family member** | Asks "is the internet down, or is it just me?" | One page on their phone with a plain answer, no jargon |
| **The property manager or relative abroad** | Looks after a second home or a parent's house remotely | See several properties at a glance; know the moment one goes dark |
| **The provider's support desk** (indirect) | Gets the call | A dated, factual outage record from the customer |

Not for: enterprise monitoring, packet analysis, security scanning, or controlling the network. See section 6.

## 3. The three jobs

Every feature should serve at least one of these. A feature that serves none does not belong.

1. **Know**: is it us or them, right now?
2. **Prove**: a record good enough to put in front of the provider.
3. **Prevent**: spot slow decline and weak setups before they become outages.

## 4. Use cases

Each use case names the feature that delivers it and its status.

### Know
| ID | Use case | Delivered by | Status |
|---|---|---|---|
| K1 | "Is the internet down?" Open a page on my phone and see yes or no in plain words | Status page headline and status pill | Shipped |
| K2 | Be told on my phone when the internet drops and when it returns, with how long it lasted | ntfy push from Gatus (4 alerting checks) and the outage report | Shipped |
| K3 | Be told even if the monitoring computer itself is off, asleep or unplugged | Healthchecks: silence is the alarm | Shipped |
| K4 | Be told if the monitor's own check engine (Gatus) has died | Heartbeat sends `/fail` when Gatus is down | Shipped |
| K5 | Know whose problem it is: my router, my provider's box, or the line beyond | Three-way outage classification (`house`, `isphub`, `line`) | Shipped (needs a second device between router and internet to separate the last two) |
| K6 | See what is wrong *right now* in a list I can scan | Checks section: 10 checks with live state | Shipped |
| K7 | Know if the monitor itself is healthy and trustworthy | Monitor-health panel (heartbeat, coverage, Healthchecks reached, Gatus checks, host uptime, FileVault and power risks) | Shipped |
| K8 | Be warned that the page is showing old data instead of silently lying | Stale-data banner and tab-title state | Shipped |
| K9 | Ask "is everything on this machine working?" and get plain-language fixes | `scripts/doctor.sh` | Shipped (macOS, Linux/Pi) |
| K10 | Mute alerts while I deliberately reboot the router | Snooze | Planned |

### Prove
| ID | Use case | Delivered by | Status |
|---|---|---|---|
| P1 | Show the provider exactly when and for how long the line was down | Outage ledger, events list with dates, per-outage cause | Shipped |
| P2 | Show it is the line, not my equipment | Classification: the router and the provider's box both answered throughout | Shipped (applies to outages recorded after 2026-12-12; older ones read "unknown") |
| P3 | Show service quality over a period: availability, delay, jitter, loss | Report section with 24 h / 7 d / 30 d numbers (availability, p50/p95/p99, jitter, loss, DNS and web time) | Shipped |
| P4 | Give the provider a file or a page, not a screenshot | Downloadable service report (print or PDF) | Planned |
| P5 | Keep the raw data in a format I can open myself | Monthly CSV files (`metrics`, `extra`) | Shipped |
| P6 | Explain that a gap was a known event, not an outage | Notes on the timeline (annotations) | Shipped (edited by hand in a file) |
| P7 | Prove nothing was lost when the monitor was down | Coverage figure in monitor health; samples with a cursor for backfill | Coverage shipped; backfill API built, not merged |

### Prevent
| ID | Use case | Delivered by | Status |
|---|---|---|---|
| V1 | One score for "how good is my internet", with the reasons | Score (availability, loss, latency spread, jitter) and ring on the page | Shipped |
| V2 | Tips that tell me what to do, from my own data | Data-driven tips (slow DNS, jitter, address changes, carrier-grade NAT, brief drops) | Shipped |
| V3 | See when the problems tend to happen | Hourly heatmap, daily view | Shipped |
| V4 | A weekly "how was the week" without opening anything | Weekly digest by push, Sundays 18:00 | Shipped (first real run 2026-12-13) |
| V5 | Notice slow decline that no single day shows | Drift detection against a 4-week baseline | Planned |
| V6 | A monthly service report per property | Monthly digest and report | Planned |
| V7 | Warn me about weak setups (FileVault, no auto-restart, sleep; Wi-Fi probe at setup) | Monitor-health risks and doctor warnings | Shipped (Mac; on a Pi: power supply, clock and storage) |
| V8 | See when my public address changes or sits behind carrier-grade NAT | IP-change tracking, masked on the page | Shipped |

### Run it
| ID | Use case | Delivered by | Status |
|---|---|---|---|
| R1 | Set up a Mac in minutes with a few questions | `scripts/setup.sh` (detects router and provider's box, asks property name, installs, runs the doctor) | Shipped; the full install path was not re-run on a clean Mac |
| R2 | Set up an old Windows PC | Windows package (Docker Desktop, PowerShell checker) | Packaged, untested on target; a real install is running at one site and its heartbeat went silent once, cause unknown |
| R3 | Set up a Raspberry Pi or Ubuntu machine | Pi guide and Docker Compose with cron; same setup experience as the Mac | Tested on a real Pi 3: checks, status page, Tailscale, alert tests, power pull (guided setup: Planned) |
| R4 | Reach the status page from my phone anywhere, safely | Tailscale (private network, no public address); page is read-only | Shipped |
| R5 | Install it on my phone's home screen like an app | Web manifest and icons | Shipped; Add to Home Screen not yet tried on a phone |
| R6 | Survive a power cut | Auto-restart advice, doctor warnings, Healthchecks silence alarm | Partly: detection shipped; a wired Pi recovered unattended after a power pull; a Mac depends on the owner's settings (FileVault risk) |
| R7 | Change my settings without editing files | Settings screen or `sentinel config` command | Planned |

### Many properties
| ID | Use case | Delivered by | Status |
|---|---|---|---|
| M1 | Monitor as many properties as I own, each on whatever old machine is there | One self-contained probe per property; same code on every platform | Design agreed; Mac shipped, Windows and Pi packaged |
| M2 | See all properties on one screen | Viewer page with one card per property (score, state, last seen) | Planned |
| M3 | One property going dark must not break the others | Viewer reads each probe separately; Healthchecks is the independent alarm | Planned (alarm part shipped) |
| M4 | Add a property by adding its address to a list | Properties list in the viewer | Planned |
| M5 | Compare properties fairly | Same checks, same score definition, per-site labels for router and provider's box | Planned (labels shipped) |
| M6 | Each probe works with no hub and no internet beyond its own checks | Self-contained probe design | Shipped by design |

## 5. Feature catalogue

### 5.1 Measurement (what is watched)
| Feature | Detail | Status |
|---|---|---|
| Router ping | Every minute, plus a Gatus check every minute | Shipped |
| Provider's box ping | Optional `UPSTREAM_HUB_IP`; one extra ping target behind the router | Shipped |
| Internet ping | 1.1.1.1 and 8.8.8.8 | Shipped |
| Web check | HTTPS to Google and Apple; time to first byte recorded every minute | Shipped |
| DNS check | Through the router's resolver, through 1.1.1.1, and a deliberate non-existent name | Shipped |
| Latency, loss, jitter | Per-minute, router and internet | Shipped |
| Public address | Checked every 10 minutes; only "changed or not" is stored; raw address never leaves the state folder and is shown masked | Shipped |
| IPv6 | One commented check, enabled only where IPv6 exists | Planned (off at the reference site: no IPv6 route) |
| Wi-Fi vs wired awareness | Setup warns when the probe is on Wi-Fi | Shipped |
| Several probes in one property | A second vantage point (wired plus Wi-Fi) | Planned, not committed to |

### 5.2 Alerting
| Feature | Detail | Status |
|---|---|---|
| Push on failure and recovery | Gatus to ntfy for four checks (router, internet ping, web, router DNS) | Shipped |
| Dead-man's switch | Healthchecks: no heartbeat for about 4 minutes is a DOWN email | Shipped |
| Engine-down signal | `/fail` ping when Gatus is down | Shipped |
| Outage report | One push after an outage ends: length and probable cause | Shipped |
| Weekly digest | Push summary | Shipped |
| Alert routing choices | Email vs push per alert | Planned (today: Healthchecks emails, Gatus pushes) |
| Snooze | Mute alerts during planned work | Planned |

### 5.3 Analysis and reporting
| Feature | Detail | Status |
|---|---|---|
| Score | 0-100: availability 50, loss 20, latency spread 15, jitter 15 | Shipped |
| Headline | One plain sentence with a status pill | Shipped |
| Ranges | 24 h, 7 d, 30 d | Shipped |
| Percentiles | p50 / p95 / p99 delay | Shipped |
| Events | outage, degraded, reporting gap, probe change, address change, note | Shipped |
| Heatmap and daily view | When problems cluster | Shipped |
| Tips | Rule-based, only after at least 120 samples | Shipped |
| Notes | Mark known events; suppress false "reporting gap" events inside noted windows | Shipped (file-based) |
| Downloadable report | PDF or printable page | Planned |
| Drift detection | Compare this week with a 4-week baseline | Planned |
| Monthly report | One per property | Planned |

### 5.4 The status page
Read-only, one small Python file with no dependencies, bound to the local machine only. Shipped features: status pill and score ring,
collapsible tips, stat tiles coloured by threshold, metric tabs (Internet, DNS, Web, Jitter), chart with axes and touch tooltip,
heatmap, events, health panel, checks, report and "how it works" sections, dark and light, two columns on wide screens,
safe-area and reduced-motion support, installable icon. Security: GET only, strict content-security policy, optional Tailscale login check.

### 5.5 Setup and operations
| Feature | Detail | Status |
|---|---|---|
| Guided setup (Mac) | Detects router and provider's box, asks a few questions, installs, verifies | Shipped |
| Doctor (Mac, Linux/Pi) | Read-only health check with plain fixes; `--notify` tests the phone | Shipped |
| Idempotent installers | Safe to rerun; keep existing keys | Shipped |
| Guided setup for Linux/Pi; setup and doctor for Windows | Same experience on every platform | Planned |
| Container for the status page | For Windows (Linux/Pi uses a systemd user service instead) | Built, not merged |
| Read-only API v1 | `info`, `samples?since=`, `summary`, `digest`; only `digest` is on `main` | Built, not merged (except `digest`) |
| Viewer for several properties | Cards read from each probe over Tailscale | Planned |
| Pinned Gatus version | Reproducible installs | Planned |
| Uninstall command | One command to remove everything | Planned |
| Runbook | Symptom, meaning, action | Shipped |

## 6. Constraints and non-goals

Constraints (these shape every design choice):
- **Read-only toward the network.** Ping, DNS and HTTPS only. Never log in to, scan or change a router or provider's equipment. Traceroute stops at 3 hops. No port scans.
- **No sudo, nothing system-wide.** Files only in the user's own folders; launch agents or cron entries are per-user.
- **Secrets stay private.** Keys are typed by the owner and never printed, logged, served by the API or committed.
- **Old, modest hardware.** Footprint at the reference site: Gatus about 14-23 MiB of memory, status page about 33 MB, history about 170 KB a month.
- **Works if the cloud does not.** The probe, its history and its page keep working without any hub; the only cloud parts are the Healthchecks ping and ntfy push.
- **Ease of use is a requirement, not a nicety.** One command, a few questions, plain words.

Non-goals: traffic or bandwidth speed testing (heavy, and it loads the line), device discovery or scanning, parental controls,
security monitoring, anything that needs administrative access to the router, and a hosted multi-customer service.

## 7. Platform support

| Platform | Role | Install | Status |
|---|---|---|---|
| macOS (Docker via OrbStack or Docker Desktop) | Reference | `setup.sh`, `doctor.sh` | Shipped, running at one site |
| Windows 10/11 (Docker Desktop) | Old PC as probe | Windows package, `check.ps1` | Packaged, running at one site, untested on a clean machine; one unexplained heartbeat gap |
| Raspberry Pi 3/4 (Pi OS) | Wired always-on probe | Pi guide, cron | Tested on a Pi 3 (Raspberry Pi OS Lite 64-bit, Debian 13); a longer comparison with a Mac probe is in progress |
| Ubuntu / other Linux | Old mini-PC or laptop | Same as Pi | Planned (should work as Pi; not tested) |

## 8. Roadmap, in order

1. **Setup parity**: guided setup for Linux/Pi, and setup and doctor for Windows. Release the status-page container and API v1 with them. *(Next.)*
2. **Properties viewer**: a list of properties and a page of cards, read-only over Tailscale.
3. **Use**: snooze, maintenance notes entered from the page, monthly report, downloadable report for the provider.
4. **Insight**: drift detection against a 4-week baseline; IPv6 where present.
5. **Hardening**: pinned images, uninstall command, a settings screen.

Open questions (owner decisions, not engineering):
- Whether the Mac reference site should accept the FileVault risk, buy a small UPS, or turn FileVault off.
- Where the Raspberry Pi goes (which property).
- Whether to tag a first release once Windows and Pi have been proven on real hardware.
