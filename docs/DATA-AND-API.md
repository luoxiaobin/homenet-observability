# HomeNet Sentinel: data and API reference

Written 2026-12-13; checked against a live probe's output. Companion to
[ARCHITECTURE.md](ARCHITECTURE.md) and [USE-CASES-AND-FEATURES.md](USE-CASES-AND-FEATURES.md).
Anything marked **(in development)** is written but not yet released in this repository. Anything marked **(target)** is not built.

Conventions: timestamps are Unix seconds (UTC). Delay is milliseconds. Loss is percent. `null` / `-` means "no measurement" (for example delay when every ping was lost), never zero.

## 1. Files on a probe

| Location | Purpose |
|---|---|
| `~/.config/homenet-sentinel/site.env` | Settings and secrets (mode 600). Keys listed in [ARCHITECTURE.md](ARCHITECTURE.md) section 10 |
| `~/.local/state/homenet-sentinel/` | All measurements and state (Windows: `windows/data/`) |
| `~/.local/share/homenet-sentinel/heartbeat.sh` | The deployed copy of the heartbeat |
| `~/Library/Logs/homenet-sentinel/` | Logs (Linux: `<state>/logs/`) |
| `~/Library/LaunchAgents/com.homenet-sentinel.{heartbeat,dashboard,digest}.plist` | Per-user agents (Mac) |

Environment overrides used by the scripts and by tests: `HB_CONF`, `HB_STATE_DIR`, `HB_LOG_DIR`, `HB_CONF_DIR`, `HB_DRY_RUN`, `DASH_PORT`, `GATUS_PORT`, `SITE`, `DASH_GW_NAME`, `DASH_ISP_NAME`, `DASH_ALLOWED_LOGIN` (and `GATUS_HOST`, `DASH_BIND` in development).

## 2. Measurement files

Both are append-only CSV with a header row, one row per heartbeat run (about every 60-67 s), one file per calendar month, deleted after 400 days.

### 2.1 `metrics-YYYY-MM.csv`

| Column | Type | Meaning |
|---|---|---|
| `ts` | int | Time the run started |
| `gw_loss` | float % | Loss over 10 pings to the router (`HUB_IP`) |
| `gw_ms` | float or `-` | Mean delay to the router; `-` when loss is 100 |
| `wan_loss` | float % | Loss over 10 pings to 1.1.1.1; if that is 100%, over 5 pings to 8.8.8.8 instead |
| `wan_ms` | float or `-` | Mean delay to the internet target |
| `monitor` | `ok` / `down` | Whether Gatus answered locally |
| `hc` | `ok` / `fail` | Whether the Healthchecks ping was accepted. `fail` during a real outage is expected; `fail` with `wan_loss` low means the alert path failed |

Example: `1797121589,0.0,5.127,0.0,8.157,ok,ok`

### 2.2 `extra-YYYY-MM.csv`

Separate file so readers of the main CSV never break. Joined to the main file by `ts`. Older files may have fewer columns: the heartbeat rewrites the header in place when it adds one; absent values read as null.

| Column | Type | Meaning |
|---|---|---|
| `ts` | int | Same run as the main row |
| `gw_jit` | float | Ping standard deviation (macOS `stddev`, Linux `mdev`) to the router, ms |
| `wan_jit` | float | Same, internet |
| `wan_max` | float | Worst single ping to the internet, ms |
| `dns_hub_ms` | float or `-` | One lookup of `www.google.com` through the router's resolver; `-` when `dig` is missing or the lookup fails |
| `dns_cf_ms` | float or `-` | Same through 1.1.1.1 (reference) |
| `https_ms` | float or `-` | Time to first byte of HTTPS `generate_204` from Google |
| `ip_changed` | 0 / 1 | Public address differs from the last check (checked every 10 min; the address itself is not stored here) |
| `upstream_loss` | float % or `-` | Loss over 5 pings to the ISP hub (`UPSTREAM_HUB_IP`); `-` if none configured. Recorded even when the internet is down |
| `upstream_ms` | float or `-` | Mean delay to the ISP hub |

Rows of the extras file are written after the Healthchecks ping and are skipped (except the ISP hub values) when `wan_loss` is 100.

### 2.3 State files (`<state>/`)

| File | Content | Served by API? |
|---|---|---|
| `last_run` | Unix time of the last run | indirectly (age) |
| `boot` | Boot time, used to tell "restarted" from "asleep" | no |
| `last_status` | `hc=.. mon=.. gw=..`, logged when it changes | no |
| `outage_start`, `outage_min`, `outage_gw_down`, `outage_up_down` | The running outage ledger; deleted at recovery | no |
| `public_ip`, `ip_checked` | Raw public address and when it was last checked | **never** (only a masked form) |
| `annotations.json` | Owner's notes, see 2.4 | as events |
| `run.lock/` | Directory lock; stale after 5 min | no |

