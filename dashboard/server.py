#!/usr/bin/env python3
"""HomeNet Sentinel status page: read-only, stdlib only, binds to 127.0.0.1.

Put Tailscale in front of it (`tailscale serve`); never expose it directly.
It reads: the Gatus API on localhost, the heartbeat CSV, the heartbeat log.
It never reads site.env and never serves keys, topics or raw files.

Env: DASH_PORT (8787) SITE GATUS_PORT (8080) HB_STATE_DIR HB_LOG_DIR
     DASH_ALLOWED_LOGIN  optional; if set, require this Tailscale login
                         (header added by `tailscale serve`).
"""
import csv, glob, json, os, re, subprocess, time, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOME = os.path.expanduser("~")
PORT = int(os.environ.get("DASH_PORT", "8787"))
SITE = re.sub(r"[^A-Za-z0-9_-]", "", os.environ.get("SITE", "site"))[:40] or "site"
GATUS = "http://127.0.0.1:%d/api/v1/endpoints/statuses" % int(os.environ.get("GATUS_PORT", "8080"))
STATE = os.environ.get("HB_STATE_DIR", HOME + "/.local/state/homenet-sentinel")
LOGD = os.environ.get("HB_LOG_DIR", HOME + "/Library/Logs/homenet-sentinel")
ALLOWED = os.environ.get("DASH_ALLOWED_LOGIN", "").strip().lower()
GW_NAME = os.environ.get("DASH_GW_NAME", "your router")        # the first device the probe reaches
ISP_NAME = os.environ.get("DASH_ISP_NAME", "the ISP hub")      # the ISP box behind it, when there is one
HERE = os.path.dirname(os.path.abspath(__file__))
ALERTING = ["gateway-ping", "wan-ping-1.1.1.1", "wan-https-google-204", "dns-hub"]


def gatus():
    try:
        with urllib.request.urlopen(GATUS, timeout=4) as r:
            data = json.load(r)
    except Exception:
        return None
    out = []
    for e in data:
        res = (e.get("results") or [])[-8:]
        last = res[-1] if res else {}
        out.append({
            "group": str(e.get("group", ""))[:40],
            "name": str(e.get("name", ""))[:60],
            "ok": bool(last.get("success")),
            "ms": round((last.get("duration") or 0) / 1e6, 1),
            "ts": last.get("timestamp", ""),
            "recent": [bool(x.get("success")) for x in res],
        })
    out.sort(key=lambda x: (x["group"], x["name"]))
    return out


def num(x):
    try:
        v = float(x)
        return v if v == v else None
    except (TypeError, ValueError):
        return None


_cache = {}


def load_rows(days=31):
    """All probe samples for the last `days` days: [ts, gw_loss, gw_ms|None, wan_loss, wan_ms|None, monitor, hc]."""
    files = sorted(glob.glob(STATE + "/metrics-*.csv"))[-2:]
    key = tuple((f, os.path.getmtime(f)) for f in files if os.path.exists(f))
    hit = _cache.get("rows")
    if hit and hit[0] == key and time.time() - hit[2] < 20:
        return hit[1]
    cut = time.time() - days * 86400
    rows = {}
    for f in files:
        try:
            with open(f, newline="", errors="replace") as fh:
                for r in csv.DictReader(fh):
                    try:
                        t = int(r["ts"])
                    except (KeyError, ValueError, TypeError):
                        continue
                    if t < cut:
                        continue
                    gl, wl = num(r.get("gw_loss")), num(r.get("wan_loss"))
                    if gl is None or wl is None:
                        continue
                    rows[t] = [t, gl, num(r.get("gw_ms")), wl, num(r.get("wan_ms")),
                               r.get("monitor", ""), r.get("hc", "")]
        except OSError:
            continue
    ex = {}
    for f in sorted(glob.glob(STATE + "/extra-*.csv"))[-2:]:
        try:
            with open(f, newline="", errors="replace") as fh:
                for r in csv.DictReader(fh):
                    try:
                        ex[int(r["ts"])] = [num(r.get(k)) for k in
                                            ("gw_jit", "wan_jit", "wan_max", "dns_hub_ms", "dns_cf_ms", "https_ms", "ip_changed", "upstream_loss", "upstream_ms")]
                    except (KeyError, ValueError, TypeError):
                        continue
        except OSError:
            continue
    for k, r in rows.items():
        r.extend(ex.get(k, [None] * 9))
    out = [rows[k] for k in sorted(rows)]
    _cache["rows"] = (key, out, time.time())
    return out


