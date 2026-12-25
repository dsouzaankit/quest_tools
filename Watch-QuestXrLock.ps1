<#
.SYNOPSIS
  Lock this PC's screen when one of our pages enters VR / AR on the Quest (Enter VR / Enter AR), and
  turn the headset's proximity sensor on and its Wi-Fi off when that page's gun-shape gesture asks for it
  (inverted gun: our tabs closed only, sensor and Wi-Fi kept).

.DESCRIPTION
  Every few seconds it reads the headset's `dumpsys vrfocus` Immersive App History over adb. A new
  newest entry for Quest Browser means a page entered an immersive WebXR session (plain browsing is a
  panel and does not change the immersive app). It then asks Quest Browser over DevTools whether one
  of our registered pages (Get-QuestRegisteredOrigins: the Loop Segments LAN / xr page,
  3d_playlist_local's XR page) has its A-Frame scene in vr-mode or ar-mode, and locks the PC
  (LockWorkStation) if so. Another site's WebXR does not lock; DevTools unreachable = lock anyway.
  The lock does not read the proximity sensor, headset motion or input.

  - Each Enter VR / AR locks once; leaving VR and entering again locks again.
  - The first read after the script starts only sets the baseline (a session already running does
    not lock). Off adb, it keeps the last entry seen, so an Enter VR made meanwhile is caught once
    the headset is back.

  Sensor by gesture: while one of our pages is in VR / AR, every loop also asks it over DevTools whether
  the gesture was made (window.__xrPowerRequest, xr\xr-components.js). If so, our pages leave VR / AR,
  their tabs are closed (history kept: Close-QuestPagesForSleep) and the proximity sensor is turned on
  (Invoke-QuestSensorRelease), so the headset sleeps when taken off, then the headset's Wi-Fi is switched
  off (Invoke-QuestWifiOff). Once it has slept and is woken, the sensor is held off again
  (Update-QuestSensorRelease). The inverted gun (thumb down, window.__xrPowerKind = 'inverted') only
  closes our pages: sensor and Wi-Fi are left as they are. It stops asking once the page has been out of
  VR / AR for 3 loops.

  Voice: the same loop takes the voice commands such a page heard, in VR / AR or as the 2D page in use
  (torch, screen on, screen off; window.__xrVoiceRequest) and does what the control page's Room light
  buttons do.

  On / off: quest_tools settings lockPcOnXrEnter (default true; legacy questLockPcOnXrEnter in
  loop-segments-windows.json) and handSensorOn (default true). Both off at start = the script
  exits; re-read on every loop, so turning one off later stops it at once.

  One watcher per Windows session (named mutex Local\QuestXrLock). Started by a session with
  -ParentPid N (the Loop Segments companion, a 3d_playlist_local workflow): if a watcher already runs,
  N joins its parent list (%TEMP%\quest-xr-lock-parents.json) and this one exits; the watcher stops
  once none of its parents runs any more. Without -ParentPid (by hand) it runs until Ctrl+C.

  With -ParentPid it also starts Watch-QuestScreenLightKey.ps1 (double-tap Ctrl = screen light) for that session.

  Log: %TEMP%\loopsegments-quest-lantab.log ("XR-lock:" lines).

.EXAMPLE
  .\Watch-QuestXrLock.ps1 -DryRun    # log the would-be locks, do not lock

.EXAMPLE
  .\Watch-QuestXrLock.ps1 -ParentPid 1234    # until process 1234 (and any later parents) exit
#>
[CmdletBinding()]
param(
    # Seconds between checks.
    [ValidateRange(1, 60)] [int] $IntervalSec = 2,
    # Log the lock and the gesture instead of acting on them.
    [switch] $DryRun,
    # Run while this process runs (joins a running watcher's parents instead of starting a second one).
    [int] $ParentPid = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'QuestTools.ps1')

function Test-XrLockOn {
    try { return [bool](Get-QuestToolsSettings).lockPcOnXrEnter } catch { return $true }
}

function Test-XrSensorOn {
    try { return [bool](Get-QuestToolsSettings).handSensorOn } catch { return $true }
}

# Every session starts this script, so its double-tap Ctrl (screen light) starts here too, whatever the settings.
if ($ParentPid -gt 0) {
    try { [void](Start-QuestHiddenProcess -Script (Join-Path $PSScriptRoot 'Watch-QuestScreenLightKey.ps1') -Arguments @('-ParentPid', "$ParentPid")) }
    catch { Write-QuestLog "Screen light key: not started ($($_.Exception.Message))." }
}

if (-not (Test-XrLockOn) -and -not (Test-XrSensorOn)) {
    Write-QuestLog 'XR-lock: off (lockPcOnXrEnter=false, handSensorOn=false) - not started.'
    exit 0
}

# ---- One watcher: parents of the running one ----
$script:XrLockParentsPath = Join-Path $env:TEMP 'quest-xr-lock-parents.json'
function Get-XrLockParents {
    try { return @((Get-Content -LiteralPath $script:XrLockParentsPath -Raw | ConvertFrom-Json) | ForEach-Object { [int]$_ }) } catch { return @() }
}
function Set-XrLockParents {
    param([int[]] $Pids)
    try { ConvertTo-Json -InputObject @($Pids) -Compress | Set-Content -LiteralPath $script:XrLockParentsPath -Encoding ascii } catch {}
}
function Get-XrLockLiveParents {
    return @(Get-XrLockParents | Select-Object -Unique | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
}

$script:XrLockMutex = [System.Threading.Mutex]::new($false, 'Local\QuestXrLock')
$owned = $false
try { $owned = $script:XrLockMutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $owned) {
    if ($ParentPid -gt 0) { Set-XrLockParents -Pids (@(Get-XrLockLiveParents) + $ParentPid) }
    Write-QuestLog ("XR-lock: already running{0} - this one exits." -f $(if ($ParentPid -gt 0) { "; it now also runs while PID $ParentPid runs" } else { '' }))
    exit 0
}
# The owner's parents: only this start's (a list left by an earlier watcher is stale).
Set-XrLockParents -Pids $(if ($ParentPid -gt 0) { @($ParentPid) } else { @() })

Initialize-QuestToolsFromSettings
$script:Adb = Find-QuestAdbExe
if (-not $script:Adb) { Write-QuestLog 'XR-lock: adb not found - stop.'; exit 2 }

Add-Type -Namespace QuestTools -Name User32 -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true)]
public static extern bool LockWorkStation();
'@