### 2.4 `annotations.json`

Edited by hand. Times are local time on the probe. `to` is optional.

```json
[
  {"from": "2026-12-11 00:30", "to": "2026-12-11 01:30", "note": "Planned install tests"},
  {"from": "2026-12-12 09:00", "note": "Rebooted the ISP hub"}
]
```

Each note appears on the timeline as an event of type `note`, and any `reporting` event (alert path failed) that starts inside a noted window is hidden.

## 3. Definitions

All metrics are computed on demand from the CSVs over a window (24 h, 7 d or 30 d). Cadence is taken as 65 s.

| Term | Definition |
|---|---|
| Sample | One row of `metrics` |
| **Outage** | A span of samples with `wan_loss >= 90`; consecutive samples are one span unless more than 150 s apart. Duration is at least 60 s |
| Brief drop | An outage under 150 s |
| **Degraded** | A span with `20 <= wan_loss < 90` |
| Reporting gap | A span where `hc = fail` but `wan_loss < 90`: the internet was fine, the alert path was not |
| Probe gap | More than 300 s between samples (or since the last sample): the probe was off or asleep. Excluded from availability |
| **Scope** (of an outage) | `house` if any sample had `gw_loss >= 90`; else `isphub` if the ISP hub was `>= 90` loss in any sample; else `line` if the ISP hub was measured and answered; else `unknown` (no ISP hub data, or an outage from before it existed) |
| **Availability** | `100 * (1 - outage_seconds / (window - probe_gap_seconds))`, 3 decimals |
| Coverage | Percent of the window with samples, i.e. `100 * (window - gaps) / window` |
| p50 / p95 / p99 | Percentiles of `wan_ms` (internet delay), linear interpolation. `gw_p50` is the router's median |
| Jitter | Mean of `wan_jit` over the window (falls back to a computed value if extras are absent) |
| Loss | Mean of `wan_loss` over all samples, percent |
| Blips | Count of samples with `20 <= wan_loss < 90` |
| MTTR | Outage seconds divided by outage count |
| **Score** | 0-100: `50 * clamp((avail - 95) / 5) + 20 * clamp(1 - loss / 2) + 15 * clamp(1 - max(0, p95/p50 - 1.3) / 2) + 15 * clamp(1 - jitter / 20)` |

Score bands used for wording: 90+ excellent, 75-89 good, 50-74 fair, below 50 poor.

State logic for the page's pill: `bad` if the newest sample is older than 300 s ("Heartbeat is silent"), if Gatus does not answer, or if any of the four alerting checks (`gateway-ping`, `wan-ping-1.1.1.1`, `wan-https-google-204`, `dns-hub`) is failing; `warn` if any other check fails; else `ok`.

## 4. HTTP API (status server)

