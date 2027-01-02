# quest_tools: finding adb and the headset on it. Dot-sourced by QuestTools.ps1.
# Reads the settings Initialize-QuestTools sets: $script:QtAdbExe, $script:QtSerial, $script:QtHost,
# $script:QtPort, $script:AdbRediscoverSec. Needs $script:Adb (the adb.exe path, normally
# $script:Adb = Find-QuestAdbExe) before any Invoke-Adb call.

function Find-QuestAdbExe {
    if (-not [string]::IsNullOrWhiteSpace($script:QtAdbExe)) {
        if (Test-Path -LiteralPath $script:QtAdbExe) { return $script:QtAdbExe }
        Write-QuestLog "questAdbExe not found: $script:QtAdbExe"
    }
    $cmd = Get-Command -Name adb.exe -ErrorAction SilentlyContinue
    if ($null -ne $cmd) { return [string]$cmd.Source }
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe')
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\adb.exe')
        (Join-Path $env:ProgramFiles 'Meta Quest Developer Hub\resources\bin\adb.exe')
        "$env:SystemDrive\platform-tools\adb.exe"
    )
    $wingetPkgs = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Path -LiteralPath $wingetPkgs) {
        $candidates += @(Get-ChildItem -LiteralPath $wingetPkgs -Directory -Filter 'Google.PlatformTools*' -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName 'platform-tools\adb.exe' })
    }
    foreach ($p in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($p) -and (Test-Path -LiteralPath $p)) { return $p }
    }
    return $null
}

function Invoke-Adb {
    param([string[]] $Arguments, [int] $TimeoutSec = 10)
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $script:Adb
    foreach ($a in $Arguments) { [void]$psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { $p.Kill($true) } catch {}
        return [pscustomobject]@{ Code = -1; Out = ''; Err = 'timeout' }
    }
    return [pscustomobject]@{ Code = $p.ExitCode; Out = $outTask.Result; Err = $errTask.Result }
}

# Last ip:port the headset was on adb at (%TEMP%\loopsegments-quest-last-adb.txt, shared by Open on
# Quest, keep-awake and the history helper). Wireless debugging keeps its port until it is switched
# off or the headset reboots, so a direct `adb connect` to it gets the headset back at once, while
# mDNS can take minutes to list it again (seen: 17 s, then nothing in 240 s, after an adb server
# restart; the direct connect took 134 ms).
$script:LastAdbPath = Join-Path $env:TEMP 'loopsegments-quest-last-adb.txt'
$script:LastAdbSaved = ''

function Save-QuestLastAddress {
    param([string] $Address)
    try { Set-Content -LiteralPath $script:LastAdbPath -Value $Address -Encoding ascii -NoNewline; $script:LastAdbSaved = $Address } catch {}
}

function Get-OnlineQuestSerial {
    $s = Find-OnlineQuestSerial
    if ($s -and $s -match '^\d{1,3}(\.\d{1,3}){3}:\d+$' -and $s -ne $script:LastAdbSaved) {
        Save-QuestLastAddress -Address $s
    }
    return $s
}

# Direct `adb connect` to the last known address (short timeout: on another network it just fails).
function Connect-QuestLastAddress {
    if (-not (Test-Path -LiteralPath $script:LastAdbPath)) { return $null }
    $target = ''
    try { $target = (Get-Content -LiteralPath $script:LastAdbPath -Raw).Trim() } catch {}
    if ($target -notmatch '^\d{1,3}(\.\d{1,3}){3}:\d+$') { return $null }
    $r = Invoke-Adb -Arguments @('connect', $target) -TimeoutSec 3
    if (([string]$r.Out) -notmatch '(?i)\bconnected to\b') { return $null }
    $s = Get-OnlineQuestSerial
    if ($s) { Write-QuestLog "Connected to the last known address $target" }
    return $s
}

# An `adb devices -l` line of a Quest that is online (state `device`).
function Test-QuestDeviceLine {
    param([string] $Line)
    return ($Line -match '^\S+\s+device\b' -and $Line -match '\bmodel:Quest|\bproduct:(hollywood|eureka|seacliff|panther|monterey)')
}

# An adb serial that is a Wi-Fi connection (ip:port or the mDNS name), not USB.
$script:AdbWifiSerialPattern = '^\d{1,3}(\.\d{1,3}){3}:\d+$|_adb-tls-connect'

