# HomeNet Sentinel: architecture

Written 2026-12-12. Companion to [USE-CASES-AND-FEATURES.md](USE-CASES-AND-FEATURES.md); feature IDs (K1, P3, M2...) refer to that document.
Sections marked **(target)** describe what is designed but not built. Everything else describes the code as it is.

## 1. Design principles

1. **One self-contained probe per property.** A probe measures, records, alerts and presents on its own. Nothing central is needed for it to work.
2. **Two independent alarm paths.** The thing that watches the line must itself be watched by something that is not on the line (K3). That is the whole reason Healthchecks is in the design.
3. **Silence is a signal.** A probe that stops talking is treated as an outage, not as "no news".
4. **Read-only toward the network.** Ping, DNS and HTTPS only. No logins, scans or changes to routers.
5. **Plain files, plain tools.** POSIX shell, CSV, one stdlib Python file, Docker for the one third-party part. Anything can be inspected with `cat` and Excel, and runs on old machines.
6. **No central secrets, no central data.** Keys live in one private file on the probe. History never leaves the probe.
7. **Same logic on every platform.** Platform differences live in packaging (launchd, cron, containers), not in the measuring code.

## 2. System context

```
                         PROPERTY (one probe host: Mac / Windows PC / Pi / Linux box)
   +-----------------------------------------------------------------------------------+
   |                                                                                   |
   |   devices -- Wi-Fi/LAN --> [ your router ] --> [ ISP hub (optional) ] --> fibre --+--> internet
   |                                  ^                    ^                           |
   |                                  | ping               | ping                      |
   |   +------------------------------+--------------------+-------------+             |
   |   |  PROBE HOST                                                       |            |
   |   |   Gatus (container)    heartbeat.sh (every 60 s)   status server  |            |
   |   |        \                   |        \                 ^           |            |
   |   |         '---- reads <------'         '--> state files-'           |            |
   |   +-----|--------------------|----------------------------|-----------+            |
   +---------|--------------------|----------------------------|------------------------+
             | push on failure    | "alive" ping + /fail       | read-only, private
             v                    v                            v
        [ ntfy.sh ]         [ Healthchecks.io ]          [ Tailscale ] --> owner's phone
             |                    | DOWN email if silent
             +----> owner's phone <+
```

External parties and what each receives:

| Party | Receives | Why |
|---|---|---|
| Healthchecks.io | A small text body once a minute (site, host, loss and delay figures, engine state) | Independent "is the probe alive" alarm |
| ntfy.sh | Alert and report messages, on a random private topic | Push to the owner's phone |
| Public targets (1.1.1.1, 8.8.8.8, Google, Apple) | Pings, DNS queries, small HTTPS requests | The measurements |
| The router and ISP hub | Pings only | Locating the fault |
| Tailscale | Nothing from us; it carries the owner's own connection to the status page | Private remote access |

## 3. Components (per probe)

| Component | What it is | Runs as | Reads | Writes | If it dies |
|---|---|---|---|---|---|
| **Gatus** | Open-source check engine, 10 checks, pings and web and DNS tests, own UI and API | Docker container `homenet-gatus`, restart `unless-stopped`, 0.25 CPU / 128 MB | `config/config.yaml` (hot-reloaded), env | its own data volume; ntfy pushes | Heartbeat notices (`mon=down`) and sends `/fail` within a minute |
| **heartbeat.sh** | POSIX shell, runs once a minute; the measuring and bookkeeping core | launchd agent (Mac), cron (Linux/Pi), container loop (Windows) | `site.env`, state files | CSVs, state files, log; Healthchecks and ntfy | Silence: Healthchecks emails after about 4 minutes |
| **Status server** | One stdlib Python file (`dashboard/server.py`), GET only | launchd agent `com.homenet-sentinel.dashboard` (Mac), systemd user service (Linux/Pi), container (planned for Windows) | CSVs and state files, Gatus API, host facts | nothing (health facts cached for 1 h in memory) | Page unreachable; monitoring unaffected. `doctor` reports it |
| **Weekly digest** | `scripts/weekly-digest.sh`, fetches `/api/v1/digest` and posts to ntfy | launchd agent (Mac) or cron (Linux/Pi), Sundays 18:00 | status server | ntfy | No digest; nothing else affected |
| **setup / install** | Guided setup, installers, per-OS | Run by hand | `site.env` | `site.env` (non-secret keys), agents, containers | n/a |
| **doctor** | Read-only diagnosis | Run by hand | everything above | nothing | n/a |

Isolation between components is by files: the heartbeat and Gatus never call the status server, and the status server never calls the heartbeat.
The only coupling is shared files and, in one direction, the status server reading Gatus's API.

## 4. Runtime behaviour

