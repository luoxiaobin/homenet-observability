# HomeNet Sentinel - Raspberry Pi variant

A wired Pi runs the normal kit: Gatus in Docker, plus `scripts/heartbeat.sh` from cron once a minute.
No code changes are needed; `scripts/install.sh` already has a Linux path (cron). This guide fills in the Pi-specific parts.

Tested: `heartbeat.sh` under Debian bookworm **arm64 with dash and iputils ping** (same userland as Raspberry Pi OS) in a container on a Mac: numbers parse, CSV is written.
**Not tested on a real Pi:** `install.sh`'s Linux path, the cron entry, Docker Engine on the Pi, ICMP from Gatus on the Pi. Check each at the step marked CHECK.

## Hardware
Pi 3B+ or Pi 4 (1 GB or more), Ethernet cable to the router/hub, a good 5 V supply, a **high-endurance microSD or USB SSD**, a case. Pi Zero, Pi 1 and Pi 2 are not suitable.

## 1. Flash and first boot
1. Raspberry Pi Imager > **Raspberry Pi OS Lite (64-bit)**.
2. In its settings: hostname (use a **neutral** name, e.g. `hns-probe`: it shows in the router's device list), a username, **SSH with your public key**, your own time zone, **no Wi-Fi** (wired only).
3. Boot with Ethernet plugged in. In the router/hub's DHCP settings give the Pi a **reservation** so its address never changes (only if you are allowed to change that router; this kit never logs in to it).
4. `ssh <user>@<hostname>.local`

## 2. Base setup
```bash
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y cron curl iputils-ping dnsutils traceroute unattended-upgrades
sudo systemctl enable --now cron
sudo dpkg-reconfigure -plow unattended-upgrades      # security updates only (default)
timedatectl                                          # CHECK: "System clock synchronized: yes"
```
A Pi has **no battery clock**. After a power cut its clock is wrong until it syncs with the network, so the first heartbeat rows after a reboot can have odd timestamps. That is normal; do not treat a one-off glitch right after boot as an outage.

## 3. Docker Engine + Compose
Follow Docker's official **Debian** instructions (apt repository; arm64 is supported on Debian 12/13): https://docs.docker.com/engine/install/debian/
Then let your user run docker and verify:
```bash
sudo usermod -aG docker $USER && exit        # log in again
docker run --rm hello-world && docker compose version
```

## 4. Get the kit onto the Pi
Clone the repository on the Pi (it contains no secrets), replacing user/host and the repository URL:
```bash
ssh <user>@<hostname>.local
sudo apt install -y git && git clone https://github.com/luoxiaobin/homenet-observability.git homenet-sentinel && ls homenet-sentinel
```
(Alternatively, copy a zip of the repository over with `scp` and unzip it.)

## 5. Configure and install
```bash
cd ~/homenet-sentinel
sh scripts/detect-network.sh        # read-only: gateway, link type, hops (max 3)
mkdir -p ~/.config/homenet-sentinel && cp site.env.example ~/.config/homenet-sentinel/site.env && chmod 600 ~/.config/homenet-sentinel/site.env
nano ~/.config/homenet-sentinel/site.env
```
Set `SITE=site-b` (or your choice, lowercase, no spaces), `HUB_IP=<the default gateway shown by detect-network or ip route show default>`, `GATUS_PORT=8080` (change if taken). Leave `NTFY_TOPIC` empty: the installer generates one. **Type `HC_PING_KEY` yourself in that file, or at the installer's hidden prompt**; never paste keys into chat.
If the gateway is your own router behind the ISP's hub, you have double NAT: set `UPSTREAM_HUB_IP=<the ISP hub's address>` as well. Without it, the "ISP line / upstream" wording in outage reports can blame the ISP wrongly when the fault is between your router and the hub.

```bash
sh scripts/install.sh
```
It checks Docker, generates the ntfy topic (**subscribe to it in the ntfy phone app when it prints**), creates the Healthchecks check `<SITE>-<hostname>` if you give it an API key at the hidden prompt (or create it by hand: period 1 min, grace 3 min), starts Gatus, installs the cron entry, pins the check slug in `site.env`, and sends a test notification.

CHECK (each should be true before you move on):
```bash
docker ps --format '{{.Names}} {{.Status}}'                   # homenet-gatus Up
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8080/   # 200 (your GATUS_PORT)
crontab -l | grep heartbeat                                   # one line, every minute
tail -3 ~/.local/state/homenet-sentinel/logs/heartbeat.log
tail -3 ~/.local/state/homenet-sentinel/metrics-*.csv         # numeric loss/ms, monitor=ok, hc=ok
```
Open the dashboard through an SSH tunnel from your own computer: `ssh -L 8080:127.0.0.1:8080 <user>@<hostname>.local`, then http://127.0.0.1:8080. All 10 endpoints should be green within about 3 minutes, including the ICMP ones (CHECK: if the ping endpoints stay red, look at `docker logs homenet-gatus` and open an issue).

## 6. Tests (same as the other sites)
1. `HB_SIMULATE_DOWN=1` in `site.env` -> DOWN email in about 4-5 min; set `0` -> ntfy "outage report".
2. `docker stop homenet-gatus` -> immediate DOWN email; `docker start homenet-gatus`.
3. Gatus ntfy alert: temporarily add an `icmp://192.0.2.1` endpoint with an ntfy alert to `config/config.yaml`, wait about 2 minutes, remove it.
4. **Power-pull test:** unplug the Pi, plug it back in. Without touching it, within about 5 minutes: Pi pings again, container Up, cron running, Healthchecks Up. This proves the "boots headless and resumes" claim, which is the main reason for the Pi.
5. Leave the "unplug the fibre" test to the owner.

## 7. Care and feeding
- Reading results: `~/.local/state/homenet-sentinel/metrics-YYYY-MM.csv` (Unix `ts`, gateway and WAN loss/ms, monitor, hc) and `logs/heartbeat.log`.
- Updates: `sudo apt update && sudo apt full-upgrade` monthly (unattended-upgrades covers security fixes). To update Gatus: `cd ~/homenet-sentinel && docker compose --env-file ~/.config/homenet-sentinel/site.env pull && docker compose --env-file ~/.config/homenet-sentinel/site.env up -d`.
- SD cards wear out: keep a spare, or use a USB SSD.
- Healthchecks emails DOWN if the Pi, the line or power stops. It cannot tell which; the outage report after recovery guesses (see limits).

## 8. If this site replaces a Windows PC or Mac
Run both for a few days, compare CSVs, then stop the old host **and pause or delete its Healthchecks check**, or it alerts forever.

## Site facts still needed
Router/gateway and whether double NAT; where the Pi will physically sit and which port; who may approve a DHCP reservation. If the site is a short-term rental: the monitor must stay read-only and invisible to guests (neutral hostname, no dashboard on the LAN, no guest-device data collected, nothing touching the booking system), and it needs the property owner's okay on the network it joins.