# Online Quest transports in `adb devices -l`, split into Wi-Fi (ip:port, or mDNS
# `adb-<serial>-xxxx._adb-tls-connect._tcp`) and USB. Not Get-OnlineQuestSerial: that returns the
# first Quest entry, and with the headset also on USB that can be the USB one, which hid its Wi-Fi
# entry (and stopped Connect-Quest before mDNS). Unauthorized: USB devices waiting for "Allow USB
# debugging" (adb does not say which model).
function Get-QuestAdbTransports {
    $r = Invoke-Adb -Arguments @('devices', '-l')
    $wifiList = @(); $usbList = @(); $unauth = @()
    foreach ($l in @($r.Out -split "`r?`n")) {
        if ($l -notmatch '^(\S+)\s+(device|unauthorized)\b') { continue }
        $s = $Matches[1]; $state = $Matches[2]
        $isWifi = $s -match $script:AdbWifiSerialPattern
        if ($state -eq 'unauthorized') { if (-not $isWifi) { $unauth += $s }; continue }
        if (-not (Test-QuestDeviceLine -Line $l) -and -not ($script:QtHost -and $s -like "$($script:QtHost):*")) { continue }
        if ($isWifi) { $wifiList += $s } else { $usbList += $s }
    }
    # A healthy server answers `adb devices` in well under a second: a timeout means it is stuck.
    return [pscustomobject]@{ Wifi = $wifiList; Usb = $usbList; Unauthorized = $unauth; TimedOut = ($r.Code -eq -1) }
}

function Find-OnlineQuestSerial {
    $r = Invoke-Adb -Arguments @('devices', '-l')
    # A healthy server answers `adb devices` in well under a second: a timeout means it is stuck.
    $script:AdbDevicesTimedOut = ($r.Code -eq -1)
    $lines = @($r.Out -split "`r?`n" | Where-Object { $_ -match '^\S+\s+device\b' })
    if (-not [string]::IsNullOrWhiteSpace($script:QtSerial)) {
        foreach ($l in $lines) { if ($l -match ('^' + [regex]::Escape($script:QtSerial) + '\s')) { return $script:QtSerial } }
        return $null
    }
    foreach ($l in $lines) {
        if (Test-QuestDeviceLine -Line $l) { return ($l -split '\s+')[0] }
    }
    # Exactly one non-Quest-looking device that we connected to ourselves (host:port) - take it.
    if (-not [string]::IsNullOrWhiteSpace($script:QtHost)) {
        foreach ($l in $lines) {
            if ($l -match ('^' + [regex]::Escape($script:QtHost) + ':\d+\s')) { return ($l -split '\s+')[0] }
        }
    }
    return $null
}

function Connect-Quest {
    # Stuck adb server: nothing below can get through it, so reset it first.
    if ($script:AdbDevicesTimedOut -and (Repair-QuestAdbStuckServer)) {
        $s = Get-OnlineQuestSerial
        if ($s) { $script:MdnsUnseenSince = $null; return $s }
    }
    if (-not [string]::IsNullOrWhiteSpace($script:QtHost)) {
        $target = '{0}:{1}' -f $script:QtHost, $script:QtPort
        $r = Invoke-Adb -Arguments @('connect', $target) -TimeoutSec 8
        $msg = ($r.Out + $r.Err).Trim()
        if ($msg -ne $script:LastConnectMsg) {
            Write-QuestLog "adb connect $target -> $msg"
            $script:LastConnectMsg = $msg
        }
        $s = Get-OnlineQuestSerial
        if ($s) { return $s }
    }
    # Same port as last time (no reboot / wireless debugging toggle since): no mDNS needed.
    $s = Connect-QuestLastAddress
    if ($s) { $script:MdnsUnseenSince = $null; return $s }
    # Wireless debugging (TLS) advertises its random port over mDNS; works once paired.
    $s = Connect-QuestViaMdns
    if ($s) { $script:MdnsUnseenSince = $null; return $s }
    if (Invoke-QuestAdbRediscover) {
        $s = Connect-QuestViaMdns
        if ($s) { $script:MdnsUnseenSince = $null; return $s }
    }
    return $null
}

