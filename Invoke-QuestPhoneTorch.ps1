# The iPhone's torch, over Bluetooth, also while the phone is locked: windows_tools\lib\PhoneTorch.ps1. The
# control page's Phone torch button starts this, hidden (Start-QuestPhoneTorch, lib\QuestRoomLight.ps1), and
# shows the result it leaves in %TEMP%\quest-phone-torch.txt. This PC's other Bluetooth devices drop out for
# about 6 s. Skipped while a Wi-Fi reset of the phone uses the same iPhone shortcut.
#Requires -Version 7
. (Join-Path $PSScriptRoot 'QuestTools.ps1')

function Set-QuestTorchResult { param([string] $Text) try { Set-Content -LiteralPath $script:QuestTorchStamp -Value $Text -NoNewline } catch {} }

try {
    $lib = $null
    foreach ($r in $env:WINDOWS_TOOLS_REPO, $(if ($env:ALL_SCRIPTS_ROOT) { Join-Path $env:ALL_SCRIPTS_ROOT 'windows_tools' }),
        (Join-Path (Split-Path -Parent $PSScriptRoot) 'windows_tools')) {
        if ($r -and (Test-Path -LiteralPath (Join-Path $r 'lib\PhoneTorch.ps1'))) { $lib = Join-Path $r 'lib\PhoneTorch.ps1'; break }
    }
    if (-not $lib) { throw 'windows_tools not found (put it next to quest_tools, or set WINDOWS_TOOLS_REPO).' }
    . $lib
    Set-QuestTorchResult 'Asking the phone...'
    $script:TorchLast = ''
    $ok = Invoke-PhoneTorch -Log { param($Message) $script:TorchLast = [string]$Message; Write-QuestLog "Phone torch: $Message" }
    Set-QuestTorchResult $(if ($ok) { 'the phone is lighting it.' } else { "Not lit: $script:TorchLast" })
    exit $(if ($ok) { 0 } else { 1 })
} catch {
    Write-QuestLog "Phone torch: $($_.Exception.Message)"
    Set-QuestTorchResult "Not lit: $($_.Exception.Message)"
    exit 1
}
