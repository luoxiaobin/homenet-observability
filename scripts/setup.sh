#!/bin/sh
# HomeNet Sentinel - guided setup for a Mac (the one command to run on a new property).
#
#   sh scripts/setup.sh                # ask a few questions, then install everything, then run the doctor
#   sh scripts/setup.sh --config-only  # only detect + write settings (installs nothing, starts nothing)
#   sh scripts/setup.sh --yes          # accept detected answers without asking (SETUP_SITE / SETUP_ISP override)
#
# Safe to rerun: it keeps your existing keys and only updates the non-secret settings.
# Read-only on the network (ping + a 3-hop traceroute). Does not log in to any router. No sudo.
# Keys (Healthchecks) are typed by you at the prompt, hidden, by install.sh; this script never sees them.
set -eu

KIT="$(cd "$(dirname "$0")/.." && pwd)"
CONF_DIR="${HB_CONF_DIR:-$HOME/.config/homenet-sentinel}"
CONF="$CONF_DIR/site.env"
OS="$(uname -s)"
YES=0; CONFIG_ONLY=0
for a in "$@"; do case "$a" in --yes) YES=1;; --config-only) CONFIG_ONLY=1;; -h|--help) sed -n '2,10p' "$0"; exit 0;; esac; done
[ -t 0 ] || YES=1   # nobody to ask

say()  { printf '\n== %s\n' "$*"; }
die()  { printf '\nERROR: %s\n' "$*" >&2; exit 1; }
note() { printf '   %s\n' "$*"; }
# ask VAR "question" default
ask() {
  if [ "$YES" = 1 ]; then eval "$1=\$3"; return; fi
  printf '%s [%s]: ' "$2" "$3"; read -r _v || _v=""; _v="${_v:-$3}"; eval "$1=\$_v"
}
yesno() { # question default(y/n) -> returns 0 for yes
  if [ "$YES" = 1 ]; then [ "$2" = y ]; return; fi
  printf '%s [%s]: ' "$1" "$2"; read -r _a || _a=""; _a="${_a:-$2}"; case "$_a" in y|Y|yes) return 0;; *) return 1;; esac
}
cur() { [ -f "$CONF" ] && sed -n "s/^$1=//p" "$CONF" | tail -1 | tr -d '"' || true; }
setkv() { # key value [quote]   rewrite one line; secrets in other lines are untouched
  tmp="$CONF.tmp"; grep -v "^$1=" "$CONF" >"$tmp" || true
  if [ "${3:-}" = q ]; then printf '%s="%s"\n' "$1" "$2" >>"$tmp"; else printf '%s=%s\n' "$1" "$2" >>"$tmp"; fi
  mv "$tmp" "$CONF"; chmod 600 "$CONF"
}
is_private() { case "$1" in 10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0;; *) return 1;; esac; }
pings() { ping -c 2 -t 3 "$1" >/dev/null 2>&1; }

printf 'HomeNet Sentinel setup\n'
printf 'It watches this property'"'"'s internet, tells you on your phone when it breaks, and keeps a history.\n'

# -------------------------------------------------------------- 1. what this computer needs
say "1. Checking this computer"
[ "$OS" = Darwin ] || die "this script is for macOS. (Ubuntu / Raspberry Pi / Windows have their own packages.)"
command -v curl >/dev/null || die "curl is missing"
command -v python3 >/dev/null || die "python3 is missing. Run: xcode-select --install"
if [ "$CONFIG_ONLY" = 0 ]; then
  if ! docker info >/dev/null 2>&1; then
    note "Docker is not running (or not installed). Sentinel needs a Docker engine."
    note "Install OrbStack (https://orbstack.dev, free for home use) or open Docker Desktop, set it to start at login,"
    note "then run this script again. Nothing has been changed."
    exit 1
  fi
  note "Docker: running"
fi
note "macOS $(sw_vers -productVersion 2>/dev/null || echo ?), python3, curl: ok"

# -------------------------------------------------------------- 2. where is this computer on the network?
say "2. Finding your router (read-only)"
GW="$(route -n get default 2>/dev/null | awk '/gateway:/{print $2; exit}')"
IFACE="$(route -n get default 2>/dev/null | awk '/interface:/{print $2; exit}')"
[ -n "$GW" ] || die "no network connection found. Connect this Mac to the home network and rerun."
case "$IFACE" in utun*|ppp*|ipsec*) die "internet goes through a VPN ($IFACE). Turn the VPN / Tailscale exit node off and rerun.";; esac
PORT_NAME="$(networksetup -listallhardwareports 2>/dev/null | awk -v d="$IFACE" '/^Hardware Port:/{p=substr($0,16)} /^Device:/{ if ($2==d) {print p; exit} }')"
note "Router (default gateway): $GW   via ${PORT_NAME:-$IFACE}"
case "$PORT_NAME" in *Wi-Fi*|*AirPort*) note "This Mac is on Wi-Fi. It works, but a cable gives cleaner readings (Wi-Fi noise looks like line trouble).";; esac

