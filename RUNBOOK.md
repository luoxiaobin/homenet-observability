# When something looks wrong

Start at the dashboard: the top card says what is happening in one sentence; the tips say what to do.

| You see | Meaning | Do this |
|---|---|---|
| Healthchecks email "DOWN", no ntfy alert | Nothing arrived for ~4 min: the probe computer is off or asleep, or the line is down | Check the probe computer is on and logged in (FileVault, if on, waits at the unlock screen after a power cut). If it is up, look at the router and ISP hub lights |
| Healthchecks "received a failure signal" | Probe computer and line are fine but Gatus is not answering | `docker ps` should list homenet-gatus; `docker start homenet-gatus` |
| ntfy "outage report", cause **inside the house** | Your router stopped answering | Power and cables at the router; reboot it |
| ... cause **ISP hub did not answer** | Router fine, ISP hub silent | Power, lights and the cable between the ISP hub and the router; reboot the ISP hub |
| ... cause **beyond the ISP hub** | Both boxes answered, internet did not | Line or ISP network. Note the time and use the dashboard's Service report when you call your provider |
| Dashboard: "Heartbeat is silent" | No samples for 5 min | `launchctl print gui/$(id -u)/com.homenet-sentinel.heartbeat`; log: `~/Library/Logs/homenet-sentinel/heartbeat.log` |
| Dashboard unreachable from the phone | Dashboard process, Tailscale, or the phone's Tailscale is off | On a Mac: `launchctl kickstart -k gui/$(id -u)/com.homenet-sentinel.dashboard`; on a Pi/Linux: `systemctl --user restart homenet-sentinel-dashboard`; check Tailscale is connected on both |

**First step for anything odd: `sh scripts/doctor.sh`.** It checks settings, network, Gatus, heartbeat, status page and the probe computer itself (Mac power settings; on a Pi, power supply, clock and storage), and says what to do.

## Things you can edit
- Notes on the dashboard: `~/.local/state/homenet-sentinel/annotations.json` (`from`, `to`, `note`, local time). Alert-path glitches inside a noted window are not counted.
- Friendly names: `DASH_GW_NAME`, `DASH_ISP_NAME`, `UPSTREAM_HUB_IP` in `~/.config/homenet-sentinel/site.env` (not secret), then `sh dashboard/install-dashboard.sh`.
- Weekly digest: Sundays 18:00 to ntfy. Test without sending: `HB_DRY_RUN=1 sh scripts/weekly-digest.sh`. Remove: `launchctl bootout gui/$(id -u)/com.homenet-sentinel.digest`.

## Known risks
- FileVault on + auto-restart on: after a power cut monitoring stays off until someone logs in. A small UPS or turning FileVault off removes it.
- The probe computer is the only probe for this site. Healthchecks (silence = DOWN) is the independent alarm for the probe computer itself.