def notes():
    """User notes in STATE/annotations.json: [{"from": "YYYY-MM-DD HH:MM", "to": "...", "note": "text"}]. Local time."""
    try:
        with open(STATE + "/annotations.json") as f:
            raw = json.load(f)
    except (OSError, ValueError):
        return []
    out = []
    for n in raw if isinstance(raw, list) else []:
        try:
            a = int(time.mktime(time.strptime(str(n["from"]), "%Y-%m-%d %H:%M")))
            b = int(time.mktime(time.strptime(str(n.get("to", n["from"])), "%Y-%m-%d %H:%M")))
            out.append((a, max(a, b), str(n.get("note", ""))[:200]))
        except (KeyError, ValueError):
            continue
    return out


def pct(vals, p):
    if not vals:
        return None
    v = sorted(vals)
    i = (len(v) - 1) * p / 100.0
    lo, hi = int(i), min(int(i) + 1, len(v) - 1)
    return round(v[lo] + (v[hi] - v[lo]) * (i - lo), 1)


def jitter(rows):
    d = [abs(b[4] - a[4]) for a, b in zip(rows, rows[1:])
         if a[4] is not None and b[4] is not None and b[0] - a[0] < 150]
    return round(sum(d) / len(d), 2) if d else None


CADENCE = 65


def spans(rows, pred, maxgap=150):
    out, cur, last = [], None, None
    for r in rows:
        if cur and r[0] - last > maxgap:
            out.append((cur[0], last + CADENCE, cur[1])); cur = None
        if pred(r):
            if cur is None:
                cur = [r[0], [r]]
            else:
                cur[1].append(r)
            last = r[0]
        elif cur:
            out.append((cur[0], r[0], cur[1])); cur = None
        if cur is None:
            last = r[0]
    if cur:
        out.append((cur[0], last + CADENCE, cur[1]))
    return out


