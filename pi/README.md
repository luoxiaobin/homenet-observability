# HomeNet Sentinel on a Raspberry Pi (Pi 3 and up)

This is the setup guide for **one Pi at one property**. Repeat it for each property you want to watch (section 14 has the checklist and the values to fill in).

**Status (December 2026):** proven on a real Raspberry Pi 3 (Raspberry Pi OS Lite 64-bit, Debian 13 "trixie"). Working: flashing, Docker, the kit, `site.env`, Gatus with all 10 checks green (including ICMP inside Docker), the status page as a systemd user service, Tailscale access from a phone, phone alerts, the doctor's Pi checks (clock, power supply, temperature, storage), and recovery after a power pull. Acceptance tests 1 to 4 (section 10) passed. A 48-hour side-by-side comparison with a second probe is still in progress; section 13 lists what is not yet proven.

## How to read this guide

- **Every block says where to type it.** The label is in bold above the block:
  - **[COMPUTER]** = a terminal on the computer you set the Pi up from (Mac, Linux or Windows with `ssh`).
  - **[PI]** = a terminal connected to the Pi by `ssh`. The prompt shows the Pi's hostname, e.g. `you@hns-probe:~ $`. If you see the Pi's hostname in the prompt, you are on the Pi.
  - A [COMPUTER] command typed on the Pi does no harm, but it fails. Check the prompt first.
- **Run commands one at a time.** Pasting several lines at once can swallow the output, so you cannot see what happened. Paste a multi-line block as a whole only where it says so.
- Every step has a **CHECK**. If a check fails, stop and note what you saw. Do not skip ahead.
- Never paste a key into a chat, an issue or a forum. Keys go into the `nano` window or the installer's hidden prompt.

In the examples, the Pi's hostname is `hns-probe`, `SITE` is `home-pi` and the user is `you`. Replace them with your own values from section 3.

## 1. The plan

The Pi is meant to be a **permanent probe**: it is wired, it has no login screen to get stuck on after a power cut, and it does not share a computer with anything else.

If you already run HomeNet Sentinel on another computer at the same property (for example a Mac on Wi-Fi), you can **commission** the Pi beside it:

1. **Commissioning (about a week):** run the Pi next to the existing probe. Leave the old one running. Both watch the same line, so their numbers should agree, and the old probe still protects you if the Pi has a problem.
2. **Retire the old probe** once the acceptance tests in section 10 pass (section 11 has the steps).

To keep the two apart during commissioning, give the Pi its own `SITE` (e.g. `home-pi`), its own Healthchecks check and its own ntfy topic. Expect **two sets of messages** during an outage while both run; that is the point of commissioning.

If there is no other probe, skip commissioning and test 5.

## 2. What you need

- Raspberry Pi 3 (3B or 3B+) or newer, a **5 V 2.5 A** power supply that is not a phone charger, a **high-endurance microSD card** (16 GB or more), an **Ethernet cable** and a case. Pi Zero, Pi 1 and Pi 2 are not suitable.
- A free **LAN port** on the router the Pi will sit behind.
- A computer with `ssh` to flash the card; your Healthchecks login; the ntfy app on your phone; optionally a Tailscale account.
- About 60 minutes.

**Where to plug in.** The Pi should see the network the way your devices do. If your own router sits behind the ISP's hub (double NAT), a port on **your router** shows what the house experiences, while a port on the ISP hub gives a cleaner view of the line but hides problems inside the house. For a first Pi, use your own router. If the ISP's hub is your only router, plug into the hub.

## 3. Values for this property

Fill this in before you start.