function Connect-QuestViaMdns {
    $m = Invoke-Adb -Arguments @('mdns', 'services') -TimeoutSec 8
    foreach ($l in @($m.Out -split "`r?`n")) {
        if ($l -match '_adb-tls-connect\._tcp\.?\s+(\d{1,3}(?:\.\d{1,3}){3}:\d+)') {
            $target = $Matches[1]
            [void](Invoke-Adb -Arguments @('connect', $target) -TimeoutSec 8)
            $s = Get-OnlineQuestSerial
            if ($s) { Write-QuestLog "Connected via mDNS $target"; return $s }
        }
    }
    return $null
}

# The headset's Wi-Fi was seen off less than QuestWifiSettleSec ago: joining the network and wireless debugging
# coming back take a while (seen: an address, but no traffic either way, 26 s after it was switched on), so a
# failure is shown as "still connecting"; its reason goes to the log only.
$script:UsbWifiNote = ''
$script:QuestWifiSeenOn = $false
$script:QuestWifiOffAt = $null
$script:QuestWifiSettleSec = 75

# Connected over Wi-Fi, in the session's window; ends a failure shown before.
function Show-QuestWifiConnected {
    param([string] $Address, [bool] $OnUsb, [int] $SessionPid)
    $script:UsbWifiNote = ''
    if ($SessionPid -le 0) { return }
    if (-not $OnUsb) {
        Write-QuestSessionConsole -ProcessIds $SessionPid -Message "adb: connected over Wi-Fi at $Address." -Color Green
    # Asleep: it soon leaves Wi-Fi, so without the cable it would drop off adb.
    } elseif (Test-QuestAsleep -DeviceSerial $Address) {
        Write-QuestSessionConsole -ProcessIds $SessionPid -Message "adb: connected over Wi-Fi at $Address, but the headset is asleep - put it on before you unplug the USB cable." -Color Yellow
    } else {
        Write-QuestSessionConsole -ProcessIds $SessionPid -Message "adb: connected over Wi-Fi at $Address - the USB cable can be unplugged." -Color Green
    }
}

# Already on Wi-Fi adb, not through Connect-QuestWifiFromUsb: says so once if a failure was the last word.
function Complete-QuestWifiFailure {
    param([int] $SessionPid)
    $script:QuestWifiSeenOn = $true
    if (-not $script:UsbWifiNote) { return }
    $t = Get-QuestAdbTransports
    if (-not $t.Wifi.Count) { return }
    $at = Select-QuestWifiIpPort $t.Wifi
    if (-not $at) { $at = $t.Wifi[0] }
    Write-QuestLog "adb: headset now connected over Wi-Fi at $at." -Color Green
    Show-QuestWifiConnected -Address $at -OnUsb ($t.Usb.Count -gt 0) -SessionPid $SessionPid
}