def analyse(rows, now, since):
    rows = [r for r in rows if r[0] >= since]
    res = {"since": since, "samples": len(rows), "events": []}
    if not rows:
        return res
    gaps = []
    for a, b in zip(rows, rows[1:]):
        if b[0] - a[0] > 300:
            gaps.append((a[0], b[0]))
    if now - rows[-1][0] > 300:
        gaps.append((rows[-1][0], now))
    for s, e, rs in spans(rows, lambda r: r[3] >= 90):
        dur = max(e - s, 60)
        known = [x[14] for x in rs if len(x) > 14 and x[14] is not None]
        if any(x[1] >= 90 for x in rs):
            scope, kind = "house", GW_NAME[0].upper() + GW_NAME[1:] + " unreachable: inside the house"
        elif known and max(known) >= 90:
            scope, kind = "isphub", ISP_NAME[0].upper() + ISP_NAME[1:] + " unreachable: its power, a crash, or the cable to it"
        elif known:
            scope, kind = "line", "Beyond " + ISP_NAME + ": fibre or provider network"
        else:
            scope, kind = "unknown", "Internet down, " + GW_NAME + " reachable (cause not recorded then)"
        if dur < 150:
            kind = "Brief drop. " + kind
        res["events"].append({"type": "outage", "start": s, "dur": dur, "kind": kind, "scope": scope})
    for s, e, rs in spans(rows, lambda r: 20 <= r[3] < 90):
        res["events"].append({"type": "degraded", "start": s, "dur": max(e - s, 60),
                              "kind": "Packet loss up to %d%%" % max(x[3] for x in rs)})
    for s, e, rs in spans(rows, lambda r: r[6] == "fail" and r[3] < 90):
        res["events"].append({"type": "reporting", "start": s, "dur": max(e - s, 60),
                              "kind": "Alert path failed, internet was fine"})
    nts = notes()
    if nts:
        # alert-path problems during a noted known issue are not counted; the note itself is listed instead
        res["events"] = [x for x in res["events"] if not (x["type"] == "reporting" and any(a - 120 <= x["start"] <= b for a, b, _ in nts))]
        for a, b, txt in nts:
            if b >= since and a <= now:
                res["events"].append({"type": "note", "start": a, "dur": b - a, "kind": txt})
    for s, e in gaps:
        res["events"].append({"type": "probe", "start": s, "dur": e - s,
                              "kind": "Probe offline (host asleep or off)"})
    res["events"].sort(key=lambda x: -x["start"])
    window = max(1, rows[-1][0] - rows[0][0] + CADENCE)
    gapsec = sum(e - s for s, e in gaps)
    down = sum(x["dur"] for x in res["events"] if x["type"] == "outage")
    outs = [x for x in res["events"] if x["type"] == "outage"]
    ms = [r[4] for r in rows if r[4] is not None]
    gms = [r[2] for r in rows if r[2] is not None]
    col = lambda i: [r[i] for r in rows if r[i] is not None]
    wj = col(8)
    res["ip_changes"] = int(sum(col(13)))
    for r in rows:
        if r[13]:
            res["events"].append({"type": "ip", "start": r[0], "dur": 0, "kind": "Public IP address changed"})
    res["events"].sort(key=lambda x: -x["start"])
    res.update({
        "dns_hub_p50": pct(col(10), 50), "dns_hub_p95": pct(col(10), 95), "dns_cf_p50": pct(col(11), 50),
        "web_p50": pct(col(12), 50), "web_p95": pct(col(12), 95),
        "wan_jit": round(sum(wj) / len(wj), 2) if wj else None, "wan_max_p95": pct(col(9), 95),
        "avail": round(100.0 * (1 - down / max(1, window - gapsec)), 3),
        "down_s": down, "outages": len(outs),
        "longest_s": max([x["dur"] for x in outs] or [0]),
        "mttr_s": int(down / len(outs)) if outs else 0,
        "p50": pct(ms, 50), "p95": pct(ms, 95), "p99": pct(ms, 99),
        "gw_p50": pct(gms, 50), "jitter": (round(sum(wj) / len(wj), 2) if wj else jitter(rows)),
        "loss": round(sum(r[3] for r in rows) / len(rows), 2),
        "blips": sum(1 for r in rows if 20 <= r[3] < 90),
        "coverage": round(min(100.0, 100.0 * (window - gapsec) / window), 1),
        "probe_gaps": len(gaps), "probe_gap_max_s": max([e - s for s, e in gaps] or [0]),
        "hc_fail": sum(x["dur"] for x in res["events"] if x["type"] == "reporting"),
    })
    clamp = lambda x: max(0.0, min(1.0, x))
    p50, p95 = res["p50"] or 0, res["p95"] or 0
    ratio = (p95 / p50) if p50 else 1
    res["score"] = round(50 * clamp((res["avail"] - 95) / 5) + 20 * clamp(1 - res["loss"] / 2)
                         + 15 * clamp(1 - max(0, ratio - 1.3) / 2)
                         + 15 * clamp(1 - (res["jitter"] or 0) / 20))
    return res


def hourly(rows, days=7):
    cut = time.time() - days * 86400
    b = [[] for _ in range(24)]
    for r in rows:
        if r[0] >= cut and r[4] is not None:
            b[time.localtime(r[0]).tm_hour].append(r[4])
    return [pct(x, 50) for x in b]


def daily(rows, days=14):
    out = {}
    for r in rows:
        d = time.strftime("%Y-%m-%d", time.localtime(r[0]))
        out.setdefault(d, []).append(r)
    res = []
    for d in sorted(out)[-days:]:
        rs = out[d]
        down = sum(e - s for s, e, _ in spans(rs, lambda r: r[3] >= 90))
        ms = [r[4] for r in rs if r[4] is not None]
        res.append({"d": d, "n": len(rs), "avail": round(100.0 * (1 - down / max(1, len(rs) * CADENCE)), 2),
                    "p95": pct(ms, 95)})
    return res


