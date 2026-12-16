#!/bin/sh
# HomeNet Sentinel - doctor. "Is everything on this machine working?" in plain words.
# READ-ONLY: reads local files, asks local services, pings the router/ISP hub, one DNS and one HTTPS test.
# Never prints a key, the ntfy topic or the contents of site.env. No sudo.
#
#   sh scripts/doctor.sh            # run all checks
#   sh scripts/doctor.sh --notify   # also send a test push to your phone (ntfy)
#
# Exit code: 0 = all fine (warnings allowed), 1 = at least one problem.
CONF="${HB_CONF:-$HOME/.config/homenet-sentinel/site.env}"
STATE="${HB_STATE_DIR:-$HOME/.local/state/homenet-sentinel}"
OS="$(uname -s)"
NOTIFY=0; [ "${1:-}" = "--notify" ] && NOTIFY=1

OK=0; WARN=0; BAD=0
if [ "$OS" = Darwin ]; then SETUP="sh scripts/setup.sh"; else SETUP="sh scripts/install.sh (see pi/README.md)"; fi
ME="$(id -un)"
if [ "$(uname -s)" = Darwin ]; then HB_LOG_HINT="$HOME/Library/Logs/homenet-sentinel"; else HB_LOG_HINT="$HOME/.local/state/homenet-sentinel/logs/heartbeat.log"; fi
if [ -t 1 ]; then CG='\033[32m'; CY='\033[33m'; CR='\033[31m'; CD='\033[2m'; CN='\033[0m'; else CG=; CY=; CR=; CD=; CN=; fi
head_() { printf '\n%s\n' "$1"; }
ok()   { OK=$((OK+1));   printf "  ${CG}OK${CN}    %s\n" "$1"; }
warn() { WARN=$((WARN+1)); printf "  ${CY}WARN${CN}  %s\n" "$1"; [ -n "${2:-}" ] && printf "        ${CD}-> %s${CN}\n" "$2"; }
bad()  { BAD=$((BAD+1));  printf "  ${CR}FAIL${CN}  %s\n" "$1"; [ -n "${2:-}" ] && printf "        ${CD}-> %s${CN}\n" "$2"; }
info() { printf "  ${CD}..    %s${CN}\n" "$1"; }

# read one value from site.env without sourcing it (so nothing else in the file can run or leak)
kv() { [ -f "$CONF" ] && sed -n "s/^$1=//p" "$CONF" | tail -1 | tr -d '"' || true; }
pq() { if [ "$OS" = Darwin ]; then ping -c 3 -t 4 "$1" 2>/dev/null; else ping -c 3 -W 2 -w 5 "$1" 2>/dev/null; fi; }
loss_of() { sed -n 's/.* \([0-9.]*\)% packet loss.*/\1/p'; }
age_txt() { s=$1; if [ "$s" -lt 120 ]; then echo "${s}s"; elif [ "$s" -lt 7200 ]; then echo "$((s/60)) min"; else echo "$((s/3600)) h"; fi; }
file_age() { if [ "$OS" = Darwin ]; then echo $(( $(date +%s) - $(stat -f %m "$1") )); else echo $(( $(date +%s) - $(stat -c %Y "$1") )); fi; }
agent_loaded() { [ "$OS" = Darwin ] && launchctl print "gui/$(id -u)/$1" >/dev/null 2>&1; }

printf 'HomeNet Sentinel doctor  (%s)\n' "$(date '+%Y-%m-%d %H:%M')"

# ---------------------------------------------------------------- 1. settings
head_ "1. Your settings"
if [ ! -f "$CONF" ]; then
  bad "No settings file yet." "Run: $SETUP"
  printf '\n%s\n' "Stopping here: nothing is set up."; exit 1
fi
ok "Settings file found"
if [ "$OS" = Darwin ]; then PERM="$(stat -f %Lp "$CONF" 2>/dev/null)"; else PERM="$(stat -c %a "$CONF" 2>/dev/null)"; fi
[ "$PERM" = 600 ] && ok "Settings file is private (only you can read it)" \
  || warn "Settings file permissions are $PERM, expected 600" "Run: chmod 600 $CONF"
