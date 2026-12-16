#!/bin/sh
# Installs the read-only status page on Linux / Raspberry Pi as a per-user systemd service (127.0.0.1 only),
# plus the weekly digest as a cron entry. No sudo here; one optional sudo line is printed at the end.
# Reads only the SITE, GATUS_PORT and DASH_* name lines of site.env; prints no secrets.
set -eu
DASH_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DASH_DIR/.." && pwd)"
CONF="${HB_CONF:-$HOME/.config/homenet-sentinel/site.env}"
PORT="${DASH_PORT:-8787}"
PY="$(command -v python3)" || { echo "python3 not found: sudo apt install -y python3" >&2; exit 1; }
command -v systemctl >/dev/null || { echo "systemd not found" >&2; exit 1; }
kv() { sed -n "s/^$1=//p" "$CONF" | tail -1 | tr -cd 'A-Za-z0-9_.-'; }
kvt() { sed -n "s/^$1=//p" "$CONF" | tail -1 | tr -cd 'A-Za-z0-9 _.-'; }
SITE="$(kv SITE)"; GP="$(kv GATUS_PORT)"; GP="${GP:-8080}"
GWN="$(kvt DASH_GW_NAME)"; GWN="${GWN:-your router}"; ISPN="$(kvt DASH_ISP_NAME)"; ISPN="${ISPN:-the ISP hub}"
[ -n "$SITE" ] || { echo "SITE not set in $CONF" >&2; exit 1; }

UNIT_DIR="$HOME/.config/systemd/user"; mkdir -p "$UNIT_DIR"
UNIT="$UNIT_DIR/homenet-sentinel-dashboard.service"
cat >"$UNIT" <<EOF
[Unit]
Description=HomeNet Sentinel status page (read-only, 127.0.0.1)
After=network-online.target

[Service]
ExecStart=$PY -I $DASH_DIR/server.py
Environment=DASH_PORT=$PORT
Environment=SITE=$SITE
Environment=GATUS_PORT=$GP
Environment="DASH_GW_NAME=$GWN"
Environment="DASH_ISP_NAME=$ISPN"
Restart=always
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=default.target
EOF
systemctl --user daemon-reload
systemctl --user enable --now homenet-sentinel-dashboard.service
# enable --now does not restart an already running service: restart so a rerun after an update
# picks up new server code and unit settings
systemctl --user restart homenet-sentinel-dashboard.service
echo "status page on http://127.0.0.1:$PORT (this device only)"

# weekly digest, Sundays 18:00 -> ntfy; skip with NO_DIGEST=1
if [ "${NO_DIGEST:-0}" != 1 ] && command -v crontab >/dev/null; then
  { crontab -l 2>/dev/null | grep -v 'weekly-digest.sh' || true; echo "0 18 * * 0 /bin/sh $ROOT/scripts/weekly-digest.sh >/dev/null 2>&1"; } | crontab -
  echo "weekly digest scheduled: Sundays 18:00"
fi

# a user service only runs while you are logged in unless "linger" is on; the Pi must start it at boot
if [ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" != yes ]; then
  echo
  echo "ONE MORE STEP (needs sudo, so it is yours to run): make the page start at boot without a login:"
  echo "    sudo loginctl enable-linger $USER"
fi
echo "Next: tailscale serve --bg --https=8443 $PORT   (after Tailscale is installed and signed in)"
