<#
.SYNOPSIS
  Lock this PC's screen the first time the Quest headset starts moving after a URL push to it.

.DESCRIPTION
  A URL push (Open on Quest, 3d_playlist_local's Push to Quest: anything that goes through
  quest_tools' Open-QuestPage) logs `Opened <url> in Quest browser ...` to the shared Quest log.
  Each such line arms the lock. While armed, the script reads the headset's `dumpsys vrpowermanager`
  every few seconds; the first `setActivityMonitorState: Not idle` logged after the push (the headset
  going from idle to moving: picked up or put on) locks the PC (LockWorkStation) and disarms. The
  next push arms it again.

  Why this signal: while keep-awake holds the proximity sensor off, the headset reads mounted even on
  the desk, the real sensor is not logged, and adb gets no live IMU readings (README, Lock the PC
  after a push). The idle -> not idle event is the IMU, through the power manager. A prox_close wake
  does not log it, so keep-awake waking the headset does not lock.

  Limits:
  - The headset has to be idle (still for about a minute) to log the event. Already moving at the
    push (e.g. you are wearing it): the lock comes the next time it goes from idle to moving.
  - Armed until that event, however long it takes. Bumping the headset counts as moving.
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

# PC time of the newest `setActivityMonitorState: Not idle` in the headset's power manager log
# (newest first, each line "(N.NNs ago)"), or $null.
function Get-QuestLastNotIdleTime {
    param([string] $DeviceSerial)
    $at = Get-Date
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', 'dumpsys', 'vrpowermanager')
    if ($r.Code -ne 0) { return $null }
    foreach ($l in ([string]$r.Out -split "`r?`n")) {
        if ($l -match '\((\d+(?:\.\d+)?)s ago\) - setActivityMonitorState: Not idle') {
            return $at.AddSeconds(-[double]$Matches[1])
        }
    }
    return $null
}

$mode = if ($DryRun) { ' (dry run: no lock)' } else { '' }
$until = if ($ParentPid -gt 0) { " (while PID $ParentPid runs)" } else { '' }
Write-QuestLog "Push-lock: watching for URL pushes to the headset$until; locks the PC when the headset starts moving after one$mode."

$armedAt = $null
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
            Write-QuestLog ("Push-lock: URL push at {0:HH:mm:ss} ({1}) - armed: the PC locks when the headset next starts moving." -f $armedAt, $Matches[2])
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
        $moved = if ($dev) { Get-QuestLastNotIdleTime -DeviceSerial $dev } else { $null }
        if ($moved -and $moved -gt $armedAt) {
            $after = [int]($moved - $armedAt).TotalSeconds
            $armedAt = $null
            if ($DryRun) {
                Write-QuestLog ("Push-lock: headset started moving at {0:HH:mm:ss}, {1} s after the push - would lock the PC (dry run)." -f $moved, $after)
            } elseif ([QuestTools.User32]::LockWorkStation()) {
                Write-QuestLog ("Push-lock: headset started moving at {0:HH:mm:ss}, {1} s after the push - PC locked." -f $moved, $after)
            } else {
                Write-QuestLog ("Push-lock: headset started moving - LockWorkStation failed (Win32 error {0})." -f [Runtime.InteropServices.Marshal]::GetLastWin32Error())
            }
        }
    }
    Start-Sleep -Seconds $IntervalSec
}