Base: `http://127.0.0.1:8787` on the probe (local only), or the private Tailscale address you serve it on. Read-only: every verb except GET returns `405`. If `DASH_ALLOWED_LOGIN` is set, requests without a matching `Tailscale-User-Login` header get `403`.
All responses carry `Cache-Control: no-store`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer` and a strict `Content-Security-Policy`.

| Method and path | Returns | Status |
|---|---|---|
| `GET /` | The status page (HTML) | main |
| `GET /healthz` | `ok` (text) | main |
| `GET /api/status?range=24h\|7d\|30d` | The full status object (section 4.1). Unknown range falls back to `24h` | main |
| `GET /api/v1/digest` | Plain-text weekly summary (section 4.2) | main |
| `GET /icon-180.png`, `/icon-512.png`, `/manifest.webmanifest` | Home-screen assets | main |
| `GET /api/v1/info` | Probe identity and data range | in development |
| `GET /api/v1/samples?since=<ts>` | Raw samples after `ts` | in development |
| `GET /api/v1/summary` | Small card for a multi-property viewer | in development |
| anything else | `404 not found` | |

`/api/status` is the page's own feed and is **not** a stable contract. The `v1` routes are the contract for other programs; `digest` is released; the rest are in development.

### 4.1 `GET /api/status`

Top level (real output, shortened):

```json
{
  "site": "home",
  "now": 1797131370,
  "age": 57,
  "state": ["ok", "All good"],
  "gatus": [ {"group":"1-lan","name":"upstream-hub-ping","ok":true,"ms":5.7,
              "ts":"2026-12-13T03:09:22Z","recent":[true,true,true,true,true,true,true,true]} ],
  "last": [1797131313, 0.0, 5.5, 0.0, 8.8, "ok", "ok", 0.4, 2.2, 15.8, 3, 8, 55, 0, 0.0, 5.6],
  "range": "24h",
  "sel": { "...": "same shape as a24" },
  "a24": {}, "a7": {}, "a30": {},
  "series": [[1797044970, 8.9, 6.0, 0.0, 0.0, null, null, null, null]],
  "hourly": [9.0, 8.8],
  "daily": [{"d":"2026-12-11","n":1250,"avail":97.91,"p95":10.1}],
  "tips": [{"level":"warn","title":"2 internet drops in 7 days","text":"Longest 28 min, total 30 min. ..."}],
  "headline": {"text":"Internet is working normally","sub":"Last drop: 1 min on Sat 12 Dec, 02:50, cause not recorded.","quality":"good"},
  "ip": {"masked":"76.67.x.x","cgnat":false},
  "health": {"items":[{"label":"Heartbeat","value":"every 67 s, longest gap 69 s in the last hour","level":"ok"}],
             "risks":["FileVault is on and the Mac restarts by itself after a power cut ..."]},
  "events": [{"type":"degraded","start":1797061873,"dur":68,"kind":"Packet loss up to 60%"}],
  "alerting": ["gateway-ping","wan-ping-1.1.1.1","wan-https-google-204","dns-hub"]
}
```

| Field | Meaning |
|---|---|
| `age` | Seconds since the newest sample; `null` if there is no data |
| `state` | `[level, text]`, level `ok`, `warn` or `bad` |
| `gatus` | One entry per Gatus check: `ok` (latest result), `ms`, `ts`, `recent` (last 8 results, oldest first). `null` as a whole if Gatus is unreachable |
| `last` | The newest merged sample, 16 positions (section 4.3) |
| `a24`, `a7`, `a30`, `sel` | Analysis blocks for the three windows and the selected one (section 4.4) |
| `series` | Up to about 300 points for the chart: `[t, wan_ms, gw_ms, worst wan_loss, worst gw_loss, dns_hub_ms, dns_cf_ms, https_ms, wan_jit]`, averaged per bucket; nulls where there was no data |
| `hourly` | 24 values: median internet delay per local hour of day over the last 7 days |
| `daily` | Per local day: samples `n`, availability, p95 |
| `tips` | `level` `ok`/`info`/`warn`/`bad`, `title`, `text`. Data-quality tips need at least 120 samples |
| `headline` | `text`, `sub`, and `quality` (`excellent`/`good`/`fair`/`poor`, present only when `state` is `ok`) |
| `ip` | `masked` (first two parts only) and `cgnat` (address is in the carrier-grade NAT range) |
| `health` | `items` (`label`, `value`, `level`) and `risks` (strings). Host facts such as FileVault are cached for an hour |
| `events` | Up to 40, newest first (section 4.5) |
| `alerting` | Which Gatus checks raise phone alerts |

### 4.2 `GET /api/v1/digest`

`text/plain; charset=utf-8`, five lines, for a push message:

```
Score 79/100
Internet available 98.914%
Drops: 2, total 30 min, longest 28 min (2 cause not recorded)
Latency median 8.7 ms, p95 10.2 ms. Packet loss 0.85%.
Needs attention: 2 internet drops in 7 days. Longest 28 min, total 30 min. ...
```

It describes the last 7 days. `scripts/weekly-digest.sh` posts this text to ntfy.

### 4.3 The merged sample (`last`, and `rows` in `/api/v1/samples`)

Positions are fixed. A row has 16 entries (older code produced 7 until extras were merged; missing values are `null`).

| Index | Name | Index | Name |
|---|---|---|---|
| 0 | `ts` | 8 | `wan_jit` |
| 1 | `gw_loss` | 9 | `wan_max` |
| 2 | `gw_ms` | 10 | `dns_hub_ms` |
| 3 | `wan_loss` | 11 | `dns_cf_ms` |
| 4 | `wan_ms` | 12 | `https_ms` |
| 5 | `monitor` | 13 | `ip_changed` |
| 6 | `hc` | 14 | `upstream_loss` |
| 7 | `gw_jit` | 15 | `upstream_ms` |

### 4.4 Analysis block (`a24`, `a7`, `a30`, `sel`)

If the window has no samples, only `since`, `samples` (0) and `events` (empty) are present.

| Field | Unit | Field | Unit |
|---|---|---|---|
| `since` | ts | `p50`, `p95`, `p99` | ms |
| `samples` | count | `gw_p50` | ms |
| `avail` | % | `jitter`, `wan_jit` | ms |
| `down_s` | s | `wan_max_p95` | ms |
| `outages` | count | `loss` | % |
| `longest_s`, `mttr_s` | s | `blips` | count |
| `coverage` | % | `dns_hub_p50`, `dns_hub_p95`, `dns_cf_p50` | ms |
| `probe_gaps`, `probe_gap_max_s` | count, s | `web_p50`, `web_p95` | ms |
| `hc_fail` | s of alert-path failure | `ip_changes` | count |
| `score` | 0-100 | `events` | list |

### 4.5 Event

```json
{"type": "outage", "start": 1796900000, "dur": 1702, "kind": "Beyond the ISP hub: fibre or provider network", "scope": "line"}
```

| `type` | Meaning | Extra fields |
|---|---|---|
| `outage` | Internet down | `scope`: `house`, `isphub`, `line`, `unknown` |
| `degraded` | Loss between 20% and 90% | none |
| `reporting` | Alert path failed while the internet was fine | none |
| `probe` | The probe itself was silent (asleep or off) | none |
| `ip` | Public address changed | `dur` is 0 |
| `note` | An annotation | `kind` holds the note text |

`dur` is seconds. `kind` is human wording; it uses the labels from `DASH_GW_NAME` and `DASH_ISP_NAME`. Do not parse `kind`; use `type` and `scope`.

### 4.6 In-development routes (target contract)

Versioned with `"api": 1` in every body; additive changes only within v1.

`GET /api/v1/info`
```json
{"api": 1, "site": "home", "now": 1797131370, "first_ts": 1796000000, "last_ts": 1797131313}
```

`GET /api/v1/samples?since=<ts>`: samples with `ts > since`, oldest first, at most 5000 per call. Returns `{"api":1,"site":"..","now":..,"rows":[ [16 values], ... ]}`. A consumer keeps the last `ts` it received and asks again, so a viewer can backfill after being offline. `since` defaults to 0. Rows carry 16 values (section 4.3).

`GET /api/v1/summary`
```json
{"api":1,"site":"home","now":1797131370,"age":57,"state":["ok","All good"],
 "score7":79,"avail7":98.914,"outages7":2,"p95_24h":10.3,"tip":{"level":"warn","title":"...","text":"..."}}
