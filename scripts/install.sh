#!/bin/sh
# HomeNet Sentinel installer - macOS (OrbStack/Docker Desktop) or Raspberry Pi OS (Docker Engine).
# Idempotent: safe to rerun. Changes nothing on your router or ISP hub. No sudo.
#
#   sh scripts/install.sh                     # normal run
#   sh scripts/install.sh --install-orbstack  # macOS only: allow `brew install orbstack` if NO Docker engine exists
#
# What it does
#   1. preflight: OS, Docker engine, free port, network position (prints detect-network verdict if present)
#   2. ~/.config/homenet-sentinel/site.env (chmod 600): generates the ntfy topic, asks for the HC ping key
#   3. Healthchecks: upserts ONE check "<site>-<host>" via the Management API (API key asked, never stored)
#   4. starts Gatus with docker compose
#   5. installs the heartbeat (launchd LaunchAgent on macOS, user crontab on Linux)
#   6. sends a test notification
set -eu

KIT="$(cd "$(dirname "$0")/.." && pwd)"
CONF_DIR="$HOME/.config/homenet-sentinel"
CONF="$CONF_DIR/site.env"
INSTALL_DIR="$HOME/.local/share/homenet-sentinel"
OS="$(uname -s)"
ALLOW_ORB=0; [ "${1:-}" = "--install-orbstack" ] && ALLOW_ORB=1

say()  { printf '\n== %s\n' "$*"; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
setkv() { # key value  (rewrite one KEY=value line in site.env)
  tmp="$CONF.tmp"; grep -v "^$1=" "$CONF" >"$tmp" || true; printf '%s=%s\n' "$1" "$2" >>"$tmp"
  mv "$tmp" "$CONF"; chmod 600 "$CONF"
}

# ------------------------------------------------------------------ 1. preflight
say "Preflight"
case "$OS" in Darwin|Linux) ;; *) die "unsupported OS $OS" ;; esac
command -v curl >/dev/null || die "curl missing"
if ! docker info >/dev/null 2>&1; then
  if [ "$OS" = Darwin ] && [ "$ALLOW_ORB" = 1 ]; then
    command -v brew >/dev/null || die "Homebrew not found; install OrbStack from https://orbstack.dev instead"
    if [ -d /Applications/OrbStack.app ] || [ -d "/Applications/Docker.app" ]; then
      die "a Docker app is installed but not running; start it (don't install a second engine) and rerun"
    fi
    brew install orbstack
    open -a OrbStack
    echo "OrbStack started. In OrbStack Settings turn on 'Start at login', then rerun this script."
    exit 0
  fi
  die "no running Docker engine. macOS: start OrbStack/Docker Desktop, or rerun with --install-orbstack. Pi: install Docker Engine (docs.docker.com)."
fi
echo "Docker engine: $(docker context show 2>/dev/null || echo default)"

mkdir -p "$CONF_DIR"; chmod 700 "$CONF_DIR"
[ -f "$CONF" ] || { cp "$KIT/site.env.example" "$CONF"; chmod 600 "$CONF"; echo "Created $CONF"; }
# shellcheck disable=SC1090
. "$CONF"
PORT="${GATUS_PORT:-8080}"
if ! docker ps --format '{{.Names}}' | grep -qx homenet-gatus; then
  if (command -v lsof >/dev/null && lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1) \
     || (command -v ss >/dev/null && ss -ltn "sport = :$PORT" | grep -q LISTEN); then
    die "port $PORT is in use (another service?). Set GATUS_PORT=<free port> in $CONF and rerun."
  fi
fi
if [ -f "$KIT/scripts/detect-network.sh" ]; then
  sh "$KIT/scripts/detect-network.sh" "${HUB_IP:-192.168.1.1}" | tail -3 || true
fi

# ------------------------------------------------------------------ 2. site config
say "Site config ($CONF)"
if [ -z "${NTFY_TOPIC:-}" ]; then
  NTFY_TOPIC="hns-${SITE:-site}-$(LC_ALL=C tr -dc 'a-z0-9' </dev/urandom | head -c 20)"
  setkv NTFY_TOPIC "$NTFY_TOPIC"
fi
echo "ntfy topic: $NTFY_TOPIC   <- subscribe to this in the ntfy phone app now"
if [ -z "${HC_PING_KEY:-}" ] && [ ! -t 0 ]; then
  die "HC_PING_KEY is empty and there is no terminal to ask. Paste the Healthchecks ping key into $CONF (HC_PING_KEY=...) yourself, then rerun."
fi
if [ -z "${HC_PING_KEY:-}" ]; then
  printf 'Healthchecks.io project Ping key (Project Settings > Ping key): '
  stty -echo 2>/dev/null || true; read -r HC_PING_KEY; stty echo 2>/dev/null || true; echo
  [ -n "$HC_PING_KEY" ] || die "ping key required"
  setkv HC_PING_KEY "$HC_PING_KEY"
fi

