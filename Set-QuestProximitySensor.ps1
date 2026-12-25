<#
.SYNOPSIS
  Turn the Quest headset's proximity sensor off (stays awake) or on (sleeps when taken off), over adb.

.DESCRIPTION
  Run it with no arguments to flip the sensor: it shows what it did and the sensor's final state
  (or the error) and waits for Enter (-NoWait skips that).

  Off = `am broadcast -a com.oculus.vrpowermanager.prox_close`: the headset acts as if worn, so it
  does not sleep (and stays on adb) when you take it off. On = `...automation_disable`: the real
  sensor is used again. Toggle (the default) flips whichever it is now. Checked against
  `dumpsys vrpowermanager` (Virtual proximity state CLOSE = held off, DISABLED = sensor on). A
  headset reboot also turns the sensor back on. While the sensor is off, the headset shows a
  "Proximity sensor OFF" notification and opens the notifications list (bell) to show it for 20 s
  (the script waits); turning the sensor on removes the notification.

  Runs Invoke-QuestHeadset.ps1 (-DisableProximity / -EnableProximity / -ToggleProximity). A running
  keep-awake session (-KeepAwakeSession) switches the sensor off again within ~20 s after you turn it on.

  First gets the headset on adb (Connect-QuestUsbOrWifi.ps1). Not there yet: it looks over Wi-Fi - this
  network, then this PC's other saved ones in range (Find-QuestWifiNetwork.ps1; -NoNetworkCycle skips
  those), then retries for up to -WaitSec (default 120 s) - and asks you to plug in a USB cable meanwhile. As soon
  as the headset is on USB, it is connected over Wi-Fi too (wireless debugging must be on, see
  adb-auto-enable in README.md) and you are told the cable can be unplugged. If that fails, the reason
  is shown and the sensor is changed over USB.

  Loop Segments' windows\quest\Set-LoopSegmentsQuestProximitySensor.ps1 runs this after moving the PC onto the
  phone's network.

  Exit codes: 0 done, 1 headset not on adb, 2 no adb, 3 the headset did not take the change.
  Log: %TEMP%\loopsegments-quest-lantab.log

.EXAMPLE
  .\Set-QuestProximitySensor.ps1                 # Toggle, then wait for Enter

.EXAMPLE
  .\Set-QuestProximitySensor.ps1 -State Off -NoWait
#>
[CmdletBinding()]
param(
    [ValidateSet('On', 'Off', 'Toggle')] [string] $State = 'Toggle',
    # Exit straight away instead of waiting for Enter (for scripts).
    [switch] $NoWait,
    # Headset not on adb: keep trying for this many seconds. 0 = no retries.
    [int] $WaitSec = 120,
    # Do not try this PC's other saved Wi-Fi networks when the headset is not on this one (for
    # callers that need the PC to stay on its network, e.g. Loop Segments on the phone's LAN).
    [switch] $NoNetworkCycle
)

. (Join-Path $PSScriptRoot 'QuestWrapperCommon.ps1')

$switch = @{ On = '-EnableProximity'; Off = '-DisableProximity'; Toggle = '-ToggleProximity' }[$State]
Write-Host "Quest proximity sensor: $($State.ToLowerInvariant())..." -ForegroundColor Cyan

# Get it on adb first, output straight to this window (no capture: it can take minutes and asks for USB).
$connectArgs = @('-WaitSec', "$WaitSec")
if ($NoNetworkCycle) { $connectArgs += '-NoNetworkCycle' }
& (Get-Process -Id $PID).Path -NoProfile -NoLogo -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Connect-QuestUsbOrWifi.ps1') @connectArgs | Out-Host
$connectCode = $LASTEXITCODE
if ($connectCode -ne 0) { Exit-QuestWrapper -Code $connectCode -WaitSec $WaitSec -NoWait:$NoWait -FailedText 'Could not connect to the headset.' }

# The Quest script prints "[quest] Proximity: ... now 'CLOSE'" (or an error line).
$r = Invoke-QuestWrapperScript -Script $script:QuestHeadsetScript -Arguments @($switch, '-SkipWifiFromUsb') -WaitSec ([Math]::Min($WaitSec, 30))
if ($r.Code -eq 0) {
    $now = $null
    foreach ($l in $r.Out) { if ($l -match "now '(\w+)'") { $now = $Matches[1] } }
    switch ($now) {
        'CLOSE' { Write-Host 'Sensor is OFF: the headset stays awake (and on adb) when you take it off.' -ForegroundColor Green }
        'DISABLED' { Write-Host 'Sensor is ON: the headset sleeps again when you take it off.' -ForegroundColor Green }
        default { Write-Host "Done (virtual proximity state: $(if ($now) { $now } else { 'unknown' }))." -ForegroundColor Green }
    }
}
Exit-QuestWrapper -Code $r.Code -WaitSec $WaitSec -NoWait:$NoWait -FailedText 'The headset did not take the change (see the lines above).'
