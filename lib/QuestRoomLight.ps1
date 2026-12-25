# quest_tools: light for a dark room, only by hand: the control page's Room light tile
# (QuestControlHost.ps1), Set-QuestScreenLight.ps1 and Set-QuestPhoneTorch.ps1. Dot-sourced by QuestTools.ps1;
# needs QuestPc.ps1.
#
#   Set-QuestRoomLight -On $true | $false    this PC's screen: white page, full brightness (Show-QuestRoomLight.ps1)
#   Start-QuestPhoneTorch                    the iPhone's torch (Invoke-QuestPhoneTorch.ps1)
#   Get-QuestRoomLightStatus                 what the tile shows
#
# The screen is on while %TEMP%\quest-room-light\lease (UTC ticks when it ends) runs.

$script:QuestRoomLightDir = Join-Path $env:TEMP 'quest-room-light'
$script:QuestRoomLightLease = Join-Path $script:QuestRoomLightDir 'lease'
$script:QuestRoomLightMaxSec = 600  # forgotten: goes off by itself
$script:QuestTorchStamp = Join-Path $env:TEMP 'quest-phone-torch.txt'   # time = last torch, text = its result
# iOS can skip the automation that soon after a run, and a Wi-Fi reset of the phone may need it.
$script:QuestTorchPauseSec = 120

# Really showing now, not only started.
function Test-QuestRoomLightShowing {
    try {
        $v = ([IO.File]::ReadAllText((Join-Path $script:QuestRoomLightDir 'on'))).Trim()
        return ($v -match '^\d+$' -and $null -ne (Get-Process -Id ([int]$v) -ErrorAction SilentlyContinue))
    } catch { return $false }
}

# '' = done, else why not.
function Set-QuestRoomLight {
    param([Parameter(Mandatory)] [bool] $On)
    if (-not $On) {
        Remove-Item -LiteralPath $script:QuestRoomLightLease -Force -ErrorAction SilentlyContinue
        return ''
    }
    # Behind the lock screen nobody would see it.
    $session = (Get-Process -Id $PID).SessionId
    if (@(Get-Process -Name LogonUI -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session }).Count) { return 'This PC is locked.' }
    $pwsh = Get-QuestPwshExe
    if (-not $pwsh) { return 'PowerShell 7 not found.' }
    [void](New-Item -ItemType Directory -Force -Path $script:QuestRoomLightDir)
    Set-Content -LiteralPath $script:QuestRoomLightLease -NoNewline -Encoding ascii -Value ([DateTime]::UtcNow.AddSeconds($script:QuestRoomLightMaxSec).Ticks)
    # Always: a light that is just ending is replaced; with one that stays, the new process gives up.
    $script = Join-Path (Split-Path -Parent $PSScriptRoot) 'Show-QuestRoomLight.ps1'
    Start-Process -FilePath $pwsh -WindowStyle Hidden `
        -ArgumentList "-NoProfile -NoLogo -NonInteractive -STA -ExecutionPolicy Bypass -File `"$script`""
    return ''
}

# '' = asked, else why not. The result comes later, in Get-QuestRoomLightStatus.
function Start-QuestPhoneTorch {
    $wait = (Get-QuestRoomLightStatus).torchWaitSec
    if ($wait -gt 0) { return "The torch was asked for a moment ago: try again in $wait s." }
    $pwsh = Get-QuestPwshExe
    if (-not $pwsh) { return 'PowerShell 7 not found.' }
    # Now, not in the script: two quick taps would both get through.
    Set-Content -LiteralPath $script:QuestTorchStamp -Value 'Asking the phone...' -NoNewline
    $script = Join-Path (Split-Path -Parent $PSScriptRoot) 'Invoke-QuestPhoneTorch.ps1'
    Start-Process -FilePath $pwsh -WindowStyle Hidden -ArgumentList "-NoProfile -NoLogo -NonInteractive -ExecutionPolicy Bypass -File `"$script`""
    return ''
}

function Get-QuestRoomLightStatus {
    $wait = 0; $text = ''
    try {
        $f = Get-Item -LiteralPath $script:QuestTorchStamp -ErrorAction Stop
        $wait = [int][Math]::Max(0, [Math]::Ceiling($script:QuestTorchPauseSec - ([DateTime]::UtcNow - $f.LastWriteTimeUtc).TotalSeconds))
        if ($wait -gt 0) { $text = ([IO.File]::ReadAllText($f.FullName)).Trim() }
    } catch {}
    return [ordered]@{ screenOn = (Test-QuestRoomLightShowing); torchWaitSec = $wait; torchResult = $text }
}