### 4.1 The minute loop (`heartbeat.sh`)

```
 start (lock) -> measure -> gap check -> ping Healthchecks -> ledger -> record -> extras -> end
```

1. **Lock.** `mkdir` lock, stale after 5 minutes, so overlapping runs cannot double-write.
2. **Measure.** 10 pings to the router and to 1.1.1.1 (falls back to 8.8.8.8 if all lost), 5 to the ISP hub if `UPSTREAM_HUB_IP` is set. Loss, mean, max, jitter (stddev or mdev). Check that Gatus answers locally.
3. **Gap check.** Compare now with `last_run` and boot time: a gap over 3 minutes is labelled *off/rebooted* or *asleep/stopped*.
4. **Report.** Ping Healthchecks: success if Gatus answers, `/fail` if not. Failure to reach Healthchecks means `hc=fail`.
5. **Outage ledger.** While `hc=fail`, keep counters: minutes, minutes the router was unreachable, minutes the ISP hub was unreachable. When Healthchecks is reachable again, send one ntfy outage report and clear the ledger.
6. **Record.** Append one row to `metrics-YYYY-MM.csv`.
7. **Extras** (skipped when the internet is fully down): DNS time via the router and via 1.1.1.1, web time to first byte, public address check every 10 minutes. Appended to a separate `extra-YYYY-MM.csv`. They run after the Healthchecks ping so they can never delay it.

### 4.2 Outage classification (K5, P2)

The probe can only report after the line returns, so classification uses what the ledger counted during the outage.

| Router unreachable | ISP hub unreachable | Meaning | Report says |
|---|---|---|---|
| throughout | n/a | The break is inside the house (router off, cable, Wi-Fi) | gateway unreachable throughout |
| no | throughout | Router fine; the provider's box is off or crashed, or the cable between them | ISP hub did not answer |
| no | no | Both answered while the internet was gone: the fault is beyond the provider's box | the line beyond the ISP hub |
| (no ISP hub configured) | n/a | Router answered | hub answered throughout, ISP line or upstream |
| host gap > 3 min | n/a | The probe itself was off or asleep | host was off or asleep |

Records are stored as scope `house`, `isphub`, `line`, or `unknown` for outages from before the classifier existed.

### 4.3 Four alert paths

| Path | Trigger | Route | Latency | Covers |
|---|---|---|---|---|
| A | A Gatus check fails or recovers (router ping, internet ping, web, router DNS) | Gatus to ntfy | seconds to a few minutes | Line problems while the probe is up |
| B | Heartbeat stops arriving | Healthchecks timer to email | about 4 minutes | Probe off or asleep, or the whole line down |
| C | Gatus down | heartbeat `/fail` to Healthchecks to email | about 1 minute | The check engine failing |
| D | Outage ends | heartbeat to ntfy | at recovery | The after-the-fact explanation |

A and B overlap on purpose: A is fast and specific; B works when everything on the probe is gone.

### 4.4 A status-page request

Browser to Tailscale to `127.0.0.1:8787`. The server reads the monthly CSVs, merges the extras by timestamp, asks Gatus for current check state,
computes everything on demand (availability, percentiles, score, events, tips, headline, health) and returns JSON; the page draws it.
Nothing is stored by the server; there is no database. A 30-day request reads about one month of one-minute rows.

## 5. Data architecture

All state is under `~/.local/state/homenet-sentinel/` (Mac and Pi), or the `data` folder next to the Windows compose file.

| File | Written by | Content | Retention |
|---|---|---|---|
| `metrics-YYYY-MM.csv` | heartbeat | `ts,gw_loss,gw_ms,wan_loss,wan_ms,monitor,hc` (ms is `-` when loss is 100) | 400 days |
| `extra-YYYY-MM.csv` | heartbeat | `ts,gw_jit,wan_jit,wan_max,dns_hub_ms,dns_cf_ms,https_ms,ip_changed,upstream_loss,upstream_ms` (the last two columns are the ISP-hub loss and delay) | 400 days |
| `last_run`, `boot`, `last_status` | heartbeat | gap detection and change logging | overwritten |
| `outage_*` | heartbeat | the running outage ledger | cleared at recovery |
| `public_ip`, `ip_checked` | heartbeat | raw public address (never served), last check time | overwritten |
| `annotations.json` | the owner, by hand | notes shown on the timeline | permanent |
| log | heartbeat | state changes | rotated at 512 KB |

Design choices behind it:
- **CSV, not a database.** Append-only, survives crashes, opens in Excel, 170 KB a month. A second file for new columns means older readers never break; the header of the extras file upgrades in place.
- **Timestamps are Unix seconds**; no time zone is stored. The reader decides the display zone.
- **Privacy tiers:** raw address stays on disk only; the API serves a masked address and a changed flag; keys and topic never appear in any file the server reads.

