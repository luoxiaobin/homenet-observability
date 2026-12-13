#!/bin/sh
# HomeNet Sentinel heartbeat - runs every 60 s (launchd on macOS, cron on the Pi).
#
# ONE Healthchecks check per probe host:  https://hc-ping.com/<ping-key>/<site>-<host>
#   success ping  -> host up, line up, local Gatus answering
#   /fail ping    -> host and line are fine but Gatus is not answering (alerts at once)
#   silence       -> host down/asleep OR line down  (told apart afterwards, see below)
#
# Every run also:
#   - measures loss/avg RTT to the hub and to 1.1.1.1 (10 pings each) into a monthly CSV,
#     which is the line-quality history Gatus can't give you (it sends one ping per check);
#   - keeps an outage ledger. When Healthchecks becomes reachable again it pushes ONE ntfy
#     message that classifies the outage: host was off/asleep, hub unreachable (inside the house),
#     or hub reachable throughout (ISP / upstream).
#
# Read-only: ping + HTTPS to public targets, the hub and 127.0.0.1. No IPs leave the house.
# POSIX sh; macOS /bin/sh and Raspberry Pi OS dash.

set -u
CONF="${HB_CONF:-$HOME/.config/homenet-sentinel/site.env}"
STATE="${HB_STATE_DIR:-$HOME/.local/state/homenet-sentinel}"
OS="$(uname -s)"
if [ "$OS" = "Darwin" ]; then LOG_DIR="${HB_LOG_DIR:-$HOME/Library/Logs/homenet-sentinel}"
else LOG_DIR="${HB_LOG_DIR:-$STATE/logs}"; fi

SITE=site; HUB_IP=192.168.1.1; GATUS_PORT=8080; NTFY_TOPIC=""; NTFY_URL=https://ntfy.sh
HC_PING_KEY=""; HB_SIMULATE_DOWN=0; HB_DRY_RUN=0
UPSTREAM_HUB_IP=""   # optional: the ISP hub behind your own router (double NAT). Lets outages be told apart three ways.
[ -r "$CONF" ] || { echo "heartbeat: config not found: $CONF" >&2; exit 2; }
# shellcheck disable=SC1090
. "$CONF"

HOST="$(hostname -s 2>/dev/null || echo host)"
HOST="$(printf '%s' "$HOST" | LC_ALL=C tr 'A-Z' 'a-z' | tr -c 'a-z0-9_-' '-')"
SLUG="${HC_SLUG:-$SITE-$HOST}"
HC_URL="https://hc-ping.com/$HC_PING_KEY/$SLUG"
MON_URL="http://127.0.0.1:$GATUS_PORT/"
NOW="$(date +%s)"

mkdir -p "$STATE" "$LOG_DIR" 2>/dev/null || true
# no overlapping runs (cron can overlap; launchd won't)
LOCK="$STATE/run.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  # stale lock (> 5 min) from a killed run
  if [ -n "$(find "$LOCK" -prune -mmin +5 2>/dev/null)" ]; then rmdir "$LOCK" 2>/dev/null; mkdir "$LOCK" 2>/dev/null || exit 0
  else exit 0; fi
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT INT TERM

log() {
  f="$LOG_DIR/heartbeat.log"
  if [ -f "$f" ] && [ "$(wc -c <"$f")" -gt 524288 ]; then mv -f "$f" "$f.1"; fi
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$f" 2>/dev/null
  [ "$HB_DRY_RUN" = 1 ] && printf '%s\n' "$*"
  return 0
}
get() { cat "$STATE/$1" 2>/dev/null || printf '%s' "${2:-}"; }
put() { printf '%s' "$2" >"$STATE/$1"; }

