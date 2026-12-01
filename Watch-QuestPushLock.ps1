<#
.SYNOPSIS
  Lock this PC's screen when the Quest headset is in use at a URL push to it, or first starts moving
  after one.

.DESCRIPTION
  A URL push (Open on Quest, 3d_playlist_local's Push to Quest: anything that goes through
  quest_tools' Open-QuestPage) logs `Opened <url> in Quest browser ...` to the shared Quest log.
  Each such line arms the lock. While armed, the script reads the headset's `dumpsys vrpowermanager`
  every few seconds and locks the PC (LockWorkStation, then disarms) when:
  - at the push, the headset is already in use: on the first read within 30 s of the push, `Device
    idle state: Not idle`, and the newest wake/motion event is not a prox_close wake (see below); or
  - later, the first `setActivityMonitorState: Not idle` logged after the push (the headset going from
    idle to moving: picked up or put on).
  The next push arms it again.

  A prox_close wake = `transition from STANDBY to HEADSET_MOUNTED` with the real sensor's
  `onMountSensorChanged: don: false` at the same moment: keep-awake (or Set-QuestProximitySensor)
  woke a headset lying on the desk, which then reads `Not idle` for about a minute with nobody using
  it. A prox_close while the headset is already awake (keep-awake right after you put it on) wakes
  nothing and does not count.

  Why this signal: while keep-awake holds the proximity sensor off, the headset reads mounted even on
  the desk, the real sensor is not logged, and adb gets no live IMU readings (README, Lock the PC
  after a push). The idle -> not idle event is the IMU, through the power manager. A prox_close wake
  does not log it, so keep-awake waking the headset does not lock.

  Limits:
  - `Not idle` at the push also means "moved in the last minute": a headset set down less than a
    minute before the push locks the PC at once.
  - A prox_close wake shortly before the push: no lock at the push; the lock waits for the headset to
    go idle and then move.
  - Armed until it locks, however long that takes. Bumping the headset counts as moving.
  - Only pushes made after the script starts arm it.
  - The headset has to be on adb; off adb (asleep, other network) the event is read once it is back,
    and still locks if it is newer than the push.

  One watcher per Windows session (named mutex Local\QuestPushLock). Started by a session with
  -ParentPid N (the Loop Segments companion, a 3d_playlist_local workflow): if a watcher already runs,
  N joins its parent list (%TEMP%\quest-push-lock-parents.json) and this one exits; the watcher stops
  once none of its parents runs any more. Without -ParentPid (by hand) it runs until Ctrl+C.

  Log: %TEMP%\loopsegments-quest-lantab.log ("Push-lock:" lines).

.EXAMPLE
  .\Watch-QuestPushLock.ps1

.EXAMPLE
  .\Watch-QuestPushLock.ps1 -DryRun    # log the would-be locks, do not lock

.EXAMPLE
  .\Watch-QuestPushLock.ps1 -ParentPid 1234    # until process 1234 (and any later parents) exit
#>
[CmdletBinding()]
param(
    # Seconds between checks.
    [ValidateRange(1, 60)] [int] $IntervalSec = 2,
    # Log the lock instead of locking.
    [switch] $DryRun,
    # Run while this process runs (joins a running watcher's parents instead of starting a second one).
    [int] $ParentPid = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---- One watcher: parents of the running one ----
$script:PushLockParentsPath = Join-Path $env:TEMP 'quest-push-lock-parents.json'
function Get-PushLockParents {
    try { return @((Get-Content -LiteralPath $script:PushLockParentsPath -Raw | ConvertFrom-Json) | ForEach-Object { [int]$_ }) } catch { return @() }
}
function Set-PushLockParents {
    param([int[]] $Pids)
    try { ConvertTo-Json -InputObject @($Pids) -Compress | Set-Content -LiteralPath $script:PushLockParentsPath -Encoding ascii } catch {}
}
function Get-PushLockLiveParents {
    return @(Get-PushLockParents | Select-Object -Unique | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
}

$script:PushLockMutex = [System.Threading.Mutex]::new($false, 'Local\QuestPushLock')
$owned = $false
try { $owned = $script:PushLockMutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $owned) {
    if ($ParentPid -gt 0) { Set-PushLockParents -Pids (@(Get-PushLockLiveParents) + $ParentPid) }
    . (Join-Path $PSScriptRoot 'lib\QuestLog.ps1')
    Write-QuestLog ("Push-lock: already running{0} - this one exits." -f $(if ($ParentPid -gt 0) { "; it now also runs while PID $ParentPid runs" } else { '' }))
    exit 0
}
# The owner's parents: only this start's (a list left by an earlier watcher is stale).
Set-PushLockParents -Pids $(if ($ParentPid -gt 0) { @($ParentPid) } else { @() })

. (Join-Path $PSScriptRoot 'QuestTools.ps1')
Initialize-QuestToolsFromSettings
$script:Adb = Find-QuestAdbExe
if (-not $script:Adb) { Write-QuestLog 'Push-lock: adb not found - stop.'; exit 2 }

Add-Type -Namespace QuestTools -Name User32 -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true)]
public static extern bool LockWorkStation();
'@

# New lines of the shared Quest log since the last call (from the end of the file at start).
$script:LogOffset = $(try { (Get-Item -LiteralPath $script:QuestLogPath).Length } catch { 0 })
function Read-QuestLogNewLines {
    try {
        $fs = [System.IO.FileStream]::new($script:QuestLogPath, 'Open', 'Read', 'ReadWrite, Delete')
    } catch { return @() }
    try {
        if ($fs.Length -lt $script:LogOffset) { $script:LogOffset = 0 }   # log was cut or replaced
        if ($fs.Length -eq $script:LogOffset) { return @() }
        [void]$fs.Seek($script:LogOffset, 'Begin')
        $sr = [System.IO.StreamReader]::new($fs, [Text.Encoding]::UTF8)
        $text = $sr.ReadToEnd()
        # Keep a trailing partial line for the next call.
        $cut = $text.LastIndexOf("`n")
        if ($cut -lt 0) { return @() }
        $script:LogOffset += [Text.Encoding]::UTF8.GetByteCount($text.Substring(0, $cut + 1))
        return @($text.Substring(0, $cut) -split "`r?`n")
    } finally { $fs.Dispose() }
}

# One `dumpsys vrpowermanager` read (-Text, taken at PC time -At):
#   NotIdle     = `Device idle state: Not idle` now
#   LastNotIdle = PC time of the newest `setActivityMonitorState: Not idle` (idle -> moving), or $null
#   Cause       = what the newest wake/motion event was: 'motion' (idle -> not idle), 'sensor' (the
#                 real sensor saw a face: PROX_ON / don: true), 'prox-wake' (prox_close woke the headset
#                 from standby, real sensor don: false), 'off' (taken off / PROX_OFF), 'idle', or $null
# The event log is newest first, "HH:MM:SS.mmm (N.NNs ago) - text"; lines of one event share the time.
function ConvertFrom-QuestPowerDump {
    param([string] $Text, [DateTime] $At)
    $out = [pscustomobject]@{ NotIdle = $false; LastNotIdle = $null; Cause = $null }
    $groups = [System.Collections.Generic.List[object]]::new()
    $byTime = @{}
    foreach ($l in ($Text -split "`r?`n")) {
        if ($l -match '^\s*Device idle state:\s*Not idle\b') { $out.NotIdle = $true; continue }
        if ($l -notmatch '^\s*(\d\d:\d\d:\d\d\.\d+) \((\d+(?:\.\d+)?)s ago\) - (.*)$') { continue }
        $t = $Matches[1]
        if (-not $byTime.ContainsKey($t)) {
            $g = [pscustomobject]@{ Ago = [double]$Matches[2]; Lines = [System.Collections.Generic.List[string]]::new() }
            $byTime[$t] = $g; $groups.Add($g)
        }
        $byTime[$t].Lines.Add($Matches[3])
    }
    foreach ($g in $groups) {
        $s = $g.Lines -join "`n"
        $cause = $null
        if ($s -match 'setActivityMonitorState: Not idle') {
            $cause = 'motion'
            if (-not $out.LastNotIdle) { $out.LastNotIdle = $At.AddSeconds(-$g.Ago) }
        } elseif ($s -match 'transition from \w+ to HEADSET_MOUNTED') {
            $cause = if ($s -match 'don: true|wakeup event: PROX_ON') { 'sensor' } elseif ($s -match 'prox_close broadcast') { 'prox-wake' } else { 'sensor' }
        } elseif ($s -match 'wakeup event: PROX_ON') {
            $cause = 'sensor'
        } elseif ($s -match 'wakeup event: PROX_OFF|transition from HEADSET_MOUNTED to HEADSET_UNMOUNTED') {
            $cause = 'off'
        } elseif ($s -match 'setActivityMonitorState: Idle') {
            $cause = 'idle'
        }
        if ($cause -and -not $out.Cause) { $out.Cause = $cause }
        if ($out.Cause -and $out.LastNotIdle) { break }
    }
    return $out
}

function Get-QuestPowerState {
    param([string] $DeviceSerial)
    $at = Get-Date
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', 'dumpsys', 'vrpowermanager')
    if ($r.Code -ne 0) { return $null }
    return (ConvertFrom-QuestPowerDump -Text ([string]$r.Out) -At $at)
}

function Invoke-PushLock {
    param([string] $Why)
    if ($DryRun) {
        Write-QuestLog "Push-lock: $Why - would lock the PC (dry run)."
    } elseif ([QuestTools.User32]::LockWorkStation()) {
        Write-QuestLog "Push-lock: $Why - PC locked."
    } else {
        Write-QuestLog ("Push-lock: $Why - LockWorkStation failed (Win32 error {0})." -f [Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
}

$mode = if ($DryRun) { ' (dry run: no lock)' } else { '' }
$until = if ($ParentPid -gt 0) { " (while PID $ParentPid runs)" } else { '' }
Write-QuestLog "Push-lock: watching for URL pushes to the headset$until; locks the PC when the headset is in use at one or starts moving after it$mode."

$armedAt = $null
$statusChecked = $false
$lastConnectTry = [DateTime]::MinValue
$onAdb = $null

while ($true) {
    if ($ParentPid -gt 0) {
        $live = @(Get-PushLockLiveParents)
        if (-not $live.Count) {
            Remove-Item -LiteralPath $script:PushLockParentsPath -Force -ErrorAction SilentlyContinue
            Write-QuestLog 'Push-lock: no session it runs for is left - stop.'
            exit 0
        }
    }
    foreach ($l in (Read-QuestLogNewLines)) {
        if ($l -match '^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) Opened (\S+) in Quest browser') {
            $armedAt = [DateTime]::ParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
            $statusChecked = $false
            Write-QuestLog ("Push-lock: URL push at {0:HH:mm:ss} ({1}) - armed: the PC locks if the headset is in use now, else when it next starts moving." -f $armedAt, $Matches[2])
        }
    }

    if ($armedAt) {
        $dev = Get-OnlineQuestSerial
        if (-not $dev -and ([DateTime]::UtcNow - $lastConnectTry).TotalSeconds -ge 10) {
            $lastConnectTry = [DateTime]::UtcNow
            $dev = Connect-Quest
        }
        if ([bool]$dev -ne $onAdb) {
            $onAdb = [bool]$dev
            Write-QuestLog ($(if ($onAdb) { "Push-lock: headset on adb ($dev)." } else { 'Push-lock: headset not on adb - waiting for it (still armed).' }))
        }
        $st = if ($dev) { Get-QuestPowerState -DeviceSerial $dev } else { $null }
        if ($st -and -not $statusChecked) {
            # The headset as it was at the push: only the first read, and only soon after the push.
            $statusChecked = $true
            $since = [int]((Get-Date) - $armedAt).TotalSeconds
            if ($since -le 30 -and $st.NotIdle -and $st.Cause -notin @('prox-wake', 'off')) {
                $armedAt = $null
                Invoke-PushLock -Why "headset in use at the push (Not idle, last event: $(if ($st.Cause) { $st.Cause } else { 'none' }))"
            } elseif ($since -le 30) {
                $why = if (-not $st.NotIdle) { 'idle' } elseif ($st.Cause -eq 'off') { 'taken off (real sensor)' } else { 'Not idle only because a prox_close woke it' }
                Write-QuestLog "Push-lock: headset $why at the push - waiting for it to start moving."
            }
        }
        if ($armedAt -and $st -and $st.LastNotIdle -and $st.LastNotIdle -gt $armedAt) {
            $moved = $st.LastNotIdle
            $after = [int]($moved - $armedAt).TotalSeconds
            $armedAt = $null
            Invoke-PushLock -Why ("headset started moving at {0:HH:mm:ss}, {1} s after the push" -f $moved, $after)
        }
    }
    Start-Sleep -Seconds $IntervalSec
}
