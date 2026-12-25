<#
.SYNOPSIS
  Light the iPhone's torch, also while the phone is locked.

.DESCRIPTION
  Run it with no arguments (for example right-click > Run with PowerShell). The same as the Quest control page's
  "Phone torch" button: once in 2 minutes; the torch goes off by itself (the iPhone shortcut's Wait step), and
  this PC's Bluetooth drops out for a few seconds. Shows whether the phone answered. README, "Room light".

  Exit codes: 0 the phone is lighting it, 1 not lit (the reason is shown).
  Log: %TEMP%\loopsegments-quest-lantab.log

.EXAMPLE
  .\Set-QuestPhoneTorch.ps1
#>
[CmdletBinding()]
param(
    # Exit straight away instead of waiting for Enter (for scripts).
    [switch] $NoWait
)

# Run with PowerShell starts Windows PowerShell 5.1.
if ($PSVersionTable.PSVersion.Major -lt 7) {
    $a = @('-NoProfile', '-NoLogo', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
    if ($NoWait) { $a += '-NoWait' }
    & pwsh.exe @a
    exit $LASTEXITCODE
}
. (Join-Path $PSScriptRoot 'QuestTools.ps1')

$result = try { Start-QuestPhoneTorch } catch { $_.Exception.Message }
$ok = $false
if (-not $result) {
    Write-Host 'Phone torch: asking the phone (up to a minute)...' -ForegroundColor Cyan
    $until = [DateTime]::UtcNow.AddSeconds(90)
    do {
        Start-Sleep -Milliseconds 500
        $result = (Get-QuestRoomLightStatus).torchResult
    } while ((-not $result -or $result -like 'Asking*') -and [DateTime]::UtcNow -lt $until)
    if ($result -like 'Asking*') { $result = 'No result (see the log).' }
    $ok = $result -and $result -notlike 'Not lit*' -and $result -notlike 'No result*'
}
if ($ok) { Write-Host "Phone torch: $result" -ForegroundColor Green }
else {
    Write-Host "ERROR: $result" -ForegroundColor Red
    Write-Host "Log: $script:QuestLogPath" -ForegroundColor DarkGray
}
if (-not $NoWait) { [void](Read-Host 'Press Enter to close') }
exit $(if ($ok) { 0 } else { 1 })
