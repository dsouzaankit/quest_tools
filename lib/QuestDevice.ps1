# quest_tools: headset state over adb - proximity sensor, keep-awake, Wi-Fi off, /proc/net parsing.
# Dot-sourced by QuestTools.ps1 (needs QuestAdb.ps1, QuestLog.ps1).

# Proximity sensor: `prox_close` forces "worn" (virtual state CLOSE, headset never sleeps);
# `automation_disable` drops that override so the real sensor is used again (state DISABLED).
function Get-QuestVirtualProximity {
    param([string] $DeviceSerial)
    $r = Invoke-Adb -TimeoutSec 10 -Arguments @('-s', $DeviceSerial, 'shell', 'dumpsys', 'vrpowermanager')
    if ($r.Out -match 'Virtual proximity state:\s*(\w+)') { return $Matches[1] }
    return $null
}

# Hold the proximity sensor off (`prox_close`, virtual state CLOSE): the headset acts as worn and
# does not sleep when taken off. Undone by -EnableProximity or a headset reboot.
# A notification in the headset while the sensor is held off by hand (Set-QuestProximitySensor.ps1),
# so it is clear why the headset does not sleep. `cmd notification post` (as the Android shell; Quest
# shows it in the notification panel, not as a popup); there is no remove command, so turning the
# sensor on snoozes it for a year, which takes it off the panel. A snoozed notification stays snoozed
# when posted again under the same tag, so each post gets its own tag (loopsegments_prox_<time>) and
# the hide snoozes every one of them. Keep-awake during a companion session does not post it.
$script:QuestSensorNoticeTag = 'loopsegments_prox'