# While the headset is on USB, connect it over Wi-Fi too, so adb survives unplugging the cable even
# when mDNS does not reach this PC. The shell may not read the port property (service.adb.tls.port),
# but /proc/net/tcp6 lists it: a socket listening on all addresses, owned by uid 2000 (shell = adbd).
# Another shell process can own one too, so a port only counts once ro.serialno over it matches the
# USB headset's. Saves the address for Connect-QuestLastAddress. Called before a by-hand sensor change
# (Connect-QuestUsbOrWifi.ps1, Invoke-QuestHeadset.ps1 -Enable/-Disable/-ToggleProximity), by
# Find-QuestWifiNetwork.ps1 on each network, and on every keep-awake poll:
# nothing to do (one `adb devices`) while a Wi-Fi entry of a Quest is online. Returns ip:port or $null.
# -SessionPid: also shown in this session's console window. Every session reports for itself, also when
# something else made the connection (another session, or adb by itself): see Show-QuestWifiConnected.
# -SwitchWifiOn (keep-awake): the headset's Wi-Fi is off (the cleanup after a session switches it off) and
# it is awake: switch it on over USB; the next poll connects. Once per process, and never after its Wi-Fi was
# seen on, so that Wi-Fi switched off by hand or by gesture during a session stays off.
function Connect-QuestWifiFromUsb {
    param([string] $UsbSerial, [int] $SessionPid = 0, [switch] $SwitchWifiOn)
    if (-not $UsbSerial) { return $null }
    if ($UsbSerial -match $script:AdbWifiSerialPattern) { Complete-QuestWifiFailure -SessionPid $SessionPid; return $null }
    $list = @((Invoke-Adb -Arguments @('devices', '-l')).Out -split "`r?`n")
    foreach ($l in $list) {
        if ((Test-QuestDeviceLine -Line $l) -and ($l -split '\s+')[0] -match $script:AdbWifiSerialPattern) { Complete-QuestWifiFailure -SessionPid $SessionPid; return $null }
    }
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $UsbSerial, 'shell',
        'getprop ro.serialno; settings get global adb_wifi_enabled; settings get global wifi_on; ip -4 addr show wlan0; cat /proc/net/tcp6')
    $out = @(([string]$r.Out) -split "`r?`n")
    $hw = if ($out.Count) { $out[0].Trim() } else { '' }
    $ip = ''
    $ports = @()
    foreach ($l in $out) {
        if ($l -match '^\s*inet (\d{1,3}(?:\.\d{1,3}){3})/') { $ip = $Matches[1] }
        elseif ($l -match '^\s*\d+:\s+0{32}:([0-9A-Fa-f]{4})\s+\S+\s+0A\s+\S+\s+\S+\s+\S+\s+2000\s') { $ports += [Convert]::ToInt32($Matches[1], 16) }
    }
    # wifi_on: 0 = off, 3 = off by airplane mode, 1 and 2 = on.
    $wifiOn = if ($out.Count -ge 3) { $out[2].Trim() } else { '' }
    if ($ip -or $wifiOn -in @('1', '2')) { $script:QuestWifiSeenOn = $true }
    $note = ''
    if (-not $hw) { $note = 'no answer over USB' }
    # Before the setting: Android switches wireless debugging off with Wi-Fi, and the cleanup after a
    # session switches Wi-Fi off.
    elseif (-not $ip -and $wifiOn -in @('0', '3')) {
        $note = "the headset's Wi-Fi is off - switch it on (the cleanup after a session switches it off)"
        if ($SwitchWifiOn -and -not $script:QuestWifiSeenOn) {
            if ((Get-QuestWakefulness -DeviceSerial $UsbSerial) -eq 'Awake') {
                $script:QuestWifiSeenOn = $true
                $w = Invoke-Adb -TimeoutSec 10 -Arguments @('-s', $UsbSerial, 'shell', 'cmd', 'wifi', 'set-wifi-enabled', 'enabled')
                if ($w.Code -eq 0) { $note = "the headset's Wi-Fi was off - switched it on, connecting in a moment" }
                else { Write-QuestLog "Wi-Fi: could not switch the headset's Wi-Fi on (code $($w.Code)): $(Get-AdbMessage $w)" }
            } else { $note = "the headset's Wi-Fi is off - put the headset on, then it is switched on by itself" }
        }
        $script:QuestWifiOffAt = [DateTime]::UtcNow
    }
    elseif (-not $ip) { $note = "the headset's Wi-Fi is on, but not connected to a network - wait a moment, or pick one in its Settings > Wi-Fi" }
    elseif ($out.Count -lt 2 -or $out[1].Trim() -ne '1') { $note = 'wireless debugging is off on the headset (ADB Auto-Enable should switch it back on)' }
    elseif (-not $ports.Count) { $note = 'no wireless debugging port open' }
    else {
        foreach ($port in @($ports | Select-Object -Unique)) {
            $target = "${ip}:$port"
            # A dead entry on this address makes `adb connect` answer "already connected".
            if (@($list | Where-Object { $_ -match ('^' + [regex]::Escape($target) + '\s') }).Count) {
                [void](Invoke-Adb -Arguments @('disconnect', $target) -TimeoutSec 3)
            }
            [void](Invoke-Adb -Arguments @('connect', $target) -TimeoutSec 5)
            $v = Invoke-Adb -Arguments @('-s', $target, 'shell', 'getprop', 'ro.serialno') -TimeoutSec 5
            if ($v.Code -eq 0 -and ([string]$v.Out).Trim() -eq $hw) {
                Save-QuestLastAddress -Address $target
                Write-QuestLog "adb: headset on USB - also connected over Wi-Fi at $target (port read over USB)." -Color Green
                Show-QuestWifiConnected -Address $target -OnUsb $true -SessionPid $SessionPid
                return $target
            }
            [void](Invoke-Adb -Arguments @('disconnect', $target) -TimeoutSec 3)
        }
        $note = "$ip did not answer on port $($ports -join ', ') (PC on another network?)"
    }
    $reason = ''
    if ($hw -and ($ip -or $wifiOn -notin @('0', '3')) -and $script:QuestWifiOffAt -and
        ([DateTime]::UtcNow - $script:QuestWifiOffAt).TotalSeconds -lt $script:QuestWifiSettleSec) {
        $reason = " (so far: $note)"
        $note = 'its Wi-Fi has just come on - still connecting, trying again'
    }
    if ($note -ne $script:UsbWifiNote) {
        $msg = "adb: headset on USB, not connected over Wi-Fi: $note."
        Write-QuestLog "$msg$reason" -Color Yellow
        if ($SessionPid -gt 0) { Write-QuestSessionConsole -ProcessIds $SessionPid -Message $msg -Color Yellow }
        $script:UsbWifiNote = $note
    }
    return $null
}

