<#
.SYNOPSIS
  Lock this PC's screen when one of our pages enters VR / AR on the Quest (Enter VR / Enter AR).

.DESCRIPTION
  Every few seconds it reads the headset's `dumpsys vrfocus` Immersive App History over adb. A new
  newest entry for Quest Browser means a page entered an immersive WebXR session (plain browsing is a
  panel and does not change the immersive app). It then asks Quest Browser over DevTools whether one
  of our registered pages (Get-QuestRegisteredOrigins: the Loop Segments LAN / xr page,
  3d_playlist_local's XR page) has its A-Frame scene in vr-mode or ar-mode, and locks the PC
  (LockWorkStation) if so. Another site's WebXR does not lock; DevTools unreachable = lock anyway.
  Nothing here reads the proximity sensor, headset motion or input.

  - Each Enter VR / AR locks once; leaving VR and entering again locks again.
  - The first read after the script starts only sets the baseline (a session already running does
    not lock). Off adb, it keeps the last entry seen, so an Enter VR made meanwhile is caught once
    the headset is back.

  On / off: quest_tools setting lockPcOnXrEnter (default true; legacy questLockPcOnXrEnter in
  loop-segments-windows.json). Off at start = the script exits; re-read on every loop, so turning it
  off later stops locking at once.

  One watcher per Windows session (named mutex Local\QuestXrLock). Started by a session with
  -ParentPid N (the Loop Segments companion, a 3d_playlist_local workflow): if a watcher already runs,
  N joins its parent list (%TEMP%\quest-xr-lock-parents.json) and this one exits; the watcher stops
  once none of its parents runs any more. Without -ParentPid (by hand) it runs until Ctrl+C.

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
    # Log the lock instead of locking.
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

if (-not (Test-XrLockOn)) {
    Write-QuestLog 'XR-lock: off (lockPcOnXrEnter=false) - not started.'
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

# Is one of our registered pages in Quest Browser in an A-Frame VR / AR session?
# 'yes' / 'no' / 'unknown' (DevTools unreachable, nothing registered, or no tab answered).
function Test-QuestOurPageInXr {
    param([string] $DeviceSerial)
    if (-not (Open-QuestDevTools -DeviceSerial $DeviceSerial)) { return 'unknown' }
    try {
        $ours = @(Get-QuestRegisteredOrigins)
        $tabs = @(Get-QuestTabs | Where-Object { $o = ConvertTo-QuestOrigin -Url ([string]$_.url); $o -and ($ours -contains $o) })
        if (-not $tabs.Count) { return $(if ($ours.Count) { 'no' } else { 'unknown' }) }
        $js = '(function(){var s=document.querySelector("a-scene");return !!(s&&s.is&&(s.is("vr-mode")||s.is("ar-mode")));})()'
        $answered = $false
        foreach ($t in $tabs) {
            try {
                if (Invoke-QuestEval -Tab $t -Expression $js -TimeoutSec 6) { return 'yes' }
                $answered = $true
            } catch {}
        }
        return $(if ($answered) { 'no' } else { 'unknown' })
    } finally { Close-QuestDevTools }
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

while ($true) {
    if ($ParentPid -gt 0) {
        if (-not @(Get-XrLockLiveParents).Count) {
            Remove-Item -LiteralPath $script:XrLockParentsPath -Force -ErrorAction SilentlyContinue
            Write-QuestLog 'XR-lock: no session it runs for is left - stop.'
            exit 0
        }
    }
    if (Test-XrLockOn) {
        $dev = Get-OnlineQuestSerial
        if ([bool]$dev -ne $onAdb) {
            $onAdb = [bool]$dev
            Write-QuestLog ($(if ($onAdb) { "XR-lock: headset on adb ($dev)." } else { 'XR-lock: headset not on adb - waiting for it.' }))
        }
        $im = if ($dev) { Get-QuestImmersiveNewest -DeviceSerial $dev } else { $null }
        if ($im) {
            if ($null -eq $seen) {
                $seen = $im.Line
            } elseif ($im.Line -ne $seen) {
                $seen = $im.Line
                if ($im.Package -eq $script:QtBrowserPackage) {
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
    } else { $seen = $null }
    Start-Sleep -Seconds $IntervalSec
}