# a second router behind/in front of ours (ISP hub + your own router = "double NAT")
ISPIP=""
HOP2="$(traceroute -n -m 3 -q 1 -w 1 1.1.1.1 2>/dev/null | awk '$1==2{print $2}')"
if [ -n "$HOP2" ] && [ "$HOP2" != "*" ] && [ "$HOP2" != "$GW" ] && is_private "$HOP2"; then ISPIP="$HOP2"; fi
[ -z "$ISPIP" ] && [ "$GW" != 192.168.2.1 ] && pings 192.168.2.1 && ISPIP=192.168.2.1   # 192.168.2.1: a common ISP-hub default address
if [ -n "$ISPIP" ]; then
  note "A second device sits between your router and the internet: $ISPIP (probably your ISP's modem/hub)."
  note "Watching it too lets Sentinel tell 'my router' apart from 'my ISP's box' apart from 'the line'."
  yesno "Watch $ISPIP as the ISP hub?" y && : || ISPIP=""
else
  note "No second device found: your router is the only box between you and the ISP. (That is fine.)"
fi

# -------------------------------------------------------------- 3. a few questions
say "3. A few questions"
DEF_SITE="$(cur SITE)"; DEF_SITE="${SETUP_SITE:-${DEF_SITE:-home}}"
ask SITE "Name for this property (short, letters/numbers, e.g. home)" "$DEF_SITE"
SITE="$(printf '%s' "$SITE" | LC_ALL=C tr 'A-Z' 'a-z' | tr -c 'a-z0-9-\n' '-' | sed 's/^-*//;s/-*$//')"
[ -n "$SITE" ] || die "the property name can't be empty"
DEF_ISP="$(cur DASH_ISP_NAME)"; DEF_ISP="${SETUP_ISP:-${DEF_ISP:-your ISP}}"
if [ -n "$ISPIP" ]; then ask ISPLABEL "What do you call the ISP's box? (shown on the status page)" "${DEF_ISP:-the ISP hub}"; else ISPLABEL="$DEF_ISP"; fi
ISPLABEL="$(printf '%s' "$ISPLABEL" | tr -cd 'A-Za-z0-9 _.-')"
DEF_GWN="$(cur DASH_GW_NAME)"; DEF_GWN="${DEF_GWN:-your router}"
GWLABEL="$(printf '%s' "$DEF_GWN" | tr -cd 'A-Za-z0-9 _.-')"

# a free local port for Gatus (keep ours if it is already running)
GP="$(cur GATUS_PORT)"
busy() { lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1; }
if [ -z "$GP" ] || { busy "$GP" && ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx homenet-gatus; }; then
  GP=8080; while busy "$GP" && [ "$GP" -lt 8100 ]; do GP=$((GP+1)); done
fi
TZN="$(readlink /etc/localtime 2>/dev/null | sed 's#.*/zoneinfo/##')"; TZN="${TZN:-UTC}"

# -------------------------------------------------------------- 4. write the settings (no secrets)
say "4. Saving settings"
mkdir -p "$CONF_DIR"; chmod 700 "$CONF_DIR"
[ -f "$CONF" ] || { cp "$KIT/site.env.example" "$CONF"; chmod 600 "$CONF"; }
setkv SITE "$SITE"
setkv HUB_IP "$GW"
if [ -n "$ISPIP" ]; then setkv UPSTREAM_HUB_IP "$ISPIP"; else grep -q '^UPSTREAM_HUB_IP=' "$CONF" && setkv UPSTREAM_HUB_IP ""; fi
setkv GATUS_PORT "$GP"
setkv DASH_GW_NAME "$GWLABEL" q
setkv DASH_ISP_NAME "${ISPLABEL:-your ISP}" q
setkv TZ_NAME "$TZN"
note "Property: $SITE   Router: $GW   ISP hub: ${ISPIP:-none}   Gatus port: $GP   Time zone: $TZN"
note "Saved to $CONF (private; keys are not shown)"

if [ "$CONFIG_ONLY" = 1 ]; then printf '\nSettings written. (--config-only: nothing was installed.)\n'; exit 0; fi

# -------------------------------------------------------------- 5. install
say "5. Installing (Gatus, heartbeat, status page)"
note "You will be asked for your Healthchecks keys next. They are typed hidden and are not saved in this script's output."
note "Don't have a Healthchecks account yet? Press Enter to skip the API key; the doctor will tell you what's still missing."
sh "$KIT/scripts/install.sh"
sh "$KIT/dashboard/install-dashboard.sh"

# -------------------------------------------------------------- 6. verify
say "6. Doctor (checking everything)"
sleep 8
sh "$KIT/scripts/doctor.sh" --notify || true

printf '\nDone. Re-check any time with:  sh scripts/doctor.sh\n'
printf 'See it on your phone: install Tailscale, then run:  tailscale serve --bg --https=8443 8787\n'
