#!/bin/sh
# HomeNet Sentinel - Step 1: how is this computer attached to the network?
# READ-ONLY. Runs: route/ip, ifconfig, networksetup (list only), arp, scutil --dns,
# traceroute (3 hops), and 20 pings to the gateway. Changes nothing, needs no sudo.
# POSIX sh (macOS /bin/sh OK). Usage:  sh detect-network.sh [expected_hub_ip]
# Tip: sh detect-network.sh | tee ~/Desktop/network-detect.txt   (then share it when asking for help)

HUB="${1:-192.168.2.1}"   # expected ISP-hub address (192.168.2.1 is a common default); pass your own as the first argument
OS="$(uname -s)"
# quick ping with a hard time limit (macOS: -t secs overall; Linux: -W per reply, -w overall)
pq() { # count host
  if [ "$OS" = "Darwin" ]; then ping -c "$1" -t 3 "$2"; else ping -c "$1" -W 2 -w 3 "$2"; fi
}
say() { printf '%s\n' "$*"; }
hr()  { say "------------------------------------------------------------"; }

hr; say "HomeNet Sentinel - network position check  ($(date '+%Y-%m-%d %H:%M %Z'))"; say "Expected ISP hub: $HUB"; hr

# ---------- 1. default gateway + interface ----------
GW=""; IFACE=""
if [ "$OS" = "Darwin" ]; then
  RT="$(route -n get default 2>/dev/null)"
  GW="$(printf '%s\n' "$RT" | awk '/gateway:/{print $2; exit}')"
  IFACE="$(printf '%s\n' "$RT" | awk '/interface:/{print $2; exit}')"
else
  RT="$(ip route show default 2>/dev/null | head -1)"
  GW="$(printf '%s\n' "$RT" | awk '{for(i=1;i<=NF;i++) if($i=="via") print $(i+1)}')"
  IFACE="$(printf '%s\n' "$RT" | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}')"
fi
say "Default gateway : ${GW:-NONE FOUND}"
say "Default route via: ${IFACE:-NONE FOUND}"

# ---------- 2. what kind of interface is that? ----------
KIND="unknown"; MEDIA=""
if [ "$OS" = "Darwin" ]; then
  PORT="$(networksetup -listallhardwareports 2>/dev/null | awk -v d="$IFACE" '/^Hardware Port:/{p=substr($0,16)} /^Device:/{ if ($2==d) {print p; exit} }')"
  say "Hardware port  : ${PORT:-unknown}"
  case "$PORT" in
    *Wi-Fi*|*AirPort*) KIND="wifi" ;;
    *Ethernet*|*LAN*|*Thunderbolt\ Bridge*) KIND="ethernet" ;;
  esac
  case "$IFACE" in utun*|ppp*|ipsec*) KIND="vpn" ;; esac
  MEDIA="$(ifconfig "$IFACE" 2>/dev/null | awk -F': ' '/media:/{print $2; exit}')"
  MYIP="$(ipconfig getifaddr "$IFACE" 2>/dev/null)"
else
  case "$IFACE" in wl*) KIND="wifi" ;; tun*|tailscale*|wg*) KIND="vpn" ;; en*|eth*) KIND="ethernet" ;; esac
  SPEED="$(sed -n '1p' "/sys/class/net/$IFACE/speed" 2>/dev/null)"
  [ "${SPEED:-0}" -gt 0 ] 2>/dev/null && MEDIA="$SPEED Mb/s"
  MYIP="$(ip -4 -o addr show dev "$IFACE" 2>/dev/null | awk '{print $4}' | head -1)"
fi
say "Link type      : $KIND   ${MEDIA:+(media: $MEDIA)}"
say "This device IP : ${MYIP:-unknown}"

# ---------- 3. DNS servers this machine uses ----------
if [ "$OS" = "Darwin" ]; then
  DNS="$(scutil --dns 2>/dev/null | awk '/nameserver\[[0-9]+\]/{print $3}' | awk '!s[$0]++' | head -4 | tr '\n' ' ')"
else
  DNS="$(awk '/^nameserver/{print $2}' /etc/resolv.conf 2>/dev/null | head -4 | tr '\n' ' ')"
fi
say "DNS servers    : ${DNS:-unknown}"

# ---------- 4. gateway MAC (compare with the sticker on the hub or your router) ----------
GWMAC=""
if [ -n "$GW" ]; then
  pq 1 "$GW" >/dev/null 2>&1
  if [ "$OS" = "Darwin" ]; then GWMAC="$(arp -n "$GW" 2>/dev/null | awk '{print $4}' | head -1)"
  else GWMAC="$(ip neigh show "$GW" 2>/dev/null | awk '{print $5}' | head -1)"; fi
fi
say "Gateway MAC    : ${GWMAC:-unknown}"

# ---------- 5. first hop towards the internet ----------
HOP1=""; HOP2=""
if command -v traceroute >/dev/null 2>&1; then
  TR="$(traceroute -n -m 3 -q 1 -w 1 1.1.1.1 2>/dev/null)"
  HOP1="$(printf '%s\n' "$TR" | awk '$1==1{print $2}')"
  HOP2="$(printf '%s\n' "$TR" | awk '$1==2{print $2}')"