SITE="$(kv SITE)"; HUB="$(kv HUB_IP)"; UPHUB="$(kv UPSTREAM_HUB_IP)"; GP="$(kv GATUS_PORT)"; GP="${GP:-8080}"
DASHP="${DASH_PORT:-8787}"
[ -n "$SITE" ] && ok "Property name: $SITE" || bad "SITE (property name) is empty" "Run: $SETUP"
[ -n "$HUB" ]  && ok "Router address: $HUB" || bad "HUB_IP (router address) is empty" "Run: $SETUP"
[ -n "$(kv NTFY_TOPIC)" ]   && ok "Phone-alert topic is set (value not shown)" || bad "No phone-alert (ntfy) topic" "Run: $SETUP"
[ -n "$(kv HC_PING_KEY)" ]  && ok "Healthchecks ping key is set (value not shown)" || warn "No Healthchecks ping key: you will NOT be told when this machine or the line goes silent" "Run: sh scripts/install.sh (it asks for the key)"
[ -n "$(kv HC_SLUG)" ]     && ok "Healthchecks check name is pinned" || warn "Check name not pinned (a changing computer name could cause false alarms)" "Run: sh scripts/install.sh"
[ "$(kv HB_SIMULATE_DOWN)" = 1 ] && warn "TEST MODE is on (HB_SIMULATE_DOWN=1): outages are being faked" "Set HB_SIMULATE_DOWN=0 in $CONF"
[ "$(kv HB_DRY_RUN)" = 1 ] && warn "DRY RUN is on (HB_DRY_RUN=1): nothing is being reported" "Set HB_DRY_RUN=0 in $CONF"

# ---------------------------------------------------------------- 2. network position
head_ "2. Your network"
if [ "$OS" = Darwin ]; then GW="$(route -n get default 2>/dev/null | awk '/gateway:/{print $2; exit}')"
else GW="$(ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="via") print $(i+1); exit}')"; fi
if [ -z "$GW" ]; then bad "No default route: this computer is not on a network" "Check the cable / Wi-Fi"
else
  [ "$GW" = "$HUB" ] && ok "Router in settings ($HUB) matches this computer's router" \
    || warn "This computer's router is $GW but settings say $HUB" "Run: $SETUP (it re-detects)"
  L="$(pq "$HUB" | loss_of)"
  case "$L" in
    0.0|0) ok "Router answers pings (0% loss)";;
    "")    bad "Router $HUB does not answer pings" "Is the address right? Run: sh scripts/setup.sh";;
    100.0|100) bad "Router $HUB did not answer" "Check the router is on and this computer is connected";;
    *) warn "Router lost ${L}% of 3 test pings" "Wi-Fi or cable problem between here and the router";;
  esac
  if [ -n "$UPHUB" ]; then
    L="$(pq "$UPHUB" | loss_of)"
    case "$L" in 0.0|0) ok "ISP hub ($UPHUB) answers pings";; *) warn "ISP hub ($UPHUB) did not answer cleanly (loss: ${L:-all})" "If it persists, the ISP hub may be off, or UPSTREAM_HUB_IP is wrong";; esac
  fi
fi
L="$(pq 1.1.1.1 | loss_of)"
case "$L" in 0.0|0) ok "Internet reachable (ping 1.1.1.1)";; "") warn "No reply from 1.1.1.1" "Possible internet outage right now";; *) warn "Internet ping lost ${L}%";; esac
if command -v dig >/dev/null 2>&1; then
  dig +tries=1 +time=3 +short www.google.com @1.1.1.1 2>/dev/null | grep -q . && ok "DNS lookups work" || warn "DNS lookup failed"
fi
CODE="$(curl -s -o /dev/null -m 8 -w '%{http_code}' https://www.google.com/generate_204 2>/dev/null)"
[ "$CODE" = 204 ] && ok "Web (HTTPS) works" || warn "Web test returned '${CODE:-nothing}'"
if [ "$OS" = Darwin ]; then
  IFACE="$(route -n get default 2>/dev/null | awk '/interface:/{print $2; exit}')"
  case "$IFACE" in utun*|ppp*|ipsec*) warn "Internet goes through a VPN/tunnel ($IFACE): readings will measure the tunnel, not your line" "Turn off VPN / Tailscale exit node";; esac
fi

# ---------------------------------------------------------------- 3. Gatus
head_ "3. Gatus (the check engine)"
if ! command -v docker >/dev/null 2>&1; then bad "Docker is not installed" "$([ "$OS" = Darwin ] && echo "Install OrbStack (orbstack.dev) or Docker Desktop" || echo "Install Docker Engine (docs.docker.com/engine/install/debian)"), then run: $SETUP"
elif ! docker info >/dev/null 2>&1; then bad "Docker is installed but not running" "$([ "$OS" = Darwin ] && echo "Open OrbStack / Docker Desktop. Set it to start at login." || echo "sudo systemctl enable --now docker")"
else
  ST="$(docker inspect homenet-gatus --format '{{.State.Status}}' 2>/dev/null)"
  if [ "$ST" = running ]; then
    ok "Gatus container is running"
    RS="$(docker inspect homenet-gatus --format '{{.HostConfig.RestartPolicy.Name}}' 2>/dev/null)"
    [ "$RS" = "unless-stopped" ] || [ "$RS" = always ] && ok "It restarts by itself after a reboot" || warn "Gatus won't restart after a reboot (policy: $RS)"
  else bad "Gatus is not running (state: ${ST:-missing})" "Run: sh scripts/install.sh"; fi