# The PC's adb server can stop hearing the headset's mDNS announcements (seen after the headset
# slept and came back on a new wireless-debugging port: the headset advertised, `adb mdns services`
# stayed empty until the server was restarted). So once this process has not found the headset for
# questAdbRediscoverSec (default 60 s), restart the adb server and look again. Only when no adb
# device at all is connected (nothing to interrupt), and at most once every 5 min across all
# companion processes (shared %TEMP% stamp). Returns $true when it restarted the server.
$script:MdnsUnseenSince = $null
# Minutes between adb server restarts (the after-quit history helper waits longer: 20).
$script:AdbRediscoverEveryMin = 5
$script:AdbRestartStamp = Join-Path $env:TEMP 'loopsegments-adb-rediscover.txt'
function Invoke-QuestAdbRediscover {
    if ($script:AdbRediscoverSec -le 0) { return $false }
    $now = [DateTime]::UtcNow
    if (-not $script:MdnsUnseenSince) { $script:MdnsUnseenSince = $now; return $false }
    $unseen = ($now - $script:MdnsUnseenSince).TotalSeconds
    if ($unseen -lt $script:AdbRediscoverSec) { return $false }
    try {
        if (Test-Path -LiteralPath $script:AdbRestartStamp) {
            $last = [DateTime]::Parse((Get-Content -LiteralPath $script:AdbRestartStamp -Raw).Trim(), $null, [Globalization.DateTimeStyles]::RoundtripKind)
            if (($now - $last).TotalMinutes -lt $script:AdbRediscoverEveryMin) { return $false }
        }
    } catch {}
    $d = Invoke-Adb -Arguments @('devices')
    $attached = @($d.Out -split "`r?`n" | Where-Object { $_ -match '^\S+\s+(device|unauthorized|recovery|sideload)\b' })
    if ($attached.Count -gt 0) { return $false }
    try { Set-Content -LiteralPath $script:AdbRestartStamp -Value $now.ToString('o') -Encoding ascii } catch {}
    Write-QuestLog ("adb: headset not seen over mDNS for {0:0} s - restarting the adb server to rediscover it." -f $unseen)
    [void](Reset-QuestAdbServer -AdbExe $script:Adb -Log { param($m) Write-QuestLog "adb: $m" })
    # mDNS answers arrive over the next few seconds.
    for ($i = 0; $i -lt 8; $i++) {
        Start-Sleep -Seconds 1
        $m = Invoke-Adb -Arguments @('mdns', 'services') -TimeoutSec 8
        if ($m.Out -match '_adb-tls-connect') { break }
    }
    $script:MdnsUnseenSince = $now
    return $true
}

# Stuck adb server (`adb devices` timed out; seen: every adb command, kill-server too, hung until
# adb.exe was killed): reset it (QuestAdbServer.ps1: kill-server, else kill the process), then
# reconnect as usual. Unlike the 60 s rediscover above this runs at once - nothing works until it
# is done - but at most once a minute across all companion processes (shared %TEMP% stamp), so
# several processes noticing the same hang reset it once. Returns $true when it reset the server.
$script:AdbDevicesTimedOut = $false
$script:AdbStuckStamp = Join-Path $env:TEMP 'loopsegments-adb-stuck-reset.txt'
function Repair-QuestAdbStuckServer {
    $now = [DateTime]::UtcNow
    try {
        if (Test-Path -LiteralPath $script:AdbStuckStamp) {
            $last = [DateTime]::Parse((Get-Content -LiteralPath $script:AdbStuckStamp -Raw).Trim(), $null, [Globalization.DateTimeStyles]::RoundtripKind)
            if (($now - $last).TotalSeconds -lt 60) { return $false }
        }
    } catch {}
    try { Set-Content -LiteralPath $script:AdbStuckStamp -Value $now.ToString('o') -Encoding ascii } catch {}
    Write-QuestLog 'adb: `adb devices` did not answer in 10 s - the adb server looks stuck; resetting it.'
    $how = Reset-QuestAdbServer -AdbExe $script:Adb -Log { param($m) Write-QuestLog "adb: $m" }
    Write-QuestLog "adb: server reset ($how)."
    $script:AdbDevicesTimedOut = $false
    return $true
}

