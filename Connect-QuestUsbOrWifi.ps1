<#
.SYNOPSIS
  Get the Quest headset on adb: look for it over Wi-Fi and watch for it on USB at the same time;
  once it is on USB, connect it over Wi-Fi too.

.DESCRIPTION
  Set-QuestProximitySensor.ps1 runs this before it changes the sensor. It can also be run by itself.

  1. Already on Wi-Fi adb: done. Already on USB: step 4.
  2. Neither: says so, asks for a USB cable meanwhile, and tries Wi-Fi (last address, adbHost, mDNS).
  3. Still nothing: Find-QuestWifiNetwork.ps1 -StopOnUsb -SkipOutOfRange once (this PC through its
     saved Wi-Fi networks that a fresh scan sees; -NoNetworkCycle skips it), then keeps trying for up
     to -WaitSec (counted from the end of the cycle), restarting the adb server every few seconds.
     USB is checked all along.
  4. Headset on USB: reads its Wi-Fi address and wireless debugging port there and connects to it
     (Connect-QuestWifiFromUsb), then says that the cable can be unplugged. If this PC is on another
     network and step 3 was allowed to switch networks, it moves to the headset's network first when
     that one is saved here. A headset that was on USB from the start never moves the PC.
     If Wi-Fi does not work out, the reason is shown and the headset is used over USB.

  USB is watched from this same process, between the Wi-Fi steps, not from a second one: adb calls
  during another process's adb server restart can leave the server stuck. So a cable plugged in
  during a step (a network switch, a connect attempt) is noticed when that step ends, a few seconds later.

  Exit codes: 0 on adb (Wi-Fi, or USB only), 1 not found, 2 no adb.
  Log: %TEMP%\loopsegments-quest-lantab.log. This run's output: %TEMP%\quest-connect-last.txt (the control
  page shows it).

.EXAMPLE
  .\Connect-QuestUsbOrWifi.ps1
