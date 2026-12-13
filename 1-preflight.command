#!/bin/sh
# HomeNet Sentinel - step 1 preflight. READ-ONLY: changes nothing on this Mac or the network.
# Output is saved to out/preflight.txt (next to this script) so you can read or share it.
cd "$(dirname "$0")" || exit 1
OUT=out/preflight.txt
{
  echo "=== date: $(date)"
  echo "=== macOS: $(sw_vers -productVersion)  arch: $(uname -m)  host: $(hostname -s)"
  echo; echo "=== network position"; sh scripts/detect-network.sh
  echo; echo "=== IPv6 default route"; route -n get -inet6 default 2>&1 | grep -E 'gateway|interface' || echo "none"
  echo; echo "=== docker"
  if command -v docker >/dev/null 2>&1; then
    docker context show 2>&1; docker info --format 'engine={{.ServerVersion}} os={{.OperatingSystem}} cpus={{.NCPU}} mem={{.MemTotal}}' 2>&1 | head -3
    docker ps --format '{{.Names}}  {{.Image}}  {{.Ports}}' 2>&1 | head -20
  else echo "docker CLI not found"; fi
  ls -d /Applications/OrbStack.app /Applications/Docker.app 2>/dev/null || echo "no OrbStack.app / Docker.app"
  command -v brew >/dev/null 2>&1 && echo "brew: $(brew --version | head -1)" || echo "no Homebrew"
  echo; echo "=== listeners on 8080 / 3001 (must be empty for 8080)"
  lsof -nP -iTCP:8080 -sTCP:LISTEN 2>/dev/null; lsof -nP -iTCP:3001 -sTCP:LISTEN 2>/dev/null; echo "(end)"
  echo; echo "=== power-cut survival"
  pmset -g 2>/dev/null | grep -Ei 'autorestart|sleep ' 
  fdesetup status 2>&1
  echo "autologin user: $(defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser 2>/dev/null || echo none)"
  echo; echo "=== tools"; for t in curl dig traceroute plutil launchctl; do printf '%s: ' $t; command -v $t || echo MISSING; done
  echo; echo "=== tailscale"; (command -v tailscale || ls /Applications/Tailscale.app) 2>/dev/null || echo "not installed"
} > "$OUT" 2>&1
echo "Preflight saved to $PWD/$OUT - you can close this window."
