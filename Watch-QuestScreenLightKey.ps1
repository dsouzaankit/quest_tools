<#
.SYNOPSIS
  Double tap on Ctrl = this PC's screen as a lamp, on / off (Set-QuestScreenLight.ps1).

.DESCRIPTION
  Runs hidden while a session does: Watch-QuestXrLock.ps1, which every session starts, starts it with the
  session's -ParentPid. One per Windows session (named mutex Local\QuestScreenLightKey): a later start adds
  its -ParentPid to the list (%TEMP%\quest-screen-light-key-parents.json) and exits; the watcher stops once
  none of them runs. Without -ParentPid (by hand) it runs until its window is closed.

  Two short taps on either Ctrl, with no other key or mouse button in between (lib\QuestDoubleTapCtrl.cs).
  While sessions run, the lock screen's picture is the white one too (Set-QuestLockPicture.ps1), for the light
  while this PC is locked; yours is put back when the last one ends.
  No key is stored or logged. Windows does not show it keys typed into an app that runs as administrator.

  Log: %TEMP%\loopsegments-quest-lantab.log ("Screen light key:" lines).

.EXAMPLE
  .\Watch-QuestScreenLightKey.ps1 -DryRun    # log the double taps, do not switch the light
#>
#Requires -Version 7
[CmdletBinding()]
param(
    [switch] $DryRun,
    # Run while this process runs (joins a running watcher).
    [int] $ParentPid = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\QuestLog.ps1')

$parentsPath = Join-Path $env:TEMP 'quest-screen-light-key-parents.json'
function Get-LiveParents {
    try { $all = @(Get-Content -LiteralPath $parentsPath -Raw | ConvertFrom-Json) } catch { return @() }
    return @($all | Select-Object -Unique | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
}
# Before the mutex: a watcher about to stop still sees it.
if ($ParentPid -gt 0) { ConvertTo-Json -InputObject @(@(Get-LiveParents) + $ParentPid) -Compress | Set-Content -LiteralPath $parentsPath -Encoding ascii }

$mutex = [System.Threading.Mutex]::new($false, 'Local\QuestScreenLightKey')
try { $owned = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $owned) { Write-QuestLog 'Screen light key: already running.'; exit 0 }

$window = $null; $timer = $null; $picture = $null; $swap = $null; $code = 0
try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -Path (Join-Path $PSScriptRoot 'lib\QuestDoubleTapCtrl.cs') -ReferencedAssemblies System.Windows.Forms, System.Windows.Forms.Primitives, System.ComponentModel.Primitives, Microsoft.Win32.Primitives
    $window = [QuestDoubleTapWindow]::new()

    $shell = New-Object -ComObject WScript.Shell
    $command = '"{0}" -NoProfile -NoLogo -ExecutionPolicy Bypass -File "{1}"' -f (Get-Process -Id $PID).Path, (Join-Path $PSScriptRoot 'Set-QuestScreenLight.ps1')
    $window.add_DoubleTapped({
        try {
            if ($DryRun) { Write-QuestLog 'Screen light key: double tap (dry run).'; return }
            # 7 = minimized, focus kept: a failure waits in the taskbar with its reason.
            [void]$shell.Run($command, 7, $false)
        } catch { Write-QuestLog "Screen light key: $($_.Exception.Message)" }
    })
    if ($ParentPid -gt 0) {
        $timer = [System.Windows.Forms.Timer]::new()
        $timer.Interval = 3000
        $timer.add_Tick({ if (-not @(Get-LiveParents).Count) { [System.Windows.Forms.Application]::ExitThread() } })
        $timer.Start()
    }
    if ($ParentPid -gt 0 -and -not $DryRun) {
        $picture = Join-Path $PSScriptRoot 'Set-QuestLockPicture.ps1'
        $swap = Start-Process -PassThru -FilePath (Get-Process -Id $PID).Path -WindowStyle Hidden -ArgumentList "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$picture`" -State On"
    }
    Write-QuestLog "Screen light key: watching for double-tap Ctrl (PID $PID)."
    [System.Windows.Forms.Application]::Run()
    Write-QuestLog 'Screen light key: no session it runs for is left - stop.'
} catch {
    Write-QuestLog "Screen light key: $($_.Exception.Message)"
    $code = 1
} finally {
    # Before the mutex goes: a watcher starting now must not save the white one as yours.
    if ($picture) {
        if ($swap) { [void]$swap.WaitForExit(30000) }
        & $picture -State Off
    }
    if ($window) { $window.Dispose() }
    if ($timer) { $timer.Dispose() }
    $mutex.ReleaseMutex(); $mutex.Dispose()
}
exit $code