# Newest `dumpsys vrfocus` Immersive App History entry: @{ Line; Time (headset clock); Package },
# or $null (no history / read failed).
function Get-QuestImmersiveNewest {
    param([string] $DeviceSerial)
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', 'dumpsys', 'vrfocus')
    if ($r.Code -ne 0) { return $null }
    $inHist = $false
    foreach ($l in (([string]$r.Out) -split "`r?`n")) {
        if ($l -match 'Immersive App History') { $inHist = $true; continue }
        if ($inHist) {
            if ($l -match '^\s*(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+)\s+Package:\s*(\S+)') {
                return [pscustomobject]@{ Line = $l.Trim(); Time = $Matches[1]; Package = $Matches[2] }
            }
            if ($l -match '^\s*=') { break }
        }
    }
    return $null
}

# Runs -Expression in our registered pages' tabs until one returns a value that is not false / empty:
# that value, else 'no', or 'unknown' (DevTools unreachable, nothing registered, or no tab answered).
# -Quick: stops at the first tab that does not answer in 2 s (hidden ones do not; the one in use comes first).
function Invoke-QuestOurPages {
    param([string] $DeviceSerial, [string] $Expression, [switch] $Quick)
    if (-not (Open-QuestDevTools -DeviceSerial $DeviceSerial)) { return 'unknown' }
    try {
        $ours = @(Get-QuestRegisteredOrigins)
        $tabs = @(Get-QuestTabs | Where-Object { $o = ConvertTo-QuestOrigin -Url ([string]$_.url); $o -and ($ours -contains $o) })
        if (-not $tabs.Count) { return $(if ($ours.Count) { 'no' } else { 'unknown' }) }
        $answered = $false
        foreach ($t in $tabs) {
            try {
                $v = Invoke-QuestEval -Tab $t -Expression $Expression -TimeoutSec $(if ($Quick) { 2 } else { 6 })
                if ($v) { return $v }
                $answered = $true
            } catch { if ($Quick) { break } }
        }
        return $(if ($answered) { 'no' } else { 'unknown' })
    } finally { Close-QuestDevTools }
}

$script:InXrJs = 'var s=document.querySelector("a-scene");var inXr=!!(s&&s.is&&(s.is("vr-mode")||s.is("ar-mode")));'

# Is one of our registered pages in Quest Browser in an A-Frame VR / AR session? 'yes' / 'no' / 'unknown'.
function Test-QuestOurPageInXr {
    param([string] $DeviceSerial)
    return (Invoke-QuestOurPages -DeviceSerial $DeviceSerial -Expression "(function(){$($script:InXrJs)return inXr?'yes':'';})()")
}