## 6. Failure modes

| What fails | Who notices | How the owner learns | Recovery |
|---|---|---|---|
| Internet line down | Gatus, heartbeat | Path A push if ntfy is reachable (it is not, during an outage: arrives on recovery), path B email, outage report on recovery | Automatic |
| Router off | Gatus, heartbeat | Same; report says "inside the house" | Automatic |
| Provider's box off | Gatus, heartbeat | Same; report says "ISP hub" | Automatic |
| Probe powered off or asleep | Healthchecks | Path B email | Manual unless auto-restart works |
| Power cut with FileVault on (Mac) | Healthchecks | Path B email; Mac waits at the unlock screen | Manual login |
| Gatus crashes | heartbeat | Path C email | Docker restarts it |
| Docker not running | heartbeat | Path C email | Manual |
| Heartbeat agent unloaded | Healthchecks | Path B email | Doctor shows it; rerun installer |
| Status server dies | doctor | Not alerted; the page is just unreachable | launchd restarts it (`KeepAlive`) |
| Healthchecks.io down | heartbeat | Looks like an outage to the probe (`hc=fail`); reported as an outage and corrected by the next success | Automatic |
| Wrong Healthchecks name (hostname drift) | Healthchecks | False outage and a wrong report; fixed by pinning `HC_SLUG` | Pinned at install since 2026-12-11 |

## 7. Security model