function Show-QuestSensorOffNotice {
    param([string] $DeviceSerial)
    $text = 'The headset stays awake when you take it off. Run Set-QuestProximitySensor.ps1 on the PC to turn the sensor on again (a headset reboot or the companion quit also does).'
    Hide-QuestSensorOffNotice -DeviceSerial $DeviceSerial -Quiet
    $tag = '{0}_{1}' -f $script:QuestSensorNoticeTag, [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', "cmd notification post -S bigtext -t 'Proximity sensor OFF' $tag '$text'")
    if ($r.Code -ne 0) { return }
    Write-QuestLog 'Proximity: posted a "Proximity sensor OFF" notification in the headset.'
    # Quest lists it only behind the bell (Meta button > bell), so open that list in front of the
    # user: the system UI's notifications panel. Only on an awake headset (an activity start may
    # wake a sleeping one). (The Navigator's NotificationsActivity sometimes brings up the Library
    # instead, and `cmd statusbar expand-notifications` opens Settings > Notifications.)
    if ((Get-QuestWakefulness -DeviceSerial $DeviceSerial) -eq 'Awake') {
        $o = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', 'am', 'start', '-n', 'com.oculus.systemux/com.oculus.panelapp.notifications.NotificationsActivity')
        if ($o.Code -eq 0 -and ([string]$o.Out) -notmatch '(?i)error') {
            Write-QuestLog 'Proximity: opened the notifications list (bell) in the headset; closing it in 20 s.'
            # Back / Home / Escape do not close that panel; removing its window's task does (like
            # swiping it away; the notification stays behind the bell). Skipped if already closed.
            Start-Sleep -Seconds 20
            $acts = [string](Invoke-Adb -TimeoutSec 10 -Arguments @('-s', $DeviceSerial, 'shell', 'dumpsys', 'activity', 'activities')).Out
            $m = [regex]::Match($acts, 'rootTaskId=(\d+)[^\n]*\n(?:[^\n]*\n){0,3}?[^\n]*panelapp\.notifications\.NotificationsActivity')
            $root = if ($m.Success) { $m.Groups[1].Value } else { '' }
            if (-not $root) {
                $t = [regex]::Match($acts, 'panelapp\.notifications\.NotificationsActivity t(\d+)')
                if ($t.Success) { $root = $t.Groups[1].Value }
            }
            if ($root) {
                [void](Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', 'am', 'stack', 'remove', $root))
                Write-QuestLog 'Proximity: closed the notifications list.'
            }
        }
    }
}

function Hide-QuestSensorOffNotice {
    param([string] $DeviceSerial, [switch] $Quiet)
    $l = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', 'cmd', 'notification', 'list')
    foreach ($k in @(([string]$l.Out) -split "`r?`n" | Where-Object { $_ -match "\|$([regex]::Escape($script:QuestSensorNoticeTag))(_\d+)?\|" })) {
        [void](Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', "cmd notification snooze --for 31536000000 '$($k.Trim())'"))
        if (-not $Quiet) { Write-QuestLog 'Proximity: removed the "Proximity sensor OFF" notification.' }
    }
}

function Invoke-QuestDisableProximity {
    $dev = Get-OnlineQuestSerial
    if (-not $dev) { $dev = Connect-Quest }
    if (-not $dev) { Write-QuestLog 'Proximity: headset not reachable over adb - skipped.'; return 1 }
    $before = Get-QuestVirtualProximity -DeviceSerial $dev
    $r = Invoke-Adb -TimeoutSec 10 -Arguments @('-s', $dev, 'shell', 'am', 'broadcast', '-a', 'com.oculus.vrpowermanager.prox_close')
    if ($r.Code -ne 0 -or ($r.Out -notmatch 'Broadcast completed')) {
        Write-QuestLog "Proximity: broadcast failed (code $($r.Code)): $(Get-AdbMessage $r)"
        return 3
    }
    Start-Sleep -Milliseconds 500
    $after = Get-QuestVirtualProximity -DeviceSerial $dev
    if ($after -and $after -ne 'CLOSE') {
        Write-QuestLog "Proximity: override is '$after' after switching the sensor off (was '$before')."
        return 3
    }
    Clear-QuestSensorRelease
    Write-QuestLog ("Proximity: sensor off, headset stays awake (override was '{0}', now '{1}')." -f $(if ($before) { $before } else { '?' }), $(if ($after) { $after } else { '?' }))
    Show-QuestSensorOffNotice -DeviceSerial $dev
    return 0
}

# Flip it: CLOSE (held off) -> on, anything else -> off.
function Invoke-QuestToggleProximity {
    $dev = Get-OnlineQuestSerial
    if (-not $dev) { $dev = Connect-Quest }
    if (-not $dev) { Write-QuestLog 'Proximity: headset not reachable over adb - skipped.'; return 1 }
    if ((Get-QuestVirtualProximity -DeviceSerial $dev) -eq 'CLOSE') { return (Invoke-QuestEnableProximity) }
    return (Invoke-QuestDisableProximity)
}

function Invoke-QuestEnableProximity {
    $dev = Get-OnlineQuestSerial
    if (-not $dev) { $dev = Connect-Quest }
    if (-not $dev) { Write-QuestLog 'Proximity: headset not reachable over adb - skipped.'; return 1 }
    $before = Get-QuestVirtualProximity -DeviceSerial $dev
    $r = Invoke-Adb -TimeoutSec 10 -Arguments @('-s', $dev, 'shell', 'am', 'broadcast', '-a', 'com.oculus.vrpowermanager.automation_disable')
    if ($r.Code -ne 0 -or ($r.Out -notmatch 'Broadcast completed')) {
        Write-QuestLog "Proximity: broadcast failed (code $($r.Code)): $(Get-AdbMessage $r)"
        return 3
    }
    Start-Sleep -Milliseconds 500
    $after = Get-QuestVirtualProximity -DeviceSerial $dev
    if ($after -and $after -ne 'DISABLED') {
        Write-QuestLog "Proximity: override still '$after' after re-enabling (was '$before')."
        return 3
    }
    Clear-QuestSensorRelease
    Write-QuestLog ("Proximity: sensor on (override was '{0}', now '{1}')." -f $(if ($before) { $before } else { '?' }), $(if ($after) { $after } else { '?' }))
    Hide-QuestSensorOffNotice -DeviceSerial $dev
    return 0
}

# A headset already connected when the session started: awake or asleep, and over what, in the session's window.
# Not what was just printed: -Connected (over Wi-Fi from USB), -Announced (connected again), or the reason it is
# on USB only.
function Show-QuestStartState {
    param([int] $ParentPid, [string] $Wake, [switch] $Connected, [switch] $Announced)
    $t = Get-QuestAdbTransports
    $ip = Select-QuestWifiIpPort $t.Wifi
    $over = @(if ($t.Usb.Count) { 'USB' }; if ($t.Wifi.Count) { if ($ip) { "Wi-Fi ($ip)" } else { 'Wi-Fi' } }) -join ' and '
    if ($Connected -or -not $over) { return }
    if ($Wake -eq 'Awake') {
        if (-not $Announced -and -not $script:UsbWifiNote) {
            Write-QuestSessionConsole -ProcessIds $ParentPid -Color Green -Message "Quest is awake, connected over $over."
        }
    } elseif ($script:UsbWifiNote -notmatch 'put the headset on') {
        $do = if ($t.Usb.Count -and $t.Wifi.Count) { 'put it on before you unplug the USB cable.' }
        elseif ($t.Usb.Count) { 'put it on, and leave the USB cable in.' }
        else { 'put it on, or it may drop off.' }
        Write-QuestSessionConsole -ProcessIds $ParentPid -Color Yellow -Message "Quest is asleep, connected over ${over}: $do"
    }
}

# Until -ParentPid exits, every ~20 s: when the headset is on adb, awake, on the head for 3 s, and the
# proximity override is not CLOSE, send `prox_close` (acts as worn, does not sleep, stays on adb). A
# headset in standby is left alone (prox_close would wake it), as is a sensor turned on by gesture until
# the next wake-up (Invoke-QuestSensorRelease). A headset on USB is also connected over Wi-Fi
# (Connect-QuestWifiFromUsb), its Wi-Fi switched on first when the last cleanup left it off.
# -RestoreProximity: turn the sensor back on once -ParentPid exits, unless another keep-awake without
# -RestoreProximity (a companion session) still runs.
# Shown in -ParentPid's console window, once per change: headset not on adb (at the start at once; later,
# or when another session had it in the last 2 min, after 3 polls in a row, as adb drops for a moment now
# and then), connected (again), and awake or asleep when this session first reads it.
# Also watches position tracking: a "Too dark" line there, and our pages reopened once it is back (QuestReopen.ps1).
# -OnTick: the caller's own per-poll work (~20 s, headset on adb or not); its errors are logged once
# per distinct message and never stop the loop.
function Invoke-QuestKeepAwakeSession {
    param([int] $ParentPid, [switch] $RestoreProximity, [scriptblock] $OnTick)
    if ($ParentPid -le 0) { Write-QuestLog 'Keep-awake: -ParentPid is required.'; return 2 }
    Write-QuestLog "Keep-awake: holding the Quest proximity sensor off while PID $ParentPid runs."
    $lastNote = ''
    $lastTickError = ''
    $seen = Test-QuestSeenRecently  # on adb at least once, here or in another session just before
    $first = $true      # not on adb yet in this session
    $wake = $null       # as last read; $null also while the sensor is held off
    $misses = 0         # polls in a row without it
    $alerted = $false   # the window's last word is "not connected"
    $startShown = $false  # awake or asleep at the start: shown once
    $track = New-QuestTrackingWatch
    while (Get-Process -Id $ParentPid -ErrorAction SilentlyContinue) {
        $note = ''
        $dev = $null
        try {
            $dev = Get-OnlineQuestSerial
            $connectedNow = $false
            # Before the attempts below, which can take a while.
            Save-QuestAdbStatus -Wake $wake
            if (-not $dev) { $dev = Connect-Quest; $connectedNow = [bool]$dev }
            if (-not $dev) {
                $note = 'headset not on adb - waiting'
                $misses++
                if (-not $alerted -and (-not $seen -or $misses -ge 3)) {
                    $alerted = $true
                    # So that a reason already shown is shown again once it is back on USB.
                    $script:UsbWifiNote = ''
                    $msg = if ($seen) { 'Quest no longer connected over USB or Wi-Fi, probably asleep: put it on (and check that its Wi-Fi is on), or plug in a USB cable. Still looking...' }
                    else { 'Quest not connected over USB or Wi-Fi: put it on and switch its Wi-Fi on, or plug in a USB cable. Still looking...' }
                    Write-QuestSessionConsole -ProcessIds $ParentPid -Color Yellow -Message $msg
                }
            } else {
                $announce = $alerted -or ($connectedNow -and $first)
                $seen = $true; $first = $false; $misses = 0; $alerted = $false
                Set-QuestSeen -DeviceSerial $dev
                $usbAt = Connect-QuestWifiFromUsb -UsbSerial $dev -SessionPid $ParentPid -SwitchWifiOn
                # On USB it has printed the outcome itself, unless Wi-Fi was already connected.
                if ($announce -and -not $usbAt) {
                    if ($dev -match $script:AdbWifiSerialPattern) {
                        Write-QuestSessionConsole -ProcessIds $ParentPid -Color Green -Message "Quest connected over Wi-Fi ($dev)."
                    } elseif (-not $script:UsbWifiNote) {
                        Write-QuestSessionConsole -ProcessIds $ParentPid -Color Green -Message 'Quest connected over USB and Wi-Fi.'
                    }
                }
                $state = Get-QuestVirtualProximity -DeviceSerial $dev
                # prox_close tells the headset it was just put on, so it would wake one lying in
                # standby (still on Wi-Fi for a while after it sleeps). Only act once it is awake,
                # i.e. someone woke it by putting it on.
                $wake = if ($state -eq 'CLOSE') { $null } else { Get-QuestWakefulness -DeviceSerial $dev }
                # Already connected when this session started: Connect-QuestWifiFromUsb says nothing then.
                if (-not $startShown) {
                    # Not in $wake, which stays $null while the sensor is held off.
                    $startWake = if ($state -eq 'CLOSE') { Get-QuestWakefulness -DeviceSerial $dev } else { $wake }
                    if ($startWake) {
                        $startShown = $true
                        Show-QuestStartState -ParentPid $ParentPid -Wake $startWake -Connected:([bool]$usbAt) -Announced:$announce
                    }
                }
                if ($state -eq 'CLOSE') {
                    $note = "sensor held off ($dev)"
                } elseif ($wake -ne 'Awake') {
                    $note = "headset asleep ($(if ($wake) { $wake } else { 'unknown' })) - not waking it; sensor goes off once it is put on"
                } elseif ((Get-QuestSensorRelease -DeviceSerial $dev) -eq 'waiting') {
                    $note = 'sensor turned on by gesture - left on until the headset has slept and is woken'
                } elseif (Test-QuestNotWornYet -DeviceSerial $dev -Seconds 3) {
                    # Picked up, not put on yet: prox_close now would make it look worn in the hand, and
                    # pages would open facing wherever it points (Wait-QuestHeadsetAwake).
                    $note = 'headset awake, not put on yet - sensor goes off once it is'
                } else {
                    # Check the parent again right before acting: cleanup may have started.
                    if (-not (Get-Process -Id $ParentPid -ErrorAction SilentlyContinue)) { break }
                    $r = Invoke-Adb -TimeoutSec 10 -Arguments @('-s', $dev, 'shell', 'am', 'broadcast', '-a', 'com.oculus.vrpowermanager.prox_close')
                    if ($r.Out -match 'Broadcast completed') {
                        Clear-QuestSensorRelease
                        $note = "sensor switched off (was '$state', $dev)"
                    } else { $note = "prox_close failed: $(Get-AdbMessage $r)" }
                }
            }
        } catch {
            $note = "error: $($_.Exception.Message)"
        }
        if ($note -ne $lastNote) { Write-QuestLog "Keep-awake: $note"; $lastNote = $note }
        $look = { try { if ($dev) { [void](Update-QuestTrackingWatch -Watch $track -DeviceSerial $dev -ParentPid $ParentPid) } } catch { Write-QuestLog "Tracking: check failed: $($_.Exception.Message)" } }
        . $look
        Save-QuestAdbStatus -Wake $wake
        if ($OnTick) {
            try { & $OnTick; $lastTickError = '' } catch {
                $e = $_.Exception.Message
                if ($e -ne $lastTickError) { Write-QuestLog "Keep-awake: tick error: $e"; $lastTickError = $e }
            }
        }
        for ($i = 0; $i -lt 20 -and (Get-Process -Id $ParentPid -ErrorAction SilentlyContinue); $i++) {
            Start-Sleep -Seconds 1
            # For the control page: a drop or a connection made by another helper shows within seconds.
            if ($i % 5 -eq 4) { Save-QuestAdbStatus -Wake $wake }
            # Position lost, or just back: every few seconds.
            if ($i % 5 -eq 4 -and $i -lt 19 -and (Test-QuestTrackingWatchBusy $track)) { . $look }
        }
    }
    if ($RestoreProximity) {
        # 3d_playlist_local workflow ended by itself (the Enter button stops this process first and
        # turns the sensor on in its own order). Leave it held off while a companion session runs.
        $companion = @(Get-CimInstance Win32_Process -Filter "Name = 'pwsh.exe' OR Name = 'powershell.exe'" -ErrorAction SilentlyContinue |
                Where-Object { ([string]$_.CommandLine) -like '*-KeepAwakeSession*' -and ([string]$_.CommandLine) -notlike '*-RestoreProximity*' -and [int]$_.ProcessId -ne $PID })
        if ($companion.Count) {
            Write-QuestLog 'Keep-awake: workflow gone - sensor left off (the companion session still holds it).'
        } else {
            Write-QuestLog 'Keep-awake: workflow gone - turning the proximity sensor back on.'
            [void](Invoke-QuestEnableProximity)
        }
        return 0
    }
    Write-QuestLog 'Keep-awake: companion gone - stopping (sensor is re-enabled by the companion cleanup).'
    return 0
}

# The gun-shape gesture (Watch-QuestXrLock.ps1) turns the real sensor on until the headset has slept and
# been woken again; then it is held off again. The marker file holds the headset's mLastWakeTime at the
# gesture: while that is unchanged the headset has not slept since (keep-awake and the watcher leave the
# sensor alone); a different one on an awake headset = woken (or rebooted). It also catches a sleep nobody
# saw, as adb drops meanwhile. Turning the sensor on / off any other way ends it.
$script:QuestSensorReleasePath = Join-Path $env:TEMP 'quest-sensor-release.json'

function Clear-QuestSensorRelease { Remove-Item -LiteralPath $script:QuestSensorReleasePath -Force -ErrorAction SilentlyContinue }

# @{ Wakefulness; LastWake } from `dumpsys power`; $null = not readable.
function Get-QuestWakeInfo {
    param([string] $DeviceSerial)
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', 'dumpsys', 'power')
    if ($r.Code -ne 0) { return $null }
    $out = [string]$r.Out
    $w = if ($out -match 'mWakefulness=(\w+)') { $Matches[1] } else { '' }
    $t = if ($out -match 'mLastWakeTime=(\d+)') { $Matches[1] } else { '' }
    if (-not $w -or -not $t) { return $null }
    return [pscustomobject]@{ Wakefulness = $w; LastWake = $t }
}

# 'none' (no gesture pending), 'waiting' (not slept and woken yet, or not readable) or 'woke'.
function Get-QuestSensorRelease {
    param([string] $DeviceSerial)
    if (-not (Test-Path -LiteralPath $script:QuestSensorReleasePath)) { return 'none' }
    try { $at = [string](Get-Content -LiteralPath $script:QuestSensorReleasePath -Raw | ConvertFrom-Json).lastWake } catch { $at = '' }
    if (-not $at) {
        # Taken away meanwhile by the other process, or damaged.
        Clear-QuestSensorRelease
        return 'none'
    }
    $i = Get-QuestWakeInfo -DeviceSerial $DeviceSerial
    if ($i -and $i.Wakefulness -eq 'Awake' -and $i.LastWake -ne $at) { return 'woke' }
    return 'waiting'
}

# The gesture: real sensor on until the next wake-up. Returns 'on', 'skipped' (not awake) or 'failed'.
function Invoke-QuestSensorRelease {
    param([Parameter(Mandatory)] [string] $DeviceSerial)
    $i = Get-QuestWakeInfo -DeviceSerial $DeviceSerial
    if (-not $i) { Write-QuestLog 'Sensor by gesture: headset state not readable - sensor not changed.'; return 'failed' }
    if ($i.Wakefulness -ne 'Awake') { Write-QuestLog "Sensor by gesture: headset not awake ($($i.Wakefulness)) - sensor not changed."; return 'skipped' }
    # Marker first, so keep-awake does not switch the sensor off again in between.
    try { @{ lastWake = $i.LastWake } | ConvertTo-Json -Compress | Set-Content -LiteralPath $script:QuestSensorReleasePath -Encoding ascii }
    catch { Write-QuestLog "Sensor by gesture: marker not written - $($_.Exception.Message)"; return 'failed' }
    $r = Invoke-Adb -TimeoutSec 10 -Arguments @('-s', $DeviceSerial, 'shell', 'am', 'broadcast', '-a', 'com.oculus.vrpowermanager.automation_disable')
    $state = $null
    if ($r.Code -eq 0 -and $r.Out -match 'Broadcast completed') {
        Start-Sleep -Milliseconds 500
        $state = Get-QuestVirtualProximity -DeviceSerial $DeviceSerial
        # Unreadable = adb went with the headset falling asleep: it worked.
        if (-not $state -or $state -eq 'DISABLED') {
            Write-QuestLog 'Sensor by gesture: proximity sensor on - the headset sleeps when taken off; off again at the next wake-up.'
            Hide-QuestSensorOffNotice -DeviceSerial $DeviceSerial
            return 'on'
        }
    }
    Clear-QuestSensorRelease
    Write-QuestLog "Sensor by gesture: could not turn the sensor on ($(if ($state) { "override still '$state'" } else { "code $($r.Code): $(Get-AdbMessage $r)" }))."
    return 'failed'
}

# Every watcher loop: hold the sensor off again once the headset was woken. Returns 'none', 'waiting',
# 'held' or 'failed' (tried again at the next loop; keep-awake does it too).
function Update-QuestSensorRelease {
    param([Parameter(Mandatory)] [string] $DeviceSerial)
    $s = Get-QuestSensorRelease -DeviceSerial $DeviceSerial
    if ($s -ne 'woke') { return $s }
    # Picked up, not put on yet: see Invoke-QuestKeepAwakeSession.
    if (Test-QuestNotWornYet -DeviceSerial $DeviceSerial -Seconds 3) { return 'waiting' }
    $r = Invoke-Adb -TimeoutSec 10 -Arguments @('-s', $DeviceSerial, 'shell', 'am', 'broadcast', '-a', 'com.oculus.vrpowermanager.prox_close')
    if ($r.Code -ne 0 -or $r.Out -notmatch 'Broadcast completed') { return 'failed' }
    Clear-QuestSensorRelease
    Write-QuestLog 'Sensor by gesture: headset woken - proximity sensor off again.'
    return 'held'
}

# Switch the headset's Wi-Fi off (a sleeping headset then does not drain its battery on Wi-Fi). adb
# (over that Wi-Fi) drops right after. Wireless debugging comes back on its own (new port, found over
# mDNS) once Wi-Fi is switched on again in the headset's quick settings. Returns 'off' or 'failed'.
# Whether to do it at all (a setting) is the caller's decision.
function Invoke-QuestWifiOff {
    param([string] $DeviceSerial)
    # Open Settings > Wi-Fi first (android.settings.WIFI_SETTINGS: Quest relays it to its Settings
    # app on the Wi-Fi page, toggle at the top), so switching Wi-Fi back on is one tap when the
    # headset is next put on. Only on an awake headset (an activity start may wake a sleeping one),
    # and after the browser steps (Quest Browser goes behind the panel).
    if ((Get-QuestWakefulness -DeviceSerial $DeviceSerial) -eq 'Awake') {
        $h = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', 'am', 'start', '-a', 'android.settings.WIFI_SETTINGS')
        if ($h.Code -eq 0 -and ([string]$h.Out) -notmatch '(?i)error') { Write-QuestLog 'Wi-Fi settings: opened (Wi-Fi toggle in front).'; Start-Sleep -Milliseconds 800 }
        else { Write-QuestLog "Wi-Fi settings: could not open ($(([string]$h.Out + ' ' + [string]$h.Err).Trim()))." }
    }
    $w = Invoke-Adb -TimeoutSec 10 -Arguments @('-s', $DeviceSerial, 'shell', 'cmd', 'wifi', 'set-wifi-enabled', 'disabled')
    if ($w.Code -eq 0) {
        Clear-QuestSeen
        Write-QuestLog 'Wi-Fi: switched the headset''s Wi-Fi off (switch it on in quick settings before the next session).'
        return 'off'
    }
    # Wireless adb runs over that Wi-Fi: the command often never returns because the link dropped
    # as Wi-Fi went off (timeout, code -1 / 1). The headset gone from adb (offline / not listed) right
    # after means it took it.
    Start-Sleep -Seconds 2
    $st = Invoke-Adb -TimeoutSec 8 -Arguments @('devices')
    $line = @(([string]$st.Out) -split "`r?`n" | Where-Object { $_ -match ('^' + [regex]::Escape($DeviceSerial) + '\s') }) | Select-Object -First 1
    if ($DeviceSerial -match '^\d{1,3}(\.\d{1,3}){3}:\d+$' -and (-not $line -or $line -notmatch '\sdevice\s*$')) {
        Clear-QuestSeen
        Write-QuestLog ("Wi-Fi: switched the headset's Wi-Fi off (adb dropped during the command, code {0}; switch it on in quick settings before the next session)." -f $w.Code)
        return 'off'
    }
    Write-QuestLog "Wi-Fi: could not switch it off (code $($w.Code))."
    return 'failed'
}