fi
J="$(curl -s -m 5 "http://127.0.0.1:$GP/api/v1/endpoints/statuses" 2>/dev/null)"
if [ -n "$J" ] && command -v python3 >/dev/null 2>&1; then
  printf '%s' "$J" | python3 -I -c '
import sys,json
d=json.load(sys.stdin); n=len(d)
dn=[e.get("name","?") for e in d if e.get("results") and not e["results"][-1].get("success")]
print(n,len(dn),",".join(dn))' >"${TMPDIR:-/tmp}/hns-doc.$$" 2>/dev/null
  read -r N DN DNAMES <"${TMPDIR:-/tmp}/hns-doc.$$"; rm -f "${TMPDIR:-/tmp}/hns-doc.$$"
  if [ -n "$N" ]; then
    [ "${DN:-0}" = 0 ] && ok "All $N checks are passing" || warn "$DN of $N checks failing right now: $DNAMES" "If the internet is up, see RUNBOOK.md"
  fi
elif [ -z "$J" ]; then warn "Gatus page not answering on 127.0.0.1:$GP" "Is another program using port $GP? Set GATUS_PORT in $CONF, then rerun the installer"; fi

# ---------------------------------------------------------------- 4. heartbeat
head_ "4. Heartbeat (reports to Healthchecks and records your history)"
if [ "$OS" = Darwin ]; then
  agent_loaded com.homenet-sentinel.heartbeat && ok "Heartbeat is installed and loaded" || bad "Heartbeat is not installed" "Run: sh scripts/install.sh"
else
  crontab -l 2>/dev/null | grep -q 'homenet-sentinel/heartbeat.sh' && ok "Heartbeat is scheduled (cron, every minute)" || bad "Heartbeat is not scheduled" "Run: sh scripts/install.sh"
  systemctl is-active --quiet cron 2>/dev/null || systemctl is-active --quiet crond 2>/dev/null || warn "The cron service does not look active" "sudo systemctl enable --now cron"
fi
if [ -f "$STATE/last_run" ]; then
  A=$(( $(date +%s) - $(cat "$STATE/last_run") ))
  [ "$A" -lt 0 ] && A=0
  if [ "$A" -le 150 ]; then ok "Last heartbeat $(age_txt $A) ago"
  elif [ "$A" -le 600 ]; then warn "Last heartbeat was $(age_txt $A) ago (expected every minute)" "Check the log: $HB_LOG_HINT"
  else bad "Heartbeat is silent: last ran $(age_txt $A) ago" "Run: sh scripts/install.sh; also check the Mac was not asleep or at the FileVault login screen"; fi
else bad "Heartbeat has never run" "Run: sh scripts/install.sh"; fi
LAST="$(ls -1 "$STATE"/metrics-*.csv 2>/dev/null | tail -1)"
if [ -n "$LAST" ]; then
  ROWS="$(wc -l <"$LAST" | tr -d ' ')"; ok "History is being recorded ($ROWS readings this month)"
  LH="$(tail -1 "$LAST" | awk -F, '{print $7}')"
  case "$LH" in ok) ok "Last report reached Healthchecks";; "") ;; *) warn "Last report to Healthchecks: $LH" "Check HC_PING_KEY and the check name; or Healthchecks.io may be down";; esac
else info "No history file yet (the first one appears after a minute)"; fi
D="$(du -sk "$STATE" 2>/dev/null | awk '{print $1}')"
[ "${D:-0}" -lt 51200 ] && ok "History uses ${D:-0} KB of disk" || warn "History uses $((D/1024)) MB" "Old months are auto-deleted after 400 days"

# ---------------------------------------------------------------- 5. status page
head_ "5. Status page"
if [ "$OS" = Darwin ]; then
  agent_loaded com.homenet-sentinel.dashboard && ok "Status page is installed and loaded" || warn "Status page is not installed (optional)" "Run: sh dashboard/install-dashboard.sh"
else
  systemctl --user is-active --quiet homenet-sentinel-dashboard 2>/dev/null && ok "Status page service is running" || warn "Status page service is not running (optional)" "Run: sh dashboard/install-dashboard-linux.sh"
  [ "$(loginctl show-user "$ME" -p Linger --value 2>/dev/null)" = yes ] || warn "Status page will not start after a reboot until you log in" "Run: sudo loginctl enable-linger $ME"