# The page's gun-shape gestures (its names say power: what it asked for first): 'press' (gun shape) or
# 'press-inverted' (inverted gun, window.__xrPowerKind) asked within the last 10 s (taken, so it counts once),
# 'in-xr' (not asked), 'no' (none of our pages in VR / AR) or 'unknown'. __xrPowerSeen tells the page
# that someone is listening (its ring flashes red otherwise). -NoPower (handSensorOn off): those are not taken.
# Else a voice command the page heard within the last 10 s: 'voice-torch', 'voice-on' or 'voice-off'.
function Read-QuestPowerRequest {
    param([string] $DeviceSerial, [switch] $NoPower)
    $power = if ($NoPower) { '' } else {
        "var r=Number(window.__xrPowerRequest)||0,k=window.__xrPowerKind;window.__xrPowerSeen=n;window.__xrPowerRequest=0;window.__xrPowerKind='';" +
        "if(r&&n-r<10000)return k==='inverted'?'press-inverted':'press';"
    }
    $js = "(function(){$($script:InXrJs)if(!inXr)return '';var n=Date.now()," +
        "t=Number(window.__xrVoiceRequest)||0,v=String(window.__xrVoiceCmd||'');window.__xrVoiceSeen=n;window.__xrVoiceRequest=0;" + $power +
        "return t&&n-t<10000&&/^(torch|on|off)$/.test(v)?'voice-'+v:'in-xr';})()"
    return (Invoke-QuestOurPages -DeviceSerial $DeviceSerial -Expression $js)
}

# The same for a 2D page of ours with the voice code (not the control page, which does it itself) that is in use:
# 'voice-...' (heard within the last 15 s), '2d' (nothing heard), else 'no' / 'unknown'.
$script:InUseJs = 'var use=!inXr&&!!window.__xrVoiceDone&&document.visibilityState==="visible"&&document.hasFocus();'
function Read-QuestPageVoice {
    param([string] $DeviceSerial)
    $js = "(function(){$($script:InXrJs)$($script:InUseJs)if(!use)return '';var n=Date.now()," +
        "t=Number(window.__xrVoiceRequest)||0,v=String(window.__xrVoiceCmd||'');window.__xrVoiceRequest=0;" +
        "return t&&n-t<15000&&/^(torch|on|off)$/.test(v)?'voice-'+v:'2d';})()"
    return (Invoke-QuestOurPages -DeviceSerial $DeviceSerial -Expression $js -Quick)
}

# A voice command from VR / AR (-Page: from a 2D page): the same as the control page's Room light buttons.
# The page's ring (on a 2D page: its line of text) shows the result.
function Invoke-XrVoice {
    param([string] $DeviceSerial, [ValidateSet('torch', 'on', 'off')] [string] $Command, [switch] $Page)
    $where = if ($Page) { 'Voice on a 2D page' } else { 'Voice in VR / AR' }
    $what = if ($Command -eq 'torch') { 'phone torch' } else { "screen $Command" }
    if ($DryRun) { Write-QuestLog "${where}: $what (dry run)."; return }
    $why = try { if ($Command -eq 'torch') { Start-QuestPhoneTorch } else { Set-QuestRoomLight -On ($Command -eq 'on') } } catch { $_.Exception.Message }
    Write-QuestLog "${where}: $what$(if ($why) { " - not done: $why" } else { '.' })"
    $ok = if ($why) { 'false' } else { 'true' }
    $whyJs = ConvertTo-Json -InputObject ([string]$why) -Compress
    [void](Invoke-QuestOurPages -DeviceSerial $DeviceSerial -Quick:$Page -Expression "(function(){$($script:InXrJs)$($script:InUseJs)if(!inXr&&!use)return '';if(window.__xrVoiceDone)window.__xrVoiceDone($ok,$whyJs);return 'shown';})()")
}