#>
[CmdletBinding()]
param(
    # Headset not found: keep trying for this many seconds. 0 = no retries.
    [int] $WaitSec = 120,
    # Stay on this PC's current Wi-Fi network.
    [switch] $NoNetworkCycle,
    [string] $AdbExe = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# SSIDs come back as UTF-8 (see Find-QuestWifiNetwork.ps1).
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

. (Join-Path $PSScriptRoot 'QuestTools.ps1')
Initialize-QuestToolsFromSettings -AdbExe $AdbExe

# try only for the transcript's end: `exit` runs the finally too.
try { [void](Start-Transcript -LiteralPath $script:QuestConnectOutputPath -Force -UseMinimalHeader) } catch {}
try {
# This script restarts the adb server itself.
$script:AdbRediscoverSec = 0

$script:Adb = Find-QuestAdbExe
if (-not $script:Adb) { exit 2 }

$script:UsbHintShown = $false
$script:UnauthorizedUntil = [DateTime]::MinValue

# 'wifi', 'usb' or ''. A USB device still waiting for permission gets one hint.
function Get-HeadsetLink {
    $t = Get-QuestAdbTransports
    if ($t.TimedOut -and (Repair-QuestAdbStuckServer)) { $t = Get-QuestAdbTransports }
    $script:Transports = $t
    if ($t.Wifi.Count) { return 'wifi' }
    if ($t.Usb.Count) { return 'usb' }
    if ($t.Unauthorized.Count -and -not $script:UsbHintShown) {
        $script:UsbHintShown = $true
        $script:UnauthorizedUntil = [DateTime]::UtcNow.AddSeconds(30)
        Write-Host '  A USB device is waiting for permission: if it is the Quest, put it on and accept "Allow USB debugging".' -ForegroundColor Yellow
    }
    return ''
}

function Invoke-WifiCycle {
    param([string[]] $Extra)
    $a = @('-NoWait', '-AdbExe', $script:Adb, '-Port', "$script:QtPort") + $Extra
    if ($script:QtHost) { $a += @('-QuestHost', $script:QtHost) }
    # Straight to this window (no capture): a cycle can take minutes, so show it as it goes.
    & (Get-Process -Id $PID).Path -NoProfile -NoLogo -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Find-QuestWifiNetwork.ps1') @a | Out-Host
}

# The SSID the headset is on, read over USB; '' = not on Wi-Fi or not readable.
function Get-HeadsetSsid {
    param([string] $DeviceSerial)
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', 'cmd', 'wifi', 'status')
    if (([string]$r.Out) -match '(?m)^Wifi is connected to "(.+)"\s*$') { return $Matches[1] }
    return ''
}

# On adb now: finish (Wi-Fi from USB when needed), say how it is connected, exit 0.
function Complete-Headset {
    param([string] $Link, [switch] $AllowSwitch)
    if ($Link -eq 'usb') {
        $usb = $script:Transports.Usb[0]
        Write-Host 'Quest detected on USB: connecting it over Wi-Fi too...' -ForegroundColor Cyan
        # A few tries: its Wi-Fi, or this PC's after a network cycle, may just be coming back.
        $until = [DateTime]::UtcNow.AddSeconds(15)
        while ($true) {
            if (Connect-QuestWifiFromUsb -UsbSerial $usb) { break }
            if ((Get-HeadsetLink) -eq 'wifi' -or [DateTime]::UtcNow -ge $until) { break }
            Start-Sleep -Seconds 2
        }
        $Link = Get-HeadsetLink
        if ($Link -eq 'usb' -and $AllowSwitch) {
            $ssid = Get-HeadsetSsid -DeviceSerial $usb
            # Same network already: moving the PC would not help.
            $pcSsid = if (((& netsh wlan show interfaces) -join "`n") -match '(?m)^\s+SSID\s+:\s*(.+?)\s*$') { $Matches[1] } else { '' }
            if ($ssid -and $ssid -cne $pcSsid) {
                Write-Host "  The Quest is on Wi-Fi '$ssid': trying this PC there..." -ForegroundColor Cyan
                Invoke-WifiCycle -Extra @('-SkipCurrent', '-Profiles', $ssid)
                $Link = Get-HeadsetLink
            }
        }
        # An adb server restart drops USB for a moment.
        for ($i = 0; $i -lt 5 -and -not $Link; $i++) { Start-Sleep -Seconds 1; $Link = Get-HeadsetLink }
        if (-not $Link) { return }
    }
    if ($Link -eq 'wifi') {
        $at = $script:Transports.Wifi[0]
        if ($script:Transports.Usb.Count -and (Test-QuestAsleep -DeviceSerial $at)) {
            Write-Host "The Quest is now also connected over Wi-Fi ($at), but it is asleep: put it on before you unplug the USB cable." -ForegroundColor Yellow
        } elseif ($script:Transports.Usb.Count) { Write-Host "The Quest is now also connected over Wi-Fi ($at): you can unplug the USB cable." -ForegroundColor Green }
        else { Write-Host "Quest connected over Wi-Fi ($at)." -ForegroundColor Green }
    } else {
        Write-Host 'The Quest is not connected over Wi-Fi (reason above): using USB, leave the cable plugged in.' -ForegroundColor Yellow
    }
    exit 0
}

# 1. Already there.
$link = Get-HeadsetLink
if ($link) { Complete-Headset -Link $link }

# 2. Wi-Fi on this network.
Write-Host 'Quest not detected on USB: trying to reach it over Wi-Fi...' -ForegroundColor Cyan
Write-Host '  Meanwhile, connect the Quest to this PC with a USB data cable (and put it on, so it is awake).' -ForegroundColor Yellow
[void](Connect-Quest)
$link = Get-HeadsetLink
if ($link) { Complete-Headset -Link $link -AllowSwitch:(-not $NoNetworkCycle) }

# 3. This PC's other networks, then retries.
if (-not $NoNetworkCycle) {
    # Only networks in range: the others cost ~9 s each. (The Quest's own network, read over USB, is
    # tried even when the scan misses it.)
    Invoke-WifiCycle -Extra @('-StopOnUsb', '-SkipOutOfRange')
    $link = Get-HeadsetLink
    if ($link) { Complete-Headset -Link $link -AllowSwitch }
}
$deadline = [DateTime]::UtcNow.AddSeconds([Math]::Max(0, $WaitSec))
if ($WaitSec -gt 0) {
    Write-Host "  Still looking, over Wi-Fi and USB, for up to $WaitSec s (Ctrl+C to stop)..." -ForegroundColor Yellow
}
while ([DateTime]::UtcNow -lt $deadline) {
    # When the headset's Wi-Fi comes back, wireless debugging gets a new port, and a running adb
    # server can go on missing it over mDNS: a fresh one lists it in seconds. Not while a USB
    # permission prompt may be open: a restart would ask again.
    if ([DateTime]::UtcNow -ge $script:UnauthorizedUntil) {
        $how = Reset-QuestAdbServer -AdbExe $script:Adb -Log { param($m) Write-QuestLog "adb: $m" }
        if ($how -eq 'killed') { Write-Host '  adb: the adb server was stuck - killed it and started a fresh one.' -ForegroundColor Yellow }
    }
    for ($i = 0; $i -lt 5; $i++) {
        Start-Sleep -Seconds 1
        $link = Get-HeadsetLink
        if ($link) { Complete-Headset -Link $link -AllowSwitch:(-not $NoNetworkCycle) }
    }
    [void](Connect-Quest)
    $link = Get-HeadsetLink
    if ($link) { Complete-Headset -Link $link -AllowSwitch:(-not $NoNetworkCycle) }
}
Write-Host '  The Quest was not found over Wi-Fi or USB.' -ForegroundColor Red
exit 1
} finally { try { [void](Stop-Transcript) } catch {} }
