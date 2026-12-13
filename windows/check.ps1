# HomeNet Sentinel - Windows PREFLIGHT (read-only). Run in PowerShell:  .\check.ps1
# Changes nothing. Network use is limited to: ping the gateway (10x), ping 1.1.1.1 (4x), tracert max 3 hops.
# Prints no secrets. Untested on a real Windows PC at the time of writing: if a section errors, report which one.
$ErrorActionPreference = 'Continue'
function Section($t) { Write-Host "`n== $t" -ForegroundColor Cyan }

Section 'Docker'
try { docker version --format 'client {{.Client.Version}}  server {{.Server.Version}}' } catch { Write-Host 'Docker not found or not running. Install/start Docker Desktop (WSL2 backend).' -ForegroundColor Yellow }
try { docker compose version } catch { Write-Host 'docker compose missing' -ForegroundColor Yellow }

Section 'Default route and active adapters'
$routes = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object { $_.RouteMetric + $_.InterfaceMetric }
if ($routes) {
  $r = $routes[0]
  $gw = $r.NextHop
  $ad = Get-NetAdapter -InterfaceIndex $r.ifIndex -ErrorAction SilentlyContinue
  Write-Host "Default gateway : $gw"
  Write-Host "Adapter         : $($ad.Name) ($($ad.InterfaceDescription)) media=$($ad.PhysicalMediaType)"
  if ($ad.PhysicalMediaType -match '802.11|Native 802.11' -or $ad.Name -match 'Wi-?Fi|Wireless') { Write-Host 'Link type       : Wi-Fi (Wi-Fi blips will look like outages; wired Pi later fixes this)' -ForegroundColor Yellow } else { Write-Host 'Link type       : wired (or unknown)' }
  Write-Host "Put this in site.env as HUB_IP=$gw  (if it is your own router behind the ISP's hub, you have double NAT: also set UPSTREAM_HUB_IP, see README)"
} else { Write-Host 'No default route found.' -ForegroundColor Yellow; $gw = $null }

Section 'Path (max 3 hops, no name lookups)'
tracert -h 3 -d -w 1000 1.1.1.1

if ($gw) {
  Section "Ping gateway $gw x10"
  ping.exe -n 10 $gw | Select-Object -Last 4
  Section 'Does a common ISP-hub default address (192.168.2.1) answer too? x4'
  ping.exe -n 4 192.168.2.1 | Select-Object -Last 4
}
Section 'Ping 1.1.1.1 x4'
ping.exe -n 4 1.1.1.1 | Select-Object -Last 4

Section 'Port 8080 free? (Gatus dashboard)'
$l = Get-NetTCPConnection -LocalPort 8080 -State Listen -ErrorAction SilentlyContinue
if ($l) { Write-Host 'Port 8080 is IN USE. Set GATUS_PORT=<free port> in site.env.' -ForegroundColor Yellow } else { Write-Host 'free' }

Section 'Will it survive sleep, reboot and power cuts?'
# powercfg index 0x00000000 = never
$q = powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE 2>$null | Out-String
# Locale-independent: the output ends with the AC then DC setting as 0x........ values (labels may be in any language)
$hex = @([regex]::Matches($q, '0x[0-9a-fA-F]{8}') | ForEach-Object { $_.Value })
if ($hex.Count -ge 2) {
  $v = [Convert]::ToInt64($hex[$hex.Count - 2].Substring(2), 16)
  if ($v -eq 0) { Write-Host 'Sleep on AC power: never (good)' -ForegroundColor Green } else { Write-Host "Sleep on AC power: after $([int]($v/60)) min  -> the heartbeat stops and it will look like an outage. Fix: powercfg /change standby-timeout-ac 0" -ForegroundColor Yellow }
} else { Write-Host 'Could not read the sleep timeout; check Settings > System > Power.' }
$h = powercfg /a 2>$null | Out-String
if ($h -match 'Hibernate') { Write-Host 'Hibernate may be available; consider: powercfg /hibernate off (run as admin)' }
try {
  $al = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction Stop).AutoAdminLogon
  if ($al -eq '1') { Write-Host 'Auto sign-in: ON (good: Docker Desktop can start after a reboot)' -ForegroundColor Green } else { Write-Host 'Auto sign-in: OFF -> after a power cut/Windows update the PC waits at the sign-in screen and NOTHING runs until someone signs in.' -ForegroundColor Yellow }
} catch { Write-Host 'Could not read auto sign-in setting.' }
try { $bl = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction Stop; Write-Host "BitLocker on $($env:SystemDrive): $($bl.ProtectionStatus) (with a TPM it normally unlocks silently at boot; a PIN or a firmware/hardware change would stop at a prompt)" } catch { Write-Host 'BitLocker: not readable without admin (skip if unsure)' }
Write-Host "`nAlso check by hand: Docker Desktop > Settings > General > 'Start Docker Desktop when you sign in to your computer' = ON;"
Write-Host "Wi-Fi adapter > Properties > Power Management: untick 'Allow the computer to turn off this device to save power'."
Write-Host "`nDone. Nothing was changed." -ForegroundColor Green