# probe HOST COUNT -> P_LOSS (percent, 100 if no output) and P_AVG (ms or "-")
probe() {
  if [ "$OS" = "Darwin" ]; then out="$(ping -n -q -c "$2" -i 0.2 -t 5 "$1" 2>/dev/null)"
  else out="$(ping -n -q -c "$2" -i 0.2 -w 5 "$1" 2>/dev/null)"; fi
  P_LOSS="$(printf '%s\n' "$out" | sed -n 's/.* \([0-9.]*\)% packet loss.*/\1/p')"
  P_AVG="$(printf '%s\n' "$out" | sed -n 's/.*= [0-9.]*\/\([0-9.]*\)\/.*/\1/p')"
  # max and stddev (macOS) / mdev (Linux): the 3rd and 4th numbers of "min/avg/max/dev"
  P_MAX="$(printf '%s\n' "$out" | sed -n 's/.*= [0-9.]*\/[0-9.]*\/\([0-9.]*\)\/.*/\1/p')"
  P_JIT="$(printf '%s\n' "$out" | sed -n 's/.*= [0-9.]*\/[0-9.]*\/[0-9.]*\/\([0-9.]*\).*/\1/p')"
  P_LOSS="${P_LOSS:-100}"; P_AVG="${P_AVG:--}"; P_MAX="${P_MAX:--}"; P_JIT="${P_JIT:--}"
}

# dns_ms SERVER -> milliseconds for one lookup of www.google.com, or "-" (no dig / timeout)
dns_ms() {
  command -v dig >/dev/null 2>&1 || { printf '%s' "-"; return; }
  q="$(dig +tries=1 +time=2 "@$1" www.google.com A 2>/dev/null | sed -n 's/^;; Query time: \([0-9]*\) msec.*/\1/p')"
  printf '%s' "${q:--}"
}

# web_ms -> ms to first byte of an HTTPS 204 from google, or "-"
web_ms() {
  t="$(curl -fsS -m 5 -o /dev/null -w '%{time_starttransfer}' https://www.google.com/generate_204 2>/dev/null)" || t=""
  [ -n "$t" ] && awk -v t="$t" 'BEGIN{printf "%.0f", t*1000}' || printf '%s' "-"
}

boot_time() {
  if [ "$OS" = "Darwin" ]; then sysctl -n kern.boottime 2>/dev/null | sed -n 's/.*sec = \([0-9]*\),.*/\1/p'
  else awk '/^btime/{print $2}' /proc/stat 2>/dev/null; fi
}

ntfy() { # title message
  [ -n "$NTFY_TOPIC" ] || return 0
  if [ "$HB_DRY_RUN" = 1 ]; then printf 'DRY RUN ntfy: %s | %s\n' "$1" "$2"; return 0; fi
  curl -fsS -m 10 -o /dev/null -H "Title: $1" -H "Tags: satellite" -d "$2" "$NTFY_URL/$NTFY_TOPIC" 2>/dev/null
}

hc() { # suffix body  -> 0 if Healthchecks accepted it
  [ "$HB_SIMULATE_DOWN" = 1 ] && return 1
  if [ "$HB_DRY_RUN" = 1 ]; then printf 'DRY RUN hc: %s%s | %s\n' "$HC_URL" "$1" "$2"; return 0; fi
  curl -fsS -m 10 --retry 2 --retry-max-time 20 -o /dev/null --data-raw "$2" "$HC_URL$1" 2>/dev/null
}

# ---------------------------------------------------------------- measure
BOOT="$(boot_time)"
probe "$HUB_IP" 10;  GW_LOSS="$P_LOSS"; GW_AVG="$P_AVG"; GW_JIT="$P_JIT"
probe 1.1.1.1 10;    WAN_LOSS="$P_LOSS"; WAN_AVG="$P_AVG"; WAN_JIT="$P_JIT"; WAN_MAX="$P_MAX"
if [ "$WAN_LOSS" = 100 ]; then probe 8.8.8.8 5; WAN_LOSS="$P_LOSS"; WAN_AVG="$P_AVG"; WAN_JIT="$P_JIT"; WAN_MAX="$P_MAX"; fi
UP_LOSS="-"; UP_MS="-"
if [ -n "$UPSTREAM_HUB_IP" ] && [ "$UPSTREAM_HUB_IP" != "$HUB_IP" ]; then probe "$UPSTREAM_HUB_IP" 5; UP_LOSS="$P_LOSS"; UP_MS="$P_AVG"; fi
GW_UP=0; case "$GW_LOSS" in 100|100.0) ;; *) GW_UP=1 ;; esac
if curl -fsS -m 5 -o /dev/null "$MON_URL" 2>/dev/null; then MON=ok; else MON=down; fi

