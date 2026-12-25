<#
.SYNOPSIS
  This PC's screen as a lamp for a dark room: white page at full brightness, on or off.

.DESCRIPTION
  Run it with no arguments (for example right-click > Run with PowerShell): on when it is off, off when it is
  on. The same light as the Quest control page's "Laptop screen" button; each switches the other's off. It
  also goes off on a click on the white page, when the PC is locked (unless the white lock screen
  picture is set), and after 10 min. README, "Room light".

  Exit codes: 0 done, 1 not done (the reason is shown).
  Log: %TEMP%\loopsegments-quest-lantab.log

.EXAMPLE
  .\Set-QuestScreenLight.ps1

.EXAMPLE
  .\Set-QuestScreenLight.ps1 -State Off
#>
[CmdletBinding()]
param(
    [ValidateSet('On', 'Off', 'Toggle')] [string] $State = 'Toggle',
    # Not done: exit straight away instead of waiting for Enter (for scripts).
    [switch] $NoWait
)

# Run with PowerShell starts Windows PowerShell 5.1.
if ($PSVersionTable.PSVersion.Major -lt 7) {
    $a = @('-NoProfile', '-NoLogo', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '-State', $State)
    if ($NoWait) { $a += '-NoWait' }
    & pwsh.exe @a
    exit $LASTEXITCODE
}
. (Join-Path $PSScriptRoot 'QuestTools.ps1')

$on = if ($State -eq 'Toggle') { -not (Test-QuestRoomLightShowing) } else { $State -eq 'On' }
$why = try { Set-QuestRoomLight -On $on } catch { $_.Exception.Message }
if (-not $why) {
    # Not done before the page shows, or is gone and the brightness is back.
    for ($i = 0; $i -lt 40 -and (Test-QuestRoomLightShowing) -ne $on; $i++) { Start-Sleep -Milliseconds 250 }
    if ((Test-QuestRoomLightShowing) -ne $on) { $why = 'The screen did not change (see the log).' }
}
if (-not $why) {
    Write-Host "Screen light: $(if ($on) { 'on. Click the white page to close it.' } else { 'off.' })" -ForegroundColor Green
    exit 0
}
Write-Host "ERROR: $why" -ForegroundColor Red
Write-Host "Log: $script:QuestLogPath" -ForegroundColor DarkGray
if (-not $NoWait) { [void](Read-Host 'Press Enter to close') }
exit 1