function Invoke-XrLock {
    param([string] $Why)
    if ($DryRun) {
        Write-QuestLog "XR-lock: $Why - would lock the PC (dry run)."
    } elseif ([QuestTools.User32]::LockWorkStation()) {
        Write-QuestLog "XR-lock: $Why - PC locked."
    } else {
        Write-QuestLog ("XR-lock: $Why - LockWorkStation failed (Win32 error {0})." -f [Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
}

$mode = if ($DryRun) { ' (dry run: no lock)' } else { '' }
$until = if ($ParentPid -gt 0) { " (while PID $ParentPid runs)" } else { '' }
Write-QuestLog "XR-lock: watching for one of our pages entering VR / AR on the headset$until$mode."

$seen = $null      # newest Immersive App History line read; $null = no baseline yet
$onAdb = $null
$pageNext = [datetime]::MinValue   # when to look at the 2D pages again
$powerLeft = 0     # loops left asking for the gun-shape gesture; 3 while one of our pages is in VR / AR

while ($true) {
    if ($ParentPid -gt 0) {
        if (-not @(Get-XrLockLiveParents).Count) {
            Remove-Item -LiteralPath $script:XrLockParentsPath -Force -ErrorAction SilentlyContinue
            Write-QuestLog 'XR-lock: no session it runs for is left - stop.'
            exit 0
        }
    }
    $lockOn = Test-XrLockOn
    $sensorOn = Test-XrSensorOn
    if ($lockOn -or $sensorOn) {
        $dev = Get-OnlineQuestSerial
        if ([bool]$dev -ne $onAdb) {
            $onAdb = [bool]$dev
            Write-QuestLog ($(if ($onAdb) { "XR-lock: headset on adb ($dev)." } else { 'XR-lock: headset not on adb - waiting for it.' }))
        }
        $im = if ($dev) { Get-QuestImmersiveNewest -DeviceSerial $dev } else { $null }
        if ($im) {
            $first = $null -eq $seen
            if ($im.Line -ne $seen) {
                $seen = $im.Line
                # Also on the first read: a session already running gets the gesture, but no lock.
                $powerLeft = if ($im.Package -eq $script:QtBrowserPackage) { 3 } else { 0 }
                if (-not $first -and $lockOn -and $powerLeft) {
                    $ok = Test-QuestOurPageInXr -DeviceSerial $dev
                    if ($ok -eq 'no') {
                        Write-QuestLog "XR-lock: Quest Browser went immersive at $($im.Time) (headset time), but none of our pages is in VR / AR - no lock."
                    } else {
                        $how = if ($ok -eq 'yes') { 'one of our pages entered VR / AR' } else { 'Quest Browser went immersive (page not checked: DevTools unreachable)' }
                        Invoke-XrLock -Why "$how at $($im.Time) (headset time)"
                    }
                }
            }
        }
        # Not behind the setting: a sensor already turned on by gesture still goes off at the wake-up.
        if ($dev -and -not $DryRun) { [void](Update-QuestSensorRelease -DeviceSerial $dev) }
        # 'unknown' (adb or DevTools away for a moment) keeps asking.
        if ($dev -and $powerLeft -gt 0) {
            switch (Read-QuestPowerRequest -DeviceSerial $dev -NoPower:(-not $sensorOn)) {
                { $_ -like 'voice-*' } { $powerLeft = 3; Invoke-XrVoice -DeviceSerial $dev -Command $_.Substring(6) }
                'press' {
                    $powerLeft = 3
                    if ($DryRun) { Write-QuestLog 'Sensor by gesture: gun shape - would leave VR / AR, close our tabs, turn the proximity sensor on and switch Wi-Fi off (dry run).' }
                    else {
                        # Tabs first: Quest Browser does not answer once the headset sleeps. Wi-Fi
                        # last: wireless adb runs over it.
                        Close-QuestPagesForSleep -DeviceSerial $dev
                        [void](Invoke-QuestSensorRelease -DeviceSerial $dev)
                        [void](Invoke-QuestWifiOff -DeviceSerial $dev)
                    }
                }
                'press-inverted' {
                    $powerLeft = 3
                    if ($DryRun) { Write-QuestLog 'Sensor by gesture: inverted gun - would leave VR / AR, close our tabs; proximity sensor and Wi-Fi unchanged (dry run).' }
                    else {
                        Write-QuestLog 'Sensor by gesture: inverted gun - closing our tabs; proximity sensor and Wi-Fi left as they are.'
                        Close-QuestPagesForSleep -DeviceSerial $dev
                    }
                }
                'in-xr' { $powerLeft = 3 }
                'no' { $powerLeft-- }
            }
        } elseif ($dev -and [datetime]::UtcNow -ge $pageNext) {
            $v = Read-QuestPageVoice -DeviceSerial $dev
            if ($v -like 'voice-*') { Invoke-XrVoice -DeviceSerial $dev -Command $v.Substring(6) -Page }
            # None of them in use: look less often, a hidden tab costs 2 s of the lock's time.
            elseif ($v -ne '2d') { $pageNext = [datetime]::UtcNow.AddSeconds(8) }
        }
    } else { $seen = $null }
    Start-Sleep -Seconds $IntervalSec
}