# ---------------------------------------------------------------- host-gap detection
LAST_RUN="$(get last_run "$NOW")"; LAST_BOOT="$(get boot "$BOOT")"
GAP=$((NOW - LAST_RUN))
HOST_NOTE=""
if [ "$GAP" -gt 180 ]; then
  if [ "$BOOT" != "$LAST_BOOT" ]; then HOST_NOTE="$HOST was OFF/rebooted for ~$((GAP / 60)) min (power cut, crash or update)"
  else HOST_NOTE="$HOST was ASLEEP or the heartbeat was stopped for ~$((GAP / 60)) min"; fi
fi
put last_run "$NOW"; put boot "$BOOT"

# ---------------------------------------------------------------- report to Healthchecks
BODY="site=$SITE host=$HOST gw_loss=$GW_LOSS gw_ms=$GW_AVG wan_loss=$WAN_LOSS wan_ms=$WAN_AVG mon=$MON"
if [ "$MON" = ok ]; then SUFFIX=""; else SUFFIX="/fail"; fi
if hc "$SUFFIX" "$BODY"; then HC=ok; else HC=fail; fi

# ---------------------------------------------------------------- outage ledger
if [ "$HC" = fail ]; then
  if [ ! -f "$STATE/outage_start" ]; then
    put outage_start "$NOW"; put outage_min 0; put outage_gw_down 0; put outage_up_down 0
    log "outage start: hc unreachable (gw_loss=$GW_LOSS wan_loss=$WAN_LOSS)"
  fi
  put outage_min $(( $(get outage_min 0) + 1 ))
  [ "$GW_UP" = 0 ] && put outage_gw_down $(( $(get outage_gw_down 0) + 1 ))
  case "$UP_LOSS" in 100|100.0) put outage_up_down $(( $(get outage_up_down 0) + 1 )) ;; esac
elif [ -f "$STATE/outage_start" ]; then
  START="$(get outage_start)"; MINS="$(get outage_min 0)"; GWD="$(get outage_gw_down 0)"
  DUR=$(( (NOW - START) / 60 ))
  UD="$(get outage_up_down 0)"
  if [ "$GWD" -ge "$MINS" ]; then CAUSE="gateway unreachable throughout -> inside the house (router power, mesh, cabling)"
  elif [ "$GWD" -gt 0 ]; then CAUSE="gateway unreachable $GWD of $MINS min -> mixed (router rebooting?)"
  elif [ -n "$UPSTREAM_HUB_IP" ] && [ "$UPSTREAM_HUB_IP" != "$HUB_IP" ]; then
    if [ "$UD" -ge "$MINS" ]; then CAUSE="gateway answered but the ISP hub ($UPSTREAM_HUB_IP) did not -> ISP hub off or crashed, or the cable between it and your router"
    elif [ "$UD" -gt 0 ]; then CAUSE="ISP hub unreachable $UD of $MINS min -> mixed (ISP hub rebooting?)"
    else CAUSE="gateway and ISP hub both answered throughout -> the line beyond the ISP hub (fibre / provider network)"; fi
  else CAUSE="hub answered throughout -> ISP line / upstream"; fi
  MSG="Back online after ~$DUR min. $CAUSE. Now: wan_loss=$WAN_LOSS% wan_ms=$WAN_AVG."
  [ -n "$HOST_NOTE" ] && MSG="$MSG Also: $HOST_NOTE."
  log "outage end: $MSG"; ntfy "$SITE: outage report" "$MSG"
  rm -f "$STATE/outage_start" "$STATE/outage_min" "$STATE/outage_gw_down" "$STATE/outage_up_down"
  HOST_NOTE=""