fi
CODE="$(curl -s -o /dev/null -m 4 -w '%{http_code}' "http://127.0.0.1:$DASHP/healthz" 2>/dev/null)"
if [ "$CODE" = 200 ]; then
  ok "Status page answers on this computer: http://127.0.0.1:$DASHP"
  S="$(curl -s -m 6 "http://127.0.0.1:$DASHP/api/status?range=24h" 2>/dev/null)"
  if [ -n "$S" ] && command -v python3 >/dev/null 2>&1; then
    printf '%s' "$S" | python3 -I -c '
import sys,json
d=json.load(sys.stdin); h=d.get("headline") or {}
print((h.get("title") or h.get("text") or "")[:80])' 2>/dev/null | { read -r T; [ -n "$T" ] && info "Page says: $T"; }
  fi
elif [ "$CODE" != "000" ] && [ -n "$CODE" ]; then warn "Status page returned HTTP $CODE"; fi
TS="/Applications/Tailscale.app/Contents/MacOS/Tailscale"; [ -x "$TS" ] || TS="$(command -v tailscale 2>/dev/null)"
if [ -n "$TS" ] && [ -x "$TS" ]; then
  "$TS" serve status 2>/dev/null | grep -q ":$DASHP\|127.0.0.1:$DASHP" \
    && ok "Phone access through Tailscale is set up" \
    || info "Tailscale is installed but the status page is not shared yet (to share: tailscale serve --bg --https=8443 $DASHP)"
else info "Tailscale not found: the page is visible on this computer only"; fi
if [ "$OS" = Darwin ]; then
  agent_loaded com.homenet-sentinel.digest && ok "Weekly summary is scheduled (Sundays 18:00)" || info "Weekly summary not scheduled (optional)"
else
  crontab -l 2>/dev/null | grep -q 'weekly-digest.sh' && ok "Weekly summary is scheduled (Sundays 18:00)" || info "Weekly summary not scheduled (optional)"
fi

# ---------------------------------------------------------------- 6. this computer
if [ "$OS" = Darwin ]; then
  head_ "6. This Mac (will monitoring survive a power cut?)"
  SL="$(pmset -g 2>/dev/null | awk '/^ *sleep /{print $2; exit}')"
  [ "${SL:-0}" = 0 ] && ok "Mac never goes to sleep" || warn "Mac sleeps after ${SL} min: monitoring pauses while asleep" "System Settings > Energy > prevent sleep (display may still sleep)"
  pmset -g 2>/dev/null | grep -q 'autorestart *1' && ok "Mac restarts by itself after a power failure" || warn "Mac will stay OFF after a power cut" "System Settings > Energy > Start up automatically after a power failure"
  if fdesetup status 2>/dev/null | grep -q 'is On'; then
    warn "FileVault is on: after a power cut the Mac waits at the unlock screen and nothing runs until someone logs in" "Fit a small UPS, or turn FileVault off (your decision)"
  else ok "FileVault is off: the Mac can come back unattended"; fi
fi

if [ "$OS" = Linux ]; then
  head_ "6. This device (will monitoring survive a power cut?)"
  [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ] && ok "Clock is synchronised" || warn "Clock is not synchronised yet" "Normal for a minute after boot; if it stays, check the network. Odd timestamps right after a power cut are expected"
  if command -v vcgencmd >/dev/null 2>&1; then
    T="$(vcgencmd get_throttled 2>/dev/null | sed 's/.*=//')"
    case "$T" in 0x0|"") ok "Power supply is good (no under-voltage seen)";; *) warn "Raspberry Pi reports under-voltage or throttling ($T)" "Use a proper 5 V 2.5 A supply and a good cable";; esac
    TEMP="$(vcgencmd measure_temp 2>/dev/null | sed "s/[^0-9.]//g")"; [ -n "$TEMP" ] && info "Temperature ${TEMP} C"
  fi
  RO="$(findmnt -no OPTIONS / 2>/dev/null | tr ',' '\n' | grep -x ro)"; [ -z "$RO" ] && ok "Storage is writable" || bad "Storage is read-only (a worn SD card does this)" "Replace the SD card"
fi

# ---------------------------------------------------------------- 7. optional phone test
if [ "$NOTIFY" = 1 ]; then
  head_ "7. Phone test"
  T="$(kv NTFY_TOPIC)"; U="$(kv NTFY_URL)"; U="${U:-https://ntfy.sh}"
  if [ -n "$T" ] && curl -fsS -m 10 -o /dev/null -H "Title: ${SITE:-site}: doctor test" -d "Test from the doctor. If you see this, phone alerts work." "$U/$T"; then
    ok "Test message sent: check your phone"; else bad "Could not send the test message"; fi
else
  printf '\n%s\n' "Tip: add --notify to send a test message to your phone."
fi

printf '\nResult: %s ok, %s to look at, %s problems\n' "$OK" "$WARN" "$BAD"
[ "$BAD" -eq 0 ]