| Setting | Example | Your value |
|---|---|---|
| Hostname | `hns-probe` (neutral: it shows in the router's device list) | |
| `SITE` | `home-pi` (lowercase letters, digits, dashes) | |
| `HUB_IP` (the router the Pi plugs into) | found with `detect-network.sh` | |
| `UPSTREAM_HUB_IP` (the ISP's box, only if double NAT) | found with `detect-network.sh`; leave empty otherwise | |
| `DASH_GW_NAME` | `"your router"` | |
| `DASH_ISP_NAME` | `"the ISP hub"` | |
| Healthchecks check name | `home-pi-hns-probe` (= `SITE` + `-` + hostname) | |

The rules that keep several Pis apart: **hostname, `SITE`, ntfy topic and Healthchecks check must all be different per Pi.** The Healthchecks **Ping key** belongs to the project, so every Pi uses the same one.

## 4. Flash the SD card [COMPUTER]

1. Install **Raspberry Pi Imager** (raspberrypi.com/software).
2. Choose your Pi model, OS **Raspberry Pi OS (other) > Raspberry Pi OS Lite (64-bit)**, and your card.
3. Click **Next**, then **Edit settings** (OS customisation):
   - Hostname: your value from section 3
   - Username and a password you will remember
   - Wi-Fi: **leave blank** (wired only)
   - Locale: your own time zone
   - Services: **Enable SSH** (password authentication is fine to start; switch to a key later)
   - Raspberry Pi Connect: off. Tailscale (section 9) is how you reach the Pi remotely.
4. Write the card. Put it in the Pi, plug in the Ethernet cable, then the power.
5. Wait 2 minutes. Then:

**[COMPUTER]**
```bash
ssh you@hns-probe.local
```
The first time it asks "Are you sure you want to continue connecting?": type `yes`.

**CHECK:** you get a prompt `you@hns-probe:~ $`. If `.local` does not resolve, find the Pi's IP address in your router's device list (read only; change nothing there) and use that instead.

## 5. Base setup [PI]

One at a time:

**[PI]**
```text
sudo apt update && sudo apt full-upgrade -y
```
**[PI]**
```text
sudo apt install -y git cron curl iputils-ping dnsutils traceroute iproute2 python3 unattended-upgrades
```
**[PI]**
```text
sudo systemctl enable --now cron
```
**[PI]**
```text
sudo dpkg-reconfigure -plow unattended-upgrades
```
Accept the default (security updates).

**[PI]**
```text
timedatectl
```
**CHECK:** "System clock synchronized: yes".

A Pi has no battery clock. After a power cut its clock is wrong until it reaches the network, so the first minute of readings after a reboot can look odd. That is normal.

## 6. Docker [PI]

The official Debian instructions. This one block is meant to be pasted as a whole:

**[PI]**
```text
sudo apt-get install -y ca-certificates curl
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
sudo apt-get update
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo usermod -aG docker $USER
```
Log out so the new group applies, and log in again (`exit`, then the `ssh` command from section 4). Then:

**[PI]**
```text
docker run --rm hello-world && docker compose version
```
**CHECK:** "Hello from Docker!" and a Compose version. If it complains about the architecture, you flashed the 32-bit OS: reflash the 64-bit one.

## 7. Get the kit [PI]

The repository contains no secrets.

**[PI]**
```text
git clone https://github.com/luoxiaobin/homenet-observability.git ~/homenet-sentinel && ls ~/homenet-sentinel
```
**CHECK:** you see `scripts`, `dashboard`, `config`, `docker-compose.yml`, `pi` and the rest.

To update later: `cd ~/homenet-sentinel && git pull` (section 11). If the Pi cannot reach GitHub, copy the kit from another computer instead, for example from a clone there: `git archive --format=tar main | ssh you@hns-probe.local 'mkdir -p ~/homenet-sentinel && tar -x -C ~/homenet-sentinel'`.

## 8. Configure and install [PI]

### 8a. Look at the network

**[PI]**
```text
cd ~/homenet-sentinel
sh scripts/detect-network.sh
```
**CHECK:** note the **default gateway** (that is your `HUB_IP`) and whether a second device answers at hop 2 (double NAT: that is your `UPSTREAM_HUB_IP`). The link type should be `ethernet`. "Reading cleanliness: LOW" is the best.

### 8b. Create the Healthchecks check by hand (recommended)

The installer can create the check itself, but only with a Healthchecks **read-write API key**, which Healthchecks shows **once, at creation**. Making a new API key is fine; do not revoke the **Ping key**, because every probe uses it. The simplest path is to create the check yourself first.

In Healthchecks.io, open your project > **Add Check**:
- **Name** and **Slug:** your check name from section 3, e.g. `home-pi-hns-probe` (the slug must match exactly; the heartbeat pings it)
- **Period:** 1 minute. **Grace:** 3 minutes.
- Tick the **email** integration.
- Save.

Why before the installer: a ping to a slug that does not exist returns 404, and the heartbeat treats that as a failed report, which looks like an outage.

### 8c. Settings file

**[PI]**
```text
mkdir -p ~/.config/homenet-sentinel
cp site.env.example ~/.config/homenet-sentinel/site.env
chmod 600 ~/.config/homenet-sentinel/site.env
nano ~/.config/homenet-sentinel/site.env
```
Set these lines with your values from section 3, adding any that are not in the file yet (leave `NTFY_TOPIC` empty; the installer makes one):
```
SITE=home-pi
HUB_IP=<your router's address>
UPSTREAM_HUB_IP=<the ISP hub's address, or leave empty>
GATUS_PORT=8080
DASH_GW_NAME="your router"
DASH_ISP_NAME="the ISP hub"
TZ_NAME=<your time zone, e.g. Europe/London>
```
Add your Healthchecks **Ping key** on the `HC_PING_KEY=` line (Healthchecks > your project > Settings > Ping key). Type or paste it **in the nano window** only. Save with Ctrl-O, Enter, Ctrl-X.

### 8d. Install

**[PI]**
```text
sh scripts/install.sh
```
It will:
- check Docker and that port 8080 is free;
- print a **ntfy topic**: open the ntfy app and **subscribe to it now**;
- ask for a Healthchecks **API key**: press **Enter to skip**, because you created the check in 8b;
- start Gatus, install the once-a-minute cron entry, and send a test message to your phone.

Read the last lines. You must see **`cron entry installed.`** If the installer stops with "the cron entry did not stick", go to section 12, "Heartbeat not scheduled".

**CHECK** (one at a time):

**[PI]**
```text
docker ps --format '{{.Names}} {{.Status}}'
```
Expect `homenet-gatus ... Up`.

**[PI]**
```text
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8080/
```
Expect `200`.

**[PI]**
```text
crontab -l | grep heartbeat
```
Expect **one line** ending in `heartbeat.sh >/dev/null 2>&1`. Nothing printed means the heartbeat is not scheduled: go to section 12.

**[PI]**
```text
sleep 90; tail -3 ~/.local/state/homenet-sentinel/metrics-*.csv
```
Expect rows of numbers. Then the heartbeat log should show `monitor=ok` and `hc=ok`:

**[PI]**
```text
tail -3 ~/.local/state/homenet-sentinel/logs/heartbeat.log
```
You should also have the test message on your phone, and Healthchecks should show the check **Up** within about 2 minutes.

If the ICMP checks stay red in Gatus after 3 minutes, see section 12. On the reference Pi 3 they went green without any extra settings.

## 9. Status page and phone access [PI]

**[PI]**
```text
sh dashboard/install-dashboard-linux.sh
```
It installs the read-only status page as a systemd user service (listening on 127.0.0.1 only) and adds the weekly summary to cron. So that the page starts at boot without anyone logging in:

**[PI]**
```text
sudo loginctl enable-linger $USER
```
**[PI]**
```text
curl -s http://127.0.0.1:8787/healthz
```
**CHECK:** `ok`.

Optional: Tailscale, so you can open the page privately from your phone:

**[PI]**
```text
curl -fsSL https://tailscale.com/install.sh | sh
```
**[PI]**
```text
sudo tailscale up --hostname=hns-probe
```
It prints a login URL: open it and approve the device with your Tailscale account. Then, one at a time:

**[PI]**
```text
sudo tailscale set --operator=$USER
```
**[PI]**
```text
tailscale serve --bg --https=8443 8787
```
**[PI]**
```text
tailscale serve status
```
HTTPS certificates must be switched on once for your tailnet in the Tailscale admin console. **Never use `tailscale funnel`**: that would put the page on the public internet.

**CHECK:** on your phone, with Tailscale on, open the address `tailscale serve status` printed. After about 2 minutes of data you see the status page labelled with your `SITE`. If the first minutes say "Heartbeat is silent", wait: it needs a few samples.

Finally, run the doctor:

**[PI]**
```text
sh scripts/doctor.sh --notify
```
**CHECK:** zero problems (lines marked FAIL). A clock warning in the first minutes after boot is normal, and "Weekly summary not scheduled" is only information. If the doctor reports **under-voltage**, replace the power supply or cable before trusting any readings.

## 10. Acceptance tests

Record the result of each. All must pass before you trust the Pi as the permanent probe.

1. **Heartbeat runs:** after 10 minutes, the heartbeat log and the CSV show a new row each minute, and the doctor says "Last heartbeat 0 or 1 minutes ago".
2. **Alert path:** in `site.env` set `HB_SIMULATE_DOWN=1`. A Healthchecks DOWN email arrives in 4 to 5 minutes. Set it back to `0`. A "back online" outage report arrives on the Pi's ntfy topic (make sure your phone is subscribed to it).
3. **Check engine down:** `docker stop homenet-gatus`. A DOWN email arrives within about a minute. Then `docker start homenet-gatus`.
4. **Power pull** (the main reason for a Pi): unplug the Pi, wait 10 seconds, plug it back in and touch nothing. Within about 5 minutes it should be pinging again, `docker ps` shows Gatus Up, cron is running, the status page loads and Healthchecks is Up. Record how long it took.
5. **Comparison after 48 hours** (only if you are commissioning beside another probe): open both status pages on the 24 h and 7 d range.
   - Availability should match within about 0.1 percentage points, and a real outage should appear on both.
   - **Jitter and loss on the wired Pi should be equal or lower.** The gap shows how much Wi-Fi was affecting the other probe's readings.
   - `Data coverage` should be 99% or better on the Pi, with no under-voltage warning.

Reference run on a Pi 3 (December 2026): tests 1 to 4 passed. The alert path raised a DOWN email about 4 minutes after the last ping, and the Pi recovered unattended after the power pull, with the doctor reporting no problems. Test 5 is in progress.

## 11. After commissioning, and care and feeding

### Retire the old probe (if you commissioned beside one)
Once section 10 passes:
1. In Healthchecks, **pause** the old probe's check (do not delete it, so its history stays).
2. Stop its heartbeat, status page and Gatus (on a Mac: `launchctl bootout gui/$(id -u)/com.homenet-sentinel.heartbeat`, the same for `com.homenet-sentinel.dashboard` and `com.homenet-sentinel.digest`, then `docker compose --env-file ~/.config/homenet-sentinel/site.env down` in the kit folder).
3. Remove its page from Tailscale: `tailscale serve --https=8443 off`.
4. Keep its CSVs (`~/.local/state/homenet-sentinel/`). They use the same columns as the Pi's, so you can copy them to the Pi to keep one long history.

Changing the Pi's `SITE` later changes its Healthchecks slug, so you would need a new check and a rerun of `sh scripts/install.sh`. The installer keeps an existing pinned `HC_SLUG`; delete that line from `site.env` if you rename on purpose.

### Care and feeding [PI]
- Doctor, any time: `sh scripts/doctor.sh`. It is the first step for anything odd.
- Readings: `~/.local/state/homenet-sentinel/metrics-YYYY-MM.csv`. Log: `~/.local/state/homenet-sentinel/logs/heartbeat.log`.
- Monthly updates: `sudo apt update && sudo apt full-upgrade`. Gatus: `cd ~/homenet-sentinel && docker compose --env-file ~/.config/homenet-sentinel/site.env pull && docker compose --env-file ~/.config/homenet-sentinel/site.env up -d`.
- **New kit version:** `cd ~/homenet-sentinel && git pull`, then `sh scripts/install.sh` (press Enter at the API-key prompt) and `sh dashboard/install-dashboard-linux.sh`.
- SD cards wear out. Keep a spare, or move to a USB SSD later.
- The Pi 3 has 1 GB of memory; Gatus (limited to 128 MB) and the status page use well under half of it.
- Back up `~/.config/homenet-sentinel/site.env` somewhere private, such as a password-manager note. It holds the ntfy topic and the ping key, and it is deliberately not in git.

## 12. Troubleshooting

| Symptom | Likely cause | Do |
|---|---|---|
| `ssh` cannot find `<hostname>.local` | mDNS blocked, or the Pi has not finished booting | Wait 3 minutes; use the IP address from the router's device list |
| A command fails with "not found" or an odd error right after pasting | You are on the wrong machine | Read the prompt |
| `docker: permission denied` | The docker group has not applied yet | `exit`, then log in again |
| Gatus ICMP checks red | The container cannot send pings | Check `docker logs homenet-gatus --tail 30`, and open an issue with the output (remove any addresses you do not want public) |
| `port 8080 is in use` | Another program | Set `GATUS_PORT=8081` in `site.env` and rerun the installer |
| Healthchecks check stays "New", or the log shows `hc=fail` | Wrong ping key, or the check's slug differs | The slug must be exactly `SITE`-hostname (section 3). The heartbeat log shows what it last tried |
| Healthchecks API key lost | It is only shown once | Press Enter to skip it and create the check by hand (8b). Do not revoke the Ping key |
| `tailscale serve` says permission denied | Operator not set | `sudo tailscale set --operator=$USER` |
| Page works on the Pi but not from the phone | Phone not on Tailscale, or serve not set | `tailscale serve status` on the Pi |
| Doctor: under-voltage | Weak supply or cable | Use a 5 V 2.5 A supply and a good cable |
| Doctor: storage read-only | Worn or corrupted SD card | Replace the card |
| Status page says "Heartbeat is silent" | The heartbeat is not running | See the next row |
| **Heartbeat not scheduled** (doctor FAIL; `crontab -l` shows no heartbeat line) | Older kits: on an empty crontab, `grep -v` returned 1 under `set -e`, so the installer saved an empty crontab while reporting success. Fixed: the installer now verifies the entry and stops with an error if it is missing | Update the kit (`git pull`), rerun `sh scripts/install.sh` and `sh dashboard/install-dashboard-linux.sh`, and confirm `crontab -l` shows the line |

**If the heartbeat still is not scheduled after updating**, check that cron itself works with this harmless test, which only writes the date to a file in `/tmp`. Run the lines one at a time:

**[PI]**
```text
echo '* * * * * date >> /tmp/crontest.txt' | crontab -; echo "exit=$?"
```
**[PI]**
```text
crontab -l
```
**[PI]**
```text
crontab -r
```
`crontab -r` removes the test line; then rerun `sh scripts/install.sh`.

## 13. Not yet proven

- Gatus and the heartbeat together over weeks on the Pi 3's 100 Mbit Ethernet and 1 GB of memory.
- Whether a wired Pi's numbers match a second probe's at the same property (test 5).
- Behaviour after a real power cut, as opposed to a pulled plug.
- Raspberry Pi OS other than Debian 13 "trixie", and Pi models other than the Pi 3.

## 14. Setting up more Pis (checklist)

Use sections 2 to 11 unchanged, with these differences:

1. **Fill in the section 3 table first.** Pick a unique hostname, `SITE` and check name, and use them everywhere this guide says `hns-probe`, `home-pi` and `home-pi-hns-probe`.
2. **Find the network values on site.** Once the Pi is on the property's network, `sh scripts/detect-network.sh` shows the gateway (`HUB_IP`) and whether a second device answers at hop 2 (double NAT: that is `UPSTREAM_HUB_IP`). With no second device, leave `UPSTREAM_HUB_IP` empty.
3. **Create its own Healthchecks check (8b)** and subscribe to its own ntfy topic. Use the same Ping key.
4. **Join the same Tailscale tailnet** with the property's hostname, so all your status pages are reachable from one phone.
5. **Run acceptance tests 1 to 4** at that property.
6. **Rentals and shared buildings:** keep the Pi discreet, with a neutral hostname and no page on the LAN (the status page is loopback-only already), and get the owner's or building's okay for the network it joins. Never log in to or change the property's router; the kit only pings and makes DNS and HTTPS requests, and it collects no guest-device data.
7. If the property already has another probe (for example a Windows PC), keep its Healthchecks check until the Pi has run for a few days.

If something did not match this guide, please open an issue: that is how the guide gets fixed.

## 15. Pre-staging a Pi before it goes to a property (proposed, not yet tried)

Goal: do as much as possible beforehand, so the visit to the property is just "plug in power and Ethernet". The key idea is that **Tailscale lets you finish the setup remotely** once the Pi is online at the property.

| Step | Before the visit? | Where |
|---|---|---|
| Flash the SD card (section 4) with the property's hostname | Yes | Your computer |
| First boot, updates, base packages (section 5), Docker (section 6) | Yes: plug the Pi into your own network for an hour | Pi |
| Get the kit (section 7) | Yes | Pi |
| Create the property's Healthchecks check (8b) | Yes: the name only depends on `SITE` and the hostname | Healthchecks |
| Join Tailscale with the property's hostname (the Tailscale part of section 9) | Yes: this is what makes remote finishing possible | Pi |
| Network values (`HUB_IP`, `UPSTREAM_HUB_IP`, double NAT or not) | **No, only on site.** Ask someone there for the router and where the ISP box is, or read them from the Pi once it is plugged in | |
| `detect-network.sh`, `site.env`, `install.sh`, status page, doctor (sections 8 and 9) | **No.** Running the installer on your own network would report under the wrong network and leave false gaps in the property's history | Pi |
| Acceptance tests 1 to 4 | After setup, on site or remotely (test 4, the power pull, needs someone there) | |

**On site**, the person only plugs the Ethernet cable into the property's router and connects the power. If there is no spare port or cable near the router, decide that before you go: a Pi can use Wi-Fi (set it in the Imager settings), but Wi-Fi readings are less clean, so use a cable if at all possible.

**Then, from your computer over Tailscale** (the Pi appears on your tailnet under its hostname):

```text
ssh you@hns-probe
```

and carry on with section 8 (network detection, `site.env`, `install.sh`), section 9 (status page) and the doctor.
