#!/bin/sh
# Installs the read-only status page as a per-user launch agent (127.0.0.1 only).
# Reads only the SITE and GATUS_PORT lines of site.env; prints no secrets.
set -eu
DASH_DIR="$(cd "$(dirname "$0")" && pwd)"
CONF="${HB_CONF:-$HOME/.config/homenet-sentinel/site.env}"
LOG_DIR="$HOME/Library/Logs/homenet-sentinel"
PORT="${DASH_PORT:-8787}"
PY="$(command -v python3)"
kv() { sed -n "s/^$1=//p" "$CONF" | tail -1 | tr -cd 'A-Za-z0-9_.-'; }
kvt() { sed -n "s/^$1=//p" "$CONF" | tail -1 | tr -cd 'A-Za-z0-9 _.-'; }   # text values may contain spaces
GWN="$(kvt DASH_GW_NAME)"; GWN="${GWN:-your router}"; ISPN="$(kvt DASH_ISP_NAME)"; ISPN="${ISPN:-the ISP hub}"
SITE="$(kv SITE)"; GP="$(kv GATUS_PORT)"; GP="${GP:-8080}"
[ -n "$SITE" ] || { echo "SITE not set in site.env" >&2; exit 1; }
mkdir -p "$LOG_DIR" "$HOME/Library/LaunchAgents"
OUT="$HOME/Library/LaunchAgents/com.homenet-sentinel.dashboard.plist"
sed -e "s|__PYTHON__|$PY|" -e "s|__DASH_DIR__|$DASH_DIR|" -e "s|__DASH_PORT__|$PORT|" \
    -e "s|__SITE__|$SITE|" -e "s|__GATUS_PORT__|$GP|" -e "s|__LOG_DIR__|$LOG_DIR|" -e "s|__GW_NAME__|$GWN|" -e "s|__ISP_NAME__|$ISPN|" \
    "$DASH_DIR/com.homenet-sentinel.dashboard.plist" > "$OUT"
launchctl bootout "gui/$(id -u)/com.homenet-sentinel.dashboard" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$OUT"
echo "dashboard on http://127.0.0.1:$PORT (local only). Next: tailscale serve --bg --https=8443 $PORT"

# weekly digest (Sundays 18:00) -> ntfy; skip with NO_DIGEST=1
if [ "${NO_DIGEST:-0}" != 1 ]; then
  ROOT="$(cd "$DASH_DIR/.." && pwd)"
  DOUT="$HOME/Library/LaunchAgents/com.homenet-sentinel.digest.plist"
  sed -e "s|__INSTALL_DIR__|$ROOT|" -e "s|__LOG_DIR__|$LOG_DIR|" "$ROOT/launchd/com.homenet-sentinel.digest.plist" > "$DOUT"
  launchctl bootout "gui/$(id -u)/com.homenet-sentinel.digest" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$DOUT"
  echo "weekly digest scheduled: Sundays 18:00"
fi