fi
if [ -n "$HOST_NOTE" ] && [ "$HC" = ok ]; then
  log "$HOST_NOTE"; ntfy "$SITE: monitor host was down" "$HOST_NOTE. The internet was not necessarily down."
fi

# ---------------------------------------------------------------- metrics + state-change log
CSV="$STATE/metrics-$(date +%Y-%m).csv"
[ -f "$CSV" ] || echo "ts,gw_loss,gw_ms,wan_loss,wan_ms,monitor,hc" >"$CSV"
echo "$NOW,$GW_LOSS,$GW_AVG,$WAN_LOSS,$WAN_AVG,$MON,$HC" >>"$CSV"

# ---------------------------------------------------------------- extra data (never delays the Healthchecks ping above)
# extra-YYYY-MM.csv is separate so the main CSV and its readers stay untouched.
DNS_HUB="-"; DNS_CF="-"; WEB="-"; IPCH=0
if [ "$WAN_LOSS" != 100 ]; then
  DNS_HUB="$(dns_ms "$HUB_IP")"; DNS_CF="$(dns_ms 1.1.1.1)"; WEB="$(web_ms)"
  # public IP every ~10 min; the raw address stays in the state dir, only "changed" is recorded
  if [ $((NOW - $(get ip_checked 0))) -ge 600 ]; then
    put ip_checked "$NOW"
    IP="$(curl -fsS -m 5 https://1.1.1.1/cdn-cgi/trace 2>/dev/null | sed -n 's/^ip=//p' | tr -cd '0-9a-fA-F:.')"
    if [ -n "$IP" ]; then
      OLDIP="$(get public_ip)"
      if [ -n "$OLDIP" ] && [ "$OLDIP" != "$IP" ]; then IPCH=1; log "public IP changed"; fi
      put public_ip "$IP"
    fi
  fi
fi
XCSV="$STATE/extra-$(date +%Y-%m).csv"
# upstream_loss / upstream_ms: loss and delay of UPSTREAM_HUB_IP (the ISP hub behind your router), '-' when not configured.
XHDR="ts,gw_jit,wan_jit,wan_max,dns_hub_ms,dns_cf_ms,https_ms,ip_changed,upstream_loss,upstream_ms"
if [ ! -f "$XCSV" ]; then echo "$XHDR" >"$XCSV"
elif [ "$(head -1 "$XCSV")" != "$XHDR" ]; then   # older file: new header only; old rows simply have no upstream columns
  { echo "$XHDR"; tail -n +2 "$XCSV"; } >"$XCSV.tmp" && mv -f "$XCSV.tmp" "$XCSV"
fi
echo "$NOW,$GW_JIT,$WAN_JIT,$WAN_MAX,$DNS_HUB,$DNS_CF,$WEB,$IPCH,$UP_LOSS,$UP_MS" >>"$XCSV"
find "$STATE" -name 'extra-*.csv' -mtime +400 -exec rm -f {} + 2>/dev/null
[ "$HB_DRY_RUN" = 1 ] && printf 'DRY RUN extra: gw_jit=%s wan_jit=%s wan_max=%s dns_hub=%s dns_cf=%s web=%s ipchg=%s upstream=%s/%s\n' "$GW_JIT" "$WAN_JIT" "$WAN_MAX" "$DNS_HUB" "$DNS_CF" "$WEB" "$IPCH" "$UP_LOSS" "$UP_MS"

PREV="$(get last_status)"; CUR="hc=$HC mon=$MON gw=$GW_UP"
[ "$PREV" != "$CUR" ] && { log "state: ${PREV:-none} -> $CUR"; put last_status "$CUR"; }
# keep 13 months of CSVs
find "$STATE" -name 'metrics-*.csv' -mtime +400 -exec rm -f {} + 2>/dev/null
exit 0