fi
say "Traceroute hop1: ${HOP1:-n/a}   hop2: ${HOP2:-n/a}"

# ---------- 6. 20 quick pings to the gateway: latency + jitter ----------
LOSS=""; MIN=""; AVG=""; MAX=""; SD=""
if [ -n "$GW" ]; then
  if pq 1 "$GW" >/dev/null 2>&1; then OUT="$(ping -c 20 -i 0.2 "$GW" 2>/dev/null)"; else OUT=""; say "Gateway did not answer a test ping (some routers ignore ping; not necessarily a fault)."; fi
  LOSS="$(printf '%s\n' "$OUT" | sed -n 's/.* \([0-9.]*\)% packet loss.*/\1/p')"
  STATS="$(printf '%s\n' "$OUT" | sed -n 's/.*= \([0-9.]*\)\/\([0-9.]*\)\/\([0-9.]*\)\/\([0-9.]*\) ms.*/\1 \2 \3 \4/p')"
  # shellcheck disable=SC2086
  set -- $STATS; MIN="${1:-}"; AVG="${2:-}"; MAX="${3:-}"; SD="${4:-}"
  [ -n "$OUT" ] && say "Gateway ping x20: loss=${LOSS:-?}%  min/avg/max/jitter = ${MIN:-?}/${AVG:-?}/${MAX:-?}/${SD:-?} ms"
fi
HUBOK="no"
if [ "$HUB" != "$GW" ]; then
  pq 2 "$HUB" >/dev/null 2>&1 && HUBOK="yes"
  say "Expected hub $HUB reachable by ping: $HUBOK"
fi

# ---------- verdict ----------
hr; say "WHAT THIS MEANS"; hr
LEVEL="MEDIUM"
if [ "$KIND" = "vpn" ]; then
  LEVEL="UNKNOWN"
  say "! The default route goes through a VPN/tunnel ($IFACE), e.g. a Tailscale exit node or a work VPN."
  say "  Pings and DNS tests would measure the tunnel, not your ISP line. Turn the exit node/VPN off, rerun."
elif [ "$GW" = "$HUB" ]; then
  say "+ The default gateway IS the ISP hub ($HUB). Any other routers are in AP/bridge mode (or this device is plugged straight into the hub)."
  if [ "$KIND" = "ethernet" ]; then
    LEVEL="LOW"
    say "+ Connection is wired. Gateway readings are close to 'device -> hub' with no Wi-Fi in the path."
    say "  Cannot be proven in software whether the cable goes straight to the hub or to a mesh node in AP mode"
    say "  (AP-mode nodes are invisible to traceroute). Check the physical cable, and the jitter below:"
    say "    ~<1 ms avg, max <5 ms, 0% loss  -> consistent with a direct hub port (best case)"
    say "    ~1-3 ms avg                     -> probably via a mesh node on wired backhaul; still good"
    say "    >3 ms avg or spikes >30 ms      -> a Wi-Fi/mesh hop is probably in the path; treat latency as 'mesh + line'"
  elif [ "$KIND" = "wifi" ]; then
    LEVEL="HIGH"
    say "! Connection is Wi-Fi. Every reading includes Wi-Fi + the mesh backhaul. Good for 'is the house online'"
    say "  and DNS/HTTP checks; NOT good for judging the ISP line (latency/loss can be Wi-Fi noise)."
    say "  Fix later by moving the monitor to a wired port, ideally an ISP-hub LAN port (the Raspberry Pi plan)."
  else
    say "? Could not classify the interface type; use the jitter numbers and trace the cable."
  fi
else
  LEVEL="HIGH"
  say "! The default gateway is $GW, NOT the ISP hub ($HUB)."
  say "  Most likely your own router is in Router mode with the ISP hub behind it (double NAT),"
  say "  or your router is the DHCP server. Then every packet crosses your router before it reaches the ISP."
  say "  Hub reachable from here by ping: $HUBOK  (if 'no', the ping of $HUB will fail in Gatus - that is expected)."
  say "  Consequence: 'gateway' checks measure your router; the hub check measures router+hub. Still useful for"
  say "  'is the internet up', but it can't isolate the ISP's line from your own equipment. In the kit, set HUB_IP=$GW and"
  say "  UPSTREAM_HUB_IP=$HUB in site.env (only if the hub answers)."
  [ -n "$HOP2" ] && say "  Hop 2 is $HOP2 ($( [ "$HOP2" = "$HUB" ] && echo 'the ISP hub - confirms your router is in front of it' || echo 'not the hub IP' ))."
fi
if [ -n "$HOP1" ] && [ "$HOP1" != "*" ] && [ -n "$GW" ] && [ "$HOP1" != "$GW" ]; then
  say "! Traceroute hop1 ($HOP1) differs from the default gateway ($GW): there may be a second router/VPN in the path."
fi
hr; say "READING CLEANLINESS: $LEVEL   (LOW = best for judging the ISP line; HIGH = only trust up/down, not quality)"; hr