```

## 5. Gatus (the check engine)

Gatus has its own API, bound to `127.0.0.1:<GATUS_PORT>` (not exposed): `GET /api/v1/endpoints/statuses` returns the latest results per check. The status server and the doctor read it; nothing else does.

The shared `config/config.yaml` defines 10 checks, identical at every property:

| Group (as named in Gatus) | Check | Tests | Alerts to phone |
|---|---|---|---|
| `1-lan` | `gateway-ping` | ICMP to `HUB_IP` | yes |
| `1-lan` | `gateway-latency` | ICMP to `HUB_IP`, passes if under 20 ms (dashboard-only) | no |
| `1-lan` | `upstream-hub-ping` | ICMP to `UPSTREAM_HUB_IP` (falls back to `HUB_IP` when empty) | no |
| `2-wan` | `wan-ping-1.1.1.1`, `wan-ping-8.8.8.8` | ICMP; 8.8.8.8 also passes only under 40 ms | `1.1.1.1` yes, `8.8.8.8` no |
| `2-wan` | `wan-https-google-204`, `wan-https-apple` | HTTPS | Google yes, Apple no |
| `3-dns` | `dns-hub` | Lookup through the router's resolver | yes |
| `3-dns` | `dns-1.1.1.1` | Lookup through 1.1.1.1 | no |
| `3-dns` | `dns-hub-nxdomain` | A non-existent name through the router | no |

Note: `upstream-hub-ping` reads `UPSTREAM_HUB_IP`, the same setting the heartbeat uses. On a single-router setup it is left empty, and the check then duplicates `gateway-ping`.

## 6. Outbound messages

| To | When | Content (no keys or addresses) |
|---|---|---|
| Healthchecks `https://hc-ping.com/<key>/<slug>` and `/fail` | Every run | `site=.. host=.. gw_loss=.. gw_ms=.. wan_loss=.. wan_ms=.. mon=ok\|down` |
| ntfy `<NTFY_URL>/<topic>` | Gatus alert; outage report; weekly digest; install and doctor tests | A title and a sentence or short block of text |
| Public endpoints | Every run (and every 10 min for the address check) | Pings to 1.1.1.1 and 8.8.8.8; one DNS query each to the router and 1.1.1.1; one HTTPS request to Google; an HTTPS request to `1.1.1.1/cdn-cgi/trace` |

## 7. Compatibility and change rules

- **CSV columns are append-only.** New measurements go in new columns (or a new file), never reordering or renaming. Readers must tolerate missing trailing columns and `-` values.
- **`/api/v1/*` is the stable surface.** Additive changes only; a breaking change gets `/api/v2`. `/api/status` may change with the page.
- **Time is UTC seconds on the wire;** the page and the heatmap use the probe's local time zone for hour-of-day.
- **No secrets in any response.** Verified by pattern search on the 24 h, 7 d and digest outputs (`ntfy`, `hc_ping`, topic prefixes): no matches. Any new field must keep this true.
- **Retention:** 400 days of CSV. The status server reads only the newest two months of files and a 31-day window, so 30 d is the longest range it can answer today.