| Boundary | Control |
|---|---|
| Network facing the home | Probe only sends pings, DNS and HTTPS outward; accepts nothing from the LAN. Gatus and the status server bind to `127.0.0.1` |
| Remote viewing | Tailscale serve (private network, owner's devices only, HTTPS); no public address, no port forwarding. Optional header check restricts to a named Tailscale login |
| Status server | GET only (other verbs get 405); default-deny content-security policy (inline script and style are allowed because the page is a single file); no user input reaches a shell or the filesystem; static files from a fixed list |
| Secrets | `site.env` mode 600 in a mode 700 folder; read by key name, never sourced into other tools' environments beyond the heartbeat and installer; never printed, logged, committed or served. Keys are typed by the owner, hidden at the prompt; the Healthchecks API key is used once and not stored |
| Third-party data | Only the Healthchecks body and ntfy messages leave the house, and they contain no addresses; the public IP is fetched from a public trace endpoint and kept local |
| Containers | Status container (target) runs read-only, all capabilities dropped, non-root, state mounted read-only |
| Repo | `site.env`, CSVs and annotations are not tracked |

Residual risks: anyone with the ntfy topic can read and send to it (it is random and private, but it is a bearer secret); a Tailscale-device compromise exposes the status page; the Healthchecks ping key can ping every check in its project.

## 8. Platform packaging

The measuring code is the same file on every platform. Only the wrapper differs.

| | macOS (reference) | Windows (packaged) | Raspberry Pi / Linux (tested on a Pi 3) |
|---|---|---|---|
| Gatus | Docker (OrbStack or Docker Desktop), compose file in repo root | Docker Desktop, compose in `windows/` | Docker Engine, compose in repo root |
| heartbeat | launchd agent, every 60 s | Alpine container with `heartbeat.sh` unchanged | cron every minute |
| Status server | launchd agent (`python3`) | container (built, not merged) | systemd user service (`dashboard/install-dashboard-linux.sh`), with linger so it starts at boot |
| Install | `setup.sh` (guided), `install.sh` | `windows/` README and `check.ps1` | `install.sh` plus `pi/README.md` |
| State | `~/.local/state/homenet-sentinel` | `windows/data` | same as macOS path |
| Known gaps | FileVault and sleep must be set by the owner | Docker Desktop ICMP through NAT untested; auto sign-in after reboot | no battery clock (first minute after a power cut can look odd); SD-card wear; wired is strongly preferred |

Two cross-platform facts shaped the code: macOS `hostname -s` follows the network and is not a stable identifier (hence the pinned `HC_SLUG`), and `ping` flags and output differ between macOS and Linux (hence the small parsing in `probe()` and the `-t` versus `-w` handling).

## 9. Multi-property architecture (target)

Agreed direction: the owner declares how many properties they have and each runs on whatever old machine is there. Easy configuration is a requirement.

```
   Property A probe   Property B probe   Property C probe        (each fully self-contained)
        |                  |                  |
        |  read-only API over Tailscale (summary, samples since T)
        '--------+---------'------------------'
                 v
          [ Viewer: a page that lists the properties ]  <-- owner's phone / any probe's own page
                 |
        Healthchecks stays the independent alarm for each probe
```

- **The viewer holds no authority.** It is a page plus a small list of properties (name, private address). It reads each probe's read-only summary and shows one card per property: score, state, last seen. A property that is unreachable shows as unreachable; the others are unaffected.
- **No central database is required.** History stays on each probe. An optional cache on the viewer is a later convenience, not a dependency. (This replaces the earlier sketch of a hub pulling everything into one SQLite file; revisit only if cross-site analysis needs it.)
- **API v1** (built on a branch): `/api/v1/info`, `/api/v1/samples?since=` (a cursor, so a consumer can backfill after its own outage), `/api/v1/summary`, `/api/v1/digest`. Only `digest` is on `main`.
- **Setup per property** is the same command on each machine. Adding a property to the viewer means adding its address to the list. Each probe keeps its own Healthchecks check, named after the property.
- **Auth:** private network membership, as today; the viewer authenticates to nothing else. A per-property read token is an option if a single Tailscale network is shared with others.
- **Open decisions:** where the viewer lives by default (every probe, or a chosen one); whether the list is a file or a page; how an unreachable probe is distinguished from "the viewer is offline" (the Healthchecks state is the arbiter).

## 10. Configuration model

One file per probe: `~/.config/homenet-sentinel/site.env`, mode 600. `KEY=value`, values with spaces quoted.

| Key | Secret | Set by | Purpose |
|---|---|---|---|
| `SITE` | no | setup | Property name; appears in alerts and the Healthchecks name |
| `HUB_IP` | no | setup (detected) | The router the probe pings |
| `UPSTREAM_HUB_IP` | no | setup (detected) | Optional second box behind the router ("the ISP hub"); also used by Gatus's `upstream-hub-ping` check, which falls back to `HUB_IP` when this is empty |
| `GATUS_PORT` | no | setup (free port) | Local port of Gatus |
| `TZ_NAME` | no | setup (detected) | Time zone for Gatus |
| `DASH_GW_NAME`, `DASH_ISP_NAME` | no | setup | Words the page uses for the router and the provider's box |
| `NTFY_TOPIC`, `NTFY_URL` | topic yes | installer generates | Push destination |
| `HC_PING_KEY` | yes | owner types | Healthchecks project ping key |
| `HC_SLUG` | no | installer | Pins the check name |
| `HB_SIMULATE_DOWN`, `HB_DRY_RUN` | no | owner | Test switches; the doctor warns if left on |

Gatus's checks live in one shared `config/config.yaml`, identical at every property and parameterised by the keys above.

## 11. Decisions and why

| Decision | Alternatives rejected | Reason |
|---|---|---|
| Gatus for checks | Uptime Kuma, Prometheus stack | One small container, config as a file, native ntfy alerts, tiny footprint |
| Healthchecks.io dead-man's switch | Self-hosted monitor, email from the probe | Must live outside the house and outside the probe; free; silence-based |
| Heartbeat as shell, separate from Gatus | Doing it all in Gatus | Gatus sends one ping per check; per-minute loss, jitter and an outage ledger need ten pings and state. Also gives the second alarm path |
| CSV files, no database | SQLite, time-series DB | Zero dependencies, human readable, trivially backed up, small |
| Status server in stdlib Python | A web framework, Grafana | No install step, 33 MB, easy to audit |
| Read-only API, GET only | Dashboards with controls | Smallest attack surface; the owner changes settings in a file or the setup script |
| Loopback binding plus Tailscale | Port forwarding, a cloud relay, Cloudflare tunnel | No public exposure and no account to trust beyond one the owner already uses |
| Classify after recovery | Real-time classification | The probe cannot talk to anyone during an outage; the ledger is the evidence |
| Same code on every OS, wrappers differ | Native apps per OS | One thing to test and fix |

## 12. Known limitations and technical debt

- The cause of an outage is only known after it ends, and only as well as the probe's position allows. A Wi-Fi-connected probe cannot cleanly separate router trouble from line trouble.
- Separating "provider's box" from "line" needs a second device behind the router. With the router as the only device, the report says "ISP line or upstream".
- Gatus uses the `:stable` tag; it is not pinned.
- `heartbeat.sh` makes ten pings a minute to the router, in addition to Gatus's check: small, but nonzero, load on a weak router.
- The two CSVs are joined by timestamp with a tolerance, not a key; a rare missed write leaves a hole, never a wrong value.
- `annotations.json` is edited by hand.
- Guided setup (`setup.sh`) is macOS only; on Linux/Pi you follow `pi/README.md` by hand, and Windows is manual. The doctor runs on macOS and Linux/Pi.
- Several features in the roadmap (snooze, drift detection, reports, viewer) have no code yet.
- The status page is verified in a desktop browser pane, not yet on every phone browser.
- The Windows probe at one site went silent once for a reason not yet found; the heartbeat logs there have not been inspected.