function Get-QuestWakefulness {
    param([string] $DeviceSerial)
    $r = Invoke-Adb -Arguments @('-s', $DeviceSerial, 'shell', 'dumpsys', 'power') -TimeoutSec 8
    if ($r.Code -ne 0) { return $null }
    if ($r.Out -match 'mWakefulness=(\w+)') { return $Matches[1] }
    return $null
}

# Known to be asleep; not readable = $false.
function Test-QuestAsleep {
    param([string] $DeviceSerial)
    $w = Get-QuestWakefulness -DeviceSerial $DeviceSerial
    return ([bool]$w -and $w -ne 'Awake')
}

# When a keep-awake loop last had the headset on adb (the file's time), for a session starting just after.
$script:QuestSeenPath = Join-Path $env:TEMP 'quest-last-seen.txt'
function Set-QuestSeen { param([string] $DeviceSerial) try { Set-Content -LiteralPath $script:QuestSeenPath -Value $DeviceSerial -Encoding ascii } catch {} }
function Clear-QuestSeen { Remove-Item -LiteralPath $script:QuestSeenPath -Force -ErrorAction SilentlyContinue }
function Test-QuestSeenRecently {
    param([int] $Seconds = 120)
    $f = Get-Item -LiteralPath $script:QuestSeenPath -ErrorAction SilentlyContinue
    return ($null -ne $f -and ([DateTime]::UtcNow - $f.LastWriteTimeUtc).TotalSeconds -lt $Seconds)
}

# The ip:port among Get-QuestAdbTransports' Wi-Fi entries (an mDNS entry has a name instead), or $null.
function Select-QuestWifiIpPort {
    param([string[]] $Entries)
    return (@($Entries | Where-Object { $_ -match '^[\d.]+:\d+$' }) | Select-Object -First 1)
}

# The headset's Wi-Fi adb state for the control page: "Wi-Fi connected" (ok) or "Attempting Wi-Fi connect",
# with the reason. Written by the keep-awake loops, so the page's host never waits for adb. -Wake: '' = not
# known. Never throws.
$script:QuestAdbStatusPath = Join-Path $env:TEMP 'quest-adb-status.json'
function Save-QuestAdbStatus {
    param([string] $Wake)
    try {
        # The last `adb devices` timed out: another one would only wait again.
        $t = if ($script:AdbDevicesTimedOut) { [pscustomobject]@{ Wifi = @(); Usb = @(); Unauthorized = @(); TimedOut = $true } } else { Get-QuestAdbTransports }
        $ok = $t.Wifi.Count -gt 0
        if ($ok) {
            $ip = Select-QuestWifiIpPort $t.Wifi
            $text = 'Wi-Fi connected' + $(if ($ip) { " ($ip)" } else { '' }) + '.'
            if ($Wake -and $Wake -ne 'Awake') { $text += ' The headset is asleep: put it on' + $(if ($t.Usb.Count) { ' before you unplug the USB cable.' } else { ', or it may drop off.' }) }
            elseif ($t.Usb.Count) { $text += ' The USB cable can be unplugged.' }
        } else {
            $text = 'Attempting Wi-Fi connect... ' + $(
                if ($t.TimedOut) { 'adb on this PC does not answer; it is restarted by itself.' }
                elseif ($t.Usb.Count) { 'On USB' + $(if ($script:UsbWifiNote) { ": $($script:UsbWifiNote)." } else { '.' }) }
                elseif ($t.Unauthorized.Count) { 'A USB device waits for permission: if it is the Quest, put it on and accept "Allow USB debugging".' }
                else { 'Put the headset on and switch its Wi-Fi on, or plug in a USB cable.' })
        }
        $tmp = "$($script:QuestAdbStatusPath).$PID.tmp"
        @{ ok = $ok; text = $text } | ConvertTo-Json -Compress | Set-Content -LiteralPath $tmp -Encoding utf8
        Move-Item -LiteralPath $tmp -Destination $script:QuestAdbStatusPath -Force
    } catch {}
}