def series(rows, since, buckets=300):
    rows = [r for r in rows if r[0] >= since]
    if not rows:
        return []
    step = max(CADENCE, int((time.time() - since) / buckets))
    acc = {}
    for r in rows:
        acc.setdefault(int((r[0] - since) // step), []).append(r)
    out = []
    for k in sorted(acc):
        rs = acc[k]
        ms = [x[4] for x in rs if x[4] is not None]
        gm = [x[2] for x in rs if x[2] is not None]
        av = lambda i: (lambda v: round(sum(v) / len(v), 1) if v else None)([x[i] for x in rs if x[i] is not None])
        out.append([since + k * step, round(sum(ms) / len(ms), 1) if ms else None,
                    round(sum(gm) / len(gm), 1) if gm else None, max(x[3] for x in rs), max(x[1] for x in rs),
                    av(10), av(11), av(12), av(8)])
    return out


def tips(a7, a24, a30, hours, eps, age, cgnat=False):
    t = []
    add = lambda lvl, title, text: t.append({"level": lvl, "title": title, "text": text})
    mins = lambda s: ("%d min" % round(s / 60)) if s < 5400 else ("%.1f h" % (s / 3600))
    if eps:
        down = [e["name"] for e in eps if not e["ok"]]
        if down:
            add("bad", "Failing right now", ", ".join(down) + ". Check the hub and cables first, then restart the hub if it persists.")
    if a7.get("outages"):
        n = a7["outages"]
        sc = {}
        for x in a7["events"]:
            if x["type"] == "outage":
                sc[x.get("scope", "unknown")] = sc.get(x.get("scope", "unknown"), 0) + 1
        why = []
        if sc.get("line"):
            why.append("%d beyond %s (fibre or provider network): report these to your provider" % (sc["line"], ISP_NAME))
        if sc.get("isphub"):
            why.append("%d where %s itself stopped answering: check its power and the cable to your router" % (sc["isphub"], ISP_NAME))
        if sc.get("house"):
            why.append("%d inside the house: check %s power and cabling" % (sc["house"], GW_NAME))
        if sc.get("unknown"):
            why.append("%d older, cause not recorded" % sc["unknown"])
        add("warn" if n < 3 else "bad", "%d internet drop%s in 7 days" % (n, "" if n == 1 else "s"),
            "Longest %s, total %s. %s. Use the Service report on the dashboard when you contact your provider." % (
                mins(a7["longest_s"]), mins(a7["down_s"]), "; ".join(why)))
    elif a7.get("samples", 0) > 500:
        add("good", "No internet drops in 7 days", "Availability %s%%." % a7["avail"])
    if a7.get("blips", 0) >= 5:
        add("warn", "Short packet-loss bursts", "%d one-minute samples with 20%% or more loss in 7 days. Calls and games feel these "
            "before any alert fires. Check ethernet cables, hub placement, and try a hub reboot at a quiet time." % a7["blips"])
    if a7.get("hc_fail"):
        add("info", "Alert path was down while internet worked",
            "%s in total where Healthchecks could not be reached but the internet answered. These are not outages. "
            "They usually mean a wrong key or slug, or DNS trouble." % mins(a7["hc_fail"]))
    if a7.get("probe_gaps"):
        tip = ("After a power cut a FileVault Mac waits at the unlock screen, so keep it on a UPS or turn FileVault autorestart off."
               if os.uname().sysname == "Darwin" else
               "Check the power supply and that the heartbeat is scheduled (run: sh scripts/doctor.sh).")
        add("warn", "Monitoring gaps", "%d period(s) with no data, longest %s. Probably the host slept or was off. %s" % (
                a7["probe_gaps"], mins(a7["probe_gap_max_s"]), tip))
    h = [(v, i) for i, v in enumerate(hours) if v is not None]
    if len(h) >= 12:
        hi, lo = max(h), min(h)
        if lo[0] and hi[0] / lo[0] > 1.4 and hi[0] - lo[0] > 3:
            add("info", "Slowest around %02d:00" % hi[1], "Median latency %.1f ms then versus %.1f ms at %02d:00. Evening "
                "congestion is common. Use ethernet for anything important then." % (hi[0], lo[0], lo[1]))
    if a24.get("p95") and a7.get("p95") and a24["samples"] > 200 and a7["samples"] > 1500:
        if a24["p95"] > 1.3 * a7["p95"] and a24["p95"] - a7["p95"] > 3:
            add("warn", "Latency trending up", "95th percentile is %.1f ms over 24 h against %.1f ms over 7 days." % (a24["p95"], a7["p95"]))
    if a7.get("dns_hub_p50") and a7.get("dns_cf_p50") and a7["dns_hub_p50"] > 30 and a7["dns_hub_p50"] > 2 * a7["dns_cf_p50"]:
        add("warn", "Slow DNS on the hub", "Name lookups through your hub take %d ms (median) against %d ms via 1.1.1.1. "
            "Pages feel slow even when the line is fine. Try setting the hub's DNS to 1.1.1.1 and 8.8.8.8." % (a7["dns_hub_p50"], a7["dns_cf_p50"]))
    if a7.get("web_p95") and a7["web_p95"] > 500:
        add("warn", "Slow web responses", "Loading a test page takes %d ms at the 95th percentile while pings are normal. "
            "That points to DNS or the provider's routing, not the line itself." % a7["web_p95"])
    if a7.get("ip_changes", 0) >= 3:
        add("info", "Public address changes often", "%d changes in 7 days. Anything that relies on your home IP (remote access, "
            "allow-lists) will break. Use Tailscale or a DDNS name instead." % a7["ip_changes"])
    if cgnat:
        add("info", "Carrier-grade NAT", "Your provider shares one public address among customers, so inbound connections from "
            "outside cannot reach home. Tailscale works fine through this.")
    if a7.get("jitter") and a7["jitter"] > 5:
        add("warn", "High jitter", "Average swing %.1f ms between samples. Wi-Fi interference is the usual cause." % a7["jitter"])
    if a7.get("gw_p50") and a7["gw_p50"] > 15:
        add("warn", "Slow link to the hub", "Median %.1f ms to the hub. A wired probe would be steadier than Wi-Fi." % a7["gw_p50"])
    if age is not None and age > 300:
        add("bad", "Heartbeat is silent", "No sample for %s. Healthchecks will email if this lasts." % mins(age))
    if not t:
        add("good", "Everything looks normal", "No issues in the data collected so far.")
    order = {"bad": 0, "warn": 1, "info": 2, "good": 3}
    t.sort(key=lambda x: order[x["level"]])
    return t


def ip_info():
    try:
        with open(STATE + "/public_ip") as f:
            ip = f.read().strip()
    except OSError:
        return None
    m = re.match(r"^(\d+)\.(\d+)\.(\d+)\.(\d+)$", ip)
    if not m:
        return {"masked": ip[:9] + ":…" if ":" in ip else "unknown", "cgnat": False}
    a, b = int(m.group(1)), int(m.group(2))
    return {"masked": "%s.%s.x.x" % (m.group(1), m.group(2)), "cgnat": a == 100 and 64 <= b <= 127}


def sh(cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=4).stdout
    except Exception:
        return ""


_host = {}


def host_info():
    """FileVault / auto-restart (macOS only) and boot time, cached for an hour. Read-only."""
    if _host.get("t", 0) > time.time() - 3600:
        return _host
    info = {"t": time.time(), "filevault": None, "autorestart": None, "boot": None}
    if os.uname().sysname == "Darwin":
        info["filevault"] = "On" in sh(["/usr/bin/fdesetup", "status"])
        m = re.search(r"autorestart\s+(\d)", sh(["/usr/bin/pmset", "-g"]))
        info["autorestart"] = (m.group(1) == "1") if m else None
        m = re.search(r"sec = (\d+)", sh(["/usr/sbin/sysctl", "-n", "kern.boottime"]))
        info["boot"] = int(m.group(1)) if m else None
    else:
        try:
            with open("/proc/stat") as f:
                m = re.search(r"^btime (\d+)", f.read(), re.M)
            info["boot"] = int(m.group(1)) if m else None
        except OSError:
            pass
    _host.clear()
    _host.update(info)
    return _host


def health(rows, now, eps, a24):
    it = []
    add = lambda label, value, lvl: it.append({"label": label, "value": value, "level": lvl})
    day = [r for r in rows if r[0] >= now - 86400]
    hour = [r[0] for r in rows if r[0] >= now - 3600]
    gaps = [b - a for a, b in zip(hour, hour[1:])]
    if gaps:
        med = sorted(gaps)[len(gaps) // 2]
        add("Heartbeat", "every %d s, longest gap %d s in the last hour" % (med, max(gaps)), "ok" if max(gaps) < 150 else "warn")
    else:
        add("Heartbeat", "no samples in the last hour", "bad")
    cov = a24.get("coverage")
    add("Data coverage, 24 h", "%s%%" % cov if cov is not None else "no data", "ok" if cov and cov >= 98 else "warn")
    if day:
        okp = round(100.0 * sum(1 for r in day if r[6] == "ok") / len(day), 1)
        add("Alerts can reach you", "Healthchecks reached on %s%% of minutes in 24 h" % okp, "ok" if okp >= 99 else "warn")
    if eps is None:
        add("Gatus", "not answering", "bad")
    else:
        bad = sum(1 for e in eps if not e["ok"])
        add("Gatus", "%d of %d checks OK" % (len(eps) - bad, len(eps)), "ok" if not bad else "warn")
    h = host_info()
    if h.get("boot"):
        up = now - h["boot"]
        add("Monitor host", "up %dd %dh" % (up // 86400, up % 86400 // 3600), "ok")
    try:
        size = sum(e.stat().st_size for e in os.scandir(STATE) if e.is_file())
        add("History stored", "%d KB, kept 13 months" % (size // 1024), "ok")
    except OSError:
        pass
    risks = []
    if h.get("filevault") and h.get("autorestart"):
        risks.append("FileVault is on and the Mac restarts by itself after a power cut. It will then wait at the unlock screen, "
                     "so monitoring stays off until someone types the password. A small UPS covers short cuts; turning FileVault "
                     "off removes the risk entirely (your call).")
    return {"items": it, "risks": risks}


def digest():
    """Plain-text weekly summary (for the ntfy digest)."""
    now = int(time.time())
    rows = load_rows()
    a = analyse(rows, now, now - 7 * 86400)
    p = analyse([r for r in rows if r[0] < now - 7 * 86400], now - 7 * 86400, now - 14 * 86400)
    if not a.get("samples"):
        return "No data this week."
    mins = lambda x: ("%d min" % round(x / 60)) if x < 5400 else ("%.1f h" % (x / 3600))
    L = []
    sc = "Score %s/100" % a["score"]
    if p.get("samples", 0) > 5000:
        sc += " (last week %s)" % p["score"]
    L.append(sc)
    av = "Internet available %s%%" % a["avail"]
    if p.get("samples", 0) > 5000:
        av += " (last week %s%%)" % p["avail"]
    L.append(av)
    outs = [e for e in a["events"] if e["type"] == "outage"]
    if outs:
        by = {}
        for e in outs:
            by[e.get("scope", "unknown")] = by.get(e.get("scope", "unknown"), 0) + 1
        names = {"house": "inside the house", "isphub": "at " + ISP_NAME, "line": "beyond " + ISP_NAME, "unknown": "cause not recorded"}
        L.append("Drops: %d, total %s, longest %s (%s)" % (len(outs), mins(a["down_s"]), mins(a["longest_s"]),
                                                          ", ".join("%d %s" % (n, names[k]) for k, n in by.items())))
    else:
        L.append("No internet drops.")
    L.append("Latency median %s ms, p95 %s ms. Packet loss %s%%." % (a["p50"], a["p95"], a["loss"]))
    tp = [t for t in tips(a, a, a, hourly(rows), None, 0) if t["level"] in ("bad", "warn")]
    L.append(("Needs attention: " + tp[0]["title"] + ". " + tp[0]["text"]) if tp else "Nothing needs attention.")
    return "\n".join(L)


SCOPE_TXT = {"house": "inside the house", "isphub": "at {isp}", "line": "beyond {isp}", "unknown": "cause not recorded"}


def headline(state, a30, a7, rows, now):
    if state[0] != "ok":
        return {"text": state[1], "sub": "Needs a look. See the tips below."}
    sc = a7.get("score")
    word = "excellent" if (sc or 0) >= 90 else "good" if (sc or 0) >= 75 else "fair" if (sc or 0) >= 50 else "poor"
    outs = [e for e in a30.get("events", []) if e["type"] == "outage"]
    if outs:
        e = outs[0]
        d = e["dur"]
        dtxt = ("%d min" % round(d / 60)) if d < 5400 else ("%.1f h" % (d / 3600))
        when = time.strftime("%a %d %b, %H:%M", time.localtime(e["start"]))
        why = SCOPE_TXT.get(e.get("scope", "unknown"), "").format(isp=ISP_NAME)
        sub = "Last drop: %s on %s, %s." % (dtxt, when, why)
    else:
        days = max(1, int((now - rows[0][0]) / 86400)) if rows else 0
        sub = "No internet drops in the last %d day%s." % (days, "" if days == 1 else "s")
    return {"text": "Internet is working normally", "sub": sub, "quality": word}


def status(rng="24h"):
    now = int(time.time())
    secs = {"24h": 86400, "7d": 7 * 86400, "30d": 30 * 86400}[rng]
    rows = load_rows()
    last = rows[-1] if rows else None
    age = now - last[0] if last else None
    eps = gatus()
    a24, a7, a30 = (analyse(rows, now, now - s) for s in (86400, 7 * 86400, 30 * 86400))
    sel = {"24h": a24, "7d": a7, "30d": a30}[rng]
    if age is None or age > 300:
        state = ["bad", "Heartbeat is silent"]
    elif eps is None:
        state = ["bad", "Gatus is not answering"]
    elif any(not e["ok"] and e["name"] in ALERTING for e in eps):
        state = ["bad", "Problem: " + ", ".join(e["name"] for e in eps if not e["ok"] and e["name"] in ALERTING)]
    elif any(not e["ok"] for e in eps):
        state = ["warn", "Minor: " + ", ".join(e["name"] for e in eps if not e["ok"])]
    else:
        state = ["ok", "All good"]
    return {
        "site": SITE, "now": now, "age": age, "state": state, "gatus": eps, "last": last,
        "range": rng, "sel": sel, "a24": a24, "a7": a7, "a30": a30,
        "series": series(rows, now - secs), "hourly": hourly(rows), "daily": daily(rows),
        "tips": tips(a7, a24, a30, hourly(rows), eps, age, bool((ip_info() or {}).get("cgnat"))),
        "headline": headline(state, a30, a7, rows, now), "ip": ip_info(), "health": health(rows, now, eps, a24),
        "events": sel.get("events", [])[:40], "alerting": ALERTING,
    }


STATIC = {"/icon-180.png": ("icon-180.png", "image/png"), "/icon-512.png": ("icon-512.png", "image/png"),
          "/manifest.webmanifest": ("manifest.webmanifest", "application/manifest+json")}


class H(BaseHTTPRequestHandler):
    server_version = "sentinel"
    sys_version = ""

    def _send(self, code, body, ctype):
        b = body if isinstance(body, bytes) else body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(b)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy",
                         "default-src 'none'; script-src 'self' 'unsafe-inline'; "
                         "style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; manifest-src 'self'")
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        if ALLOWED and self.headers.get("Tailscale-User-Login", "").lower() != ALLOWED:
            return self._send(403, "forbidden", "text/plain")
        p = self.path.split("?")[0]
        if p in ("/", "/index.html"):
            with open(os.path.join(HERE, "index.html"), "rb") as f:
                return self._send(200, f.read(), "text/html; charset=utf-8")
        if p in STATIC:
            with open(os.path.join(HERE, STATIC[p][0]), "rb") as f:
                return self._send(200, f.read(), STATIC[p][1])
        if p == "/api/status":
            q = self.path.partition("?")[2]
            rng = q.split("range=")[1][:3] if "range=" in q else "24h"
            rng = rng if rng in ("24h", "7d", "30d") else "24h"
            return self._send(200, json.dumps(status(rng)), "application/json")
        if p == "/api/v1/digest":
            return self._send(200, digest(), "text/plain; charset=utf-8")
        if p == "/healthz":
            return self._send(200, "ok", "text/plain")
        self._send(404, "not found", "text/plain")

    do_POST = do_PUT = do_DELETE = do_PATCH = lambda s: s._send(405, "read-only", "text/plain")

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
