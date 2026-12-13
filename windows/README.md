# HomeNet Sentinel - Windows PC variant

Gatus plus the **unchanged** `scripts/heartbeat.sh`, both in Docker Desktop, on a Windows PC that stays on and joined to Wi-Fi.
Later you can move to a wired Pi with the normal kit (`scripts/install.sh`); see "Moving to a Pi" below.

Tested: the two containers, the heartbeat wrapper (CRLF files, hostname/slug, Gatus-down `/fail`, `site.env` edits picked up within a minute, simulate-down) were exercised on a Mac with OrbStack using dummy keys and `HB_DRY_RUN=1`.
**Not tested on a real Windows PC**: Docker Desktop itself, ICMP from containers through Docker Desktop's NAT, `check.ps1`. Do the checks in step 1 and step 4 before trusting it.

## What it watches and what alerts
Same as the macOS/Pi kit (`../config/config.yaml`): 4 alerting endpoints (gateway ping, 1.1.1.1 ping, HTTPS to Google, hub DNS) via ntfy; heartbeat to Healthchecks once a minute.
- Heartbeat stops arriving (PC off or asleep, internet down) -> Healthchecks DOWN email after about 4 min.
- Gatus stops answering -> `/fail` ping -> immediate Healthchecks DOWN email.
- After an outage ends, the heartbeat sends one ntfy "outage report" and writes `data\metrics-YYYY-MM.csv` (open in Excel).

## Setup (about 20 minutes)

### 0. Windows settings (do these first; they decide whether monitoring survives)
- **Never sleep on power:** admin PowerShell: `powercfg /change standby-timeout-ac 0` (and `powercfg /hibernate off`).
- **Docker Desktop:** Settings > General > "Start Docker Desktop when you sign in" ON. Use the WSL2 backend.
- **Auto sign-in** (so a reboot after a power cut or Windows update returns to a signed-in desktop): your call, it lowers local security. Without it, the PC sits at the sign-in screen and nothing runs. Healthchecks will tell you, but it cannot fix it.
- Wi-Fi adapter > Power Management: untick "Allow the computer to turn off this device".
- Windows Update active hours: set so restarts happen when someone is home.

### 1. Preflight (read-only)
```powershell
cd path\to\homenet-sentinel\windows
powershell -ExecutionPolicy Bypass -File .\check.ps1
```
It finds the default gateway and warns about Wi-Fi, sleep and auto sign-in.
- **Gateway is the ISP's hub itself** -> `HUB_IP=<that address>`; leave `UPSTREAM_HUB_IP` empty.
- **Gateway is your own router behind the ISP's hub** -> double NAT. Set `HUB_IP` to that gateway and `UPSTREAM_HUB_IP` to the ISP hub's address (the preflight also pings 192.168.2.1, a common ISP-hub default, to help you find it). The config pings it as `upstream-hub-ping` (dashboard only, no alert); if you leave it empty it falls back to `HUB_IP`.
- Do not scan the network or log in to the router or hub. This kit only pings and does DNS/HTTPS.

### 2. Configure
```powershell
copy site.env.example site.env
notepad site.env
```
Set `SITE`, `HOST_LABEL`, `HUB_IP` (from step 1), `NTFY_TOPIC` (use the generator line in the file, then subscribe to it in the ntfy phone app) and `HC_PING_KEY` (Healthchecks > Project Settings > Ping key; **you type it, nobody pastes it into chat**). `site.env` is a secret: do not email, sync or share it.

### 3. Start
```powershell
docker compose --env-file site.env up -d --build
```
Open http://127.0.0.1:8080 (or your `GATUS_PORT`). All 10 endpoints should go green within about 3 minutes.

### 4. Healthchecks check (once)
Create the check with your own API key (typed at a hidden prompt, used once, not saved):
```powershell
docker compose --env-file site.env run --rm -it hc-setup
```
It creates `<SITE>-<HOST_LABEL>` (period 1 min, grace 3 min, all integrations). Or create it by hand with that slug. Within two minutes it should show **Up**.
Add the **ntfy** integration to the check in Healthchecks if you want DOWN as a phone push (otherwise it is email only).
Then confirm ICMP works from the containers: the `gateway-ping` and `wan-ping-1.1.1.1` endpoints must be green. If they are red while the PC itself can ping, Docker Desktop is blocking ICMP: stop here and investigate (`docker compose --env-file site.env logs gatus`) before relying on it.

### 5. Tests (same as the macOS/Pi kit)
1. **Simulated down:** set `HB_SIMULATE_DOWN=1` in `site.env` (applies within a minute, no restart). Healthchecks emails DOWN in about 4-5 min. Set it back to `0`: an ntfy "outage report" arrives.
2. **Gatus down:** `docker compose --env-file site.env stop gatus` -> immediate DOWN email ("received a failure signal"). `docker compose --env-file site.env start gatus` -> recovers in about a minute.
3. **Gatus ntfy:** temporarily add an `icmp://192.0.2.1` endpoint with an ntfy alert to `..\config\config.yaml`, wait about 2 minutes for the phone message, then remove it.
4. **Reboot test:** restart the PC. Without touching it, check that Docker Desktop and both containers come back (this is what auto sign-in decides).
5. The "unplug the fibre" test is the owner's call, not part of the routine.

## Known limits (read these)
- **PC off, asleep or at the sign-in screen = silence = Healthchecks DOWN.** By design that is the alarm, but a dead PC and a dead line look the same until the next outage report.
- **Wi-Fi:** a Wi-Fi blip looks like an outage. A wired Pi removes this.
- **Reboot detection is approximate:** the container sees Docker's VM boot time, not Windows'. "Host was off" notes may be missing.
- **Docker Desktop must be running.** It starts at sign-in, not at boot. Check Docker's current licence terms for your use.
- **Double NAT may be unknown.** Without `UPSTREAM_HUB_IP`, the outage report says "ISP line / upstream" whenever the gateway (HUB_IP) answers. If HUB_IP is your own router behind the ISP's hub, that wording can wrongly blame the ISP. Set `UPSTREAM_HUB_IP` to enable the three-way classifier (inside the house / ISP hub / the line beyond).
- `data\` and `site.env` live next to the compose file. Keep this folder out of OneDrive/backup sync (it holds the ping key).

## Reading the results
- `data\metrics-YYYY-MM.csv`: one row per minute: `ts,gw_loss,gw_ms,wan_loss,wan_ms,monitor,hc`. `ts` is Unix time.
- `data\logs\heartbeat.log`: state changes and outage start/end. `docker compose --env-file site.env logs heartbeat` shows the same live.
- Gatus history is stored in SQLite in a Docker volume, so it survives restarts.

## Moving to a Pi later
1. Run the normal kit on the Pi (`sh scripts/install.sh`; it uses cron on Linux). It creates its own check `<SITE>-<pi hostname>` and pins the slug in `site.env`.
2. Run both for a few days, comparing the two CSVs.
3. Then stop the PC: `docker compose --env-file site.env down` **and pause or delete the PC's Healthchecks check**, or it will alert forever.