# For how many seconds an awake headset has not known its position (rotation only, "3DOF"): 0 = it knows,
# $null = not readable. Mostly a dark room. Windows drift or jump meanwhile, and again when it returns
# (2027-01-02: lost for 2 min while pages were opening). Only ask about an awake headset: asleep it is
# always 3DOF. The file's text = since when, its time = last seen lost; shared, so that several waiting
# processes count as one and the control page's host needs no adb. Nobody looked for 60 s: counts anew.
$script:QuestTrackingLostPath = Join-Path $env:TEMP 'quest-tracking-lost.txt'
function Get-QuestTrackingLostSeconds {
    param([string] $DeviceSerial)
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', "dumpsys tracking | grep -m1 'Tracking Level: .*PosTracked='")
    if ($r.Code -ne 0 -or [string]$r.Out -notmatch 'PosTracked=(\d)') { return $null }
    if ($Matches[1] -ne '0') {
        Remove-Item -LiteralPath $script:QuestTrackingLostPath -Force -ErrorAction SilentlyContinue
        return 0.0
    }
    $now = [DateTime]::UtcNow
    $since = Get-QuestTrackingLostSince
    if (-not $since) { $since = $now }
    try { Set-Content -LiteralPath $script:QuestTrackingLostPath -Value $since.ToString('o') -Encoding ascii } catch {}
    # Never 0: that means "knows its position".
    return [Math]::Max(0.1, ($now - $since).TotalSeconds)
}

# Since when (UTC), as last seen by any process in the last 60 s, or $null. No adb call.
function Get-QuestTrackingLostSince {
    try {
        $f = Get-Item -LiteralPath $script:QuestTrackingLostPath -ErrorAction Stop
        if (([DateTime]::UtcNow - $f.LastWriteTimeUtc).TotalSeconds -ge 60) { return $null }
        return [DateTime]::Parse((Get-Content -LiteralPath $f.FullName -Raw -ErrorAction Stop).Trim(), $null, [Globalization.DateTimeStyles]::RoundtripKind)
    } catch { return $null }
}

function Get-AdbMessage { param($R) (($R.Out + ' ' + $R.Err) -replace '\s+', ' ').Trim() }

function Test-AdbStartOk { param($R) ($R.Code -eq 0 -and (Get-AdbMessage $R) -notmatch '(?i)\bError\b|Exception') }

# Worn = mounted and not idle. Quest Browser only answers (history list, clear dialog, new tabs)
# while the headset is in use; a headset lying still is idle even when kept awake by prox_close.
function Test-QuestHeadsetWorn {
    param([string] $DeviceSerial)
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', 'dumpsys', 'vrpowermanager')
    if ($r.Code -ne 0) { return $false }
    $o = [string]$r.Out
    return ($o -match '(?m)^\s*State:\s*HEADSET_MOUNTED\b') -and ($o -match '(?m)^\s*Device idle state:\s*Not idle\b')
}

# For how many seconds the headset has been on a head: -1 = awake but not worn, $null = not readable.
# From vrpowermanager's own history ("... (1.52s ago) - transition from X to HEADSET_MOUNTED"); no such line
# left there = long ago. Sensor held off (prox_close): counts from then, as the headset itself believes it.
function Get-QuestWornSeconds {
    param([string] $DeviceSerial)
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', 'dumpsys', 'vrpowermanager')
    $o = [string]$r.Out
    if ($r.Code -ne 0 -or $o -notmatch '(?m)^\s*State:\s*(\w+)') { return $null }
    if ($Matches[1] -ne 'HEADSET_MOUNTED') { return -1.0 }
    $ages = @([regex]::Matches($o, '\(([\d.]+)s ago\) - transition from \w+ to HEADSET_MOUNTED\b') |
            ForEach-Object { [double]::Parse($_.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture) })
    if (-not $ages.Count) { return 86400.0 }
    return [double]($ages | Measure-Object -Minimum).Minimum
}

# Awake but not on the head for -Seconds yet (picked up, or only just put on). Not readable: $false.
function Test-QuestNotWornYet {
    param([string] $DeviceSerial, [double] $Seconds)
    $worn = Get-QuestWornSeconds -DeviceSerial $DeviceSerial
    return ($null -ne $worn -and $worn -lt $Seconds)
}