# ------------------------------------------------------------------ 3. Healthchecks check (upsert)
HOSTSLUG="$(hostname -s 2>/dev/null || echo host)"
HOSTSLUG="$(printf '%s' "$HOSTSLUG" | LC_ALL=C tr 'A-Z' 'a-z' | tr -c 'a-z0-9_-' '-')"   # same rule as heartbeat.sh
# Keep an already pinned slug: on a Mac `hostname -s` can change (it became "Mac"), and re-deriving it here
# silently re-pointed a running probe at a check that does not exist. To rename on purpose, delete HC_SLUG from site.env.
SLUG="${HC_SLUG:-${SITE}-${HOSTSLUG}}"
# macOS `hostname -s` follows the network (DHCP/Bonjour) and can change; heartbeat.sh would then ping a
# slug that does not exist (404 -> false outage). Pin the slug in site.env; heartbeat.sh honours HC_SLUG.
setkv HC_SLUG "$SLUG"
say "Healthchecks check '$SLUG' (period 60 s, grace 180 s)"
# Non-interactive runs (e.g. automation): pass HC_API_KEY in the environment, or skip and create the check by hand.
if [ -z "${HC_API_KEY:-}" ] && [ -t 0 ]; then
  printf 'Healthchecks API key (read-write; used once, not saved). Enter to skip: '
  stty -echo 2>/dev/null || true; read -r HC_API_KEY || HC_API_KEY=""; stty echo 2>/dev/null || true; echo
fi
HC_API_KEY="${HC_API_KEY:-}"
if [ -n "$HC_API_KEY" ]; then
  JSON=$(printf '{"name":"%s","slug":"%s","timeout":60,"grace":180,"channels":"*","tags":"homenet %s","unique":["slug"],"desc":"HomeNet Sentinel heartbeat. Silence = host or line down; /fail = Gatus down."}' \
         "$SITE $HOSTSLUG heartbeat" "$SLUG" "$SITE")
  # key goes in via stdin so it never appears in `ps`
  CODE=$(printf 'X-Api-Key: %s\n' "$HC_API_KEY" | curl -sS -o /dev/null -w '%{http_code}' -m 20 \
         -H @- -H 'Content-Type: application/json' -d "$JSON" https://healthchecks.io/api/v3/checks/)
  HC_API_KEY=""
  case "$CODE" in 200) echo "check updated";; 201) echo "check created";; *) die "Healthchecks API returned $CODE";; esac
  echo "Add the ntfy integration in Healthchecks (topic above) BEFORE this point, or rerun to attach it (channels=*)."
else
  echo "Skipped. Create check slug '$SLUG' by hand: Period 1 min, Grace 3 min, all integrations."
fi

# ------------------------------------------------------------------ 4. Gatus
say "Starting Gatus"
cd "$KIT"
docker compose --env-file "$CONF" up -d
i=0; until curl -fsS -m 3 -o /dev/null "http://127.0.0.1:$PORT/"; do
  i=$((i+1)); [ $i -ge 20 ] && die "Gatus not answering on 127.0.0.1:$PORT; see: docker logs homenet-gatus"; sleep 2
done
echo "Gatus up: http://127.0.0.1:$PORT"

# ------------------------------------------------------------------ 5. heartbeat
say "Installing heartbeat"
mkdir -p "$INSTALL_DIR"
cp "$KIT/scripts/heartbeat.sh" "$INSTALL_DIR/heartbeat.sh"; chmod 755 "$INSTALL_DIR/heartbeat.sh"
HB_DRY_RUN=1 sh "$INSTALL_DIR/heartbeat.sh" | sed 's#hc-ping.com/[^/]*/#hc-ping.com/<key>/#' || die "heartbeat dry run failed"
if [ "$OS" = Darwin ]; then
  LABEL=com.homenet-sentinel.heartbeat
  LOG_DIR="$HOME/Library/Logs/homenet-sentinel"; mkdir -p "$LOG_DIR" "$HOME/Library/LaunchAgents"
  PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
  sed -e "s#__INSTALL_DIR__#$INSTALL_DIR#g" -e "s#__LOG_DIR__#$LOG_DIR#g" "$KIT/launchd/$LABEL.plist" >"$PLIST"
  plutil -lint "$PLIST" >/dev/null
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  echo "LaunchAgent loaded."
  # the two Mac settings that decide whether monitoring survives a power cut
  pmset -g 2>/dev/null | grep -q 'autorestart *1' || echo "WARN: 'Start up automatically after a power failure' is OFF (System Settings > Energy)."
  if fdesetup isactive >/dev/null 2>&1; then
    echo "WARN: FileVault is on: after a power cut the Mac waits at the unlock screen and NOTHING runs until you log in."
  fi
else
  LINE="* * * * * /bin/sh $INSTALL_DIR/heartbeat.sh >/dev/null 2>&1"
  # `|| true`: under set -e, grep -v returns 1 on an empty crontab and would kill this group before the echo,
  # installing an EMPTY crontab (found on the first Pi run).
  { crontab -l 2>/dev/null | grep -v 'homenet-sentinel/heartbeat.sh' || true; echo "$LINE"; } | crontab -
  # verify it stuck: on a first Pi run the line was missing afterwards with no error
  if crontab -l 2>/dev/null | grep -q 'homenet-sentinel/heartbeat.sh'; then
    echo "cron entry installed."
  else
    die "the cron entry did not stick (crontab -l does not show it). The heartbeat is NOT scheduled. See pi/README.md, 'Heartbeat not scheduled'."
  fi
fi

# ------------------------------------------------------------------ 6. test
say "Test notification"
curl -fsS -m 10 -o /dev/null -H "Title: $SITE: HomeNet Sentinel installed" -d "Test from $HOSTSLUG. If you see this, phone alerts work." \
  "${NTFY_URL:-https://ntfy.sh}/$NTFY_TOPIC" && echo "sent - check your phone"
echo
echo "Done. Within ~2 min the Healthchecks check '$SLUG' should show Up."
echo "Alert test: set HB_SIMULATE_DOWN=1 in $CONF (Healthchecks alerts in ~4 min), then back to 0."
