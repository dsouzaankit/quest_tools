# The iPhone's torch for the setup light, over Bluetooth, also while the phone is locked:
# windows_tools\lib\PhoneTorch.ps1. lib\QuestSetupLight.ps1 starts this, hidden and not waited for, when
# setupLightPhoneTorch is true. This PC's other Bluetooth devices drop out for about 6 s.
#
# The phone's Wi-Fi reset (Loop Segments' windows\quest\PhoneWifiReset.ps1) needs the same iPhone shortcut,
# which is busy while the torch is on. So with -DeviceSerial the headset is asked first whether it reaches the
# phone; if not, a reset is about to follow, and the torch is skipped. The page opened after the reset gives it
# another chance. -DryRun: everything but the phone. -Manual: from the control page's button, which has
# checked the 2 minutes and shows the result.
#Requires -Version 7
param([string] $DeviceSerial = '', [switch] $DryRun, [switch] $Manual)
. (Join-Path $PSScriptRoot 'QuestTools.ps1')

# The phone page's address: the companion's lan_config.json, else phoneLanHost in its settings. $null = none,
# so no phone page is opened and no reset comes.
function Get-QuestTorchPhone {
    param([string] $SettingsPath = (Get-QuestLegacySettingsPath))
    if (-not $SettingsPath) { return $null }
    $lan = Join-Path (Split-Path -Parent $SettingsPath) 'pcloud_web_companion\lan_config.json'
    foreach ($c in (Read-QuestJsonFile -Path $lan), (Read-QuestJsonFile -Path $SettingsPath)) {
        $h = ([string]$c.phoneLanHost).Trim()
        if ($h -match '^\d{1,3}(\.\d{1,3}){3}$') {
            return [pscustomobject]@{ Host = $h; Port = $(if ([int]$c.lanPort -gt 0) { [int]$c.lanPort } else { 8765 }) }
        }
    }
    return $null
}

# '' = go on, else why the torch has to wait.
function Get-QuestTorchBlock {
    param([string] $DeviceSerial, $Phone)
    # On the phone's hotspot nothing resets its Wi-Fi.
    if (-not $DeviceSerial -or -not $Phone -or $Phone.Host -like '172.20.10.*') { return '' }
    if (-not (Get-Command Get-QuestPhoneReach -ErrorAction SilentlyContinue)) { return '' }   # no reset without it either
    switch (Get-QuestPhoneReach -DeviceSerial $DeviceSerial -PhoneHost $Phone.Host -Port $Phone.Port) {
        'unreachable' { return "the Quest does not reach the phone ($($Phone.Host)): its Wi-Fi reset goes first" }
        'unknown' { return 'could not test whether the Quest reaches the phone, and a Wi-Fi reset would go first' }
    }
    return ''   # up, refused, silent: the phone was reached
}

try {
    # At most every 2 minutes: iOS can skip the automation that soon after a run, and a Wi-Fi reset may need it.
    $stamp = $script:QuestTorchStamp
    if (-not $Manual -and (Test-Path -LiteralPath $stamp) -and (Get-Item -LiteralPath $stamp).LastWriteTimeUtc -gt [DateTime]::UtcNow.AddSeconds(-$script:QuestTorchPauseSec)) { exit 0 }

    $lib = $null
    foreach ($r in $env:WINDOWS_TOOLS_REPO, $(if ($env:ALL_SCRIPTS_ROOT) { Join-Path $env:ALL_SCRIPTS_ROOT 'windows_tools' }),
        (Join-Path (Split-Path -Parent $PSScriptRoot) 'windows_tools'), 'P:\all_scripts\windows_tools') {
        if ($r -and (Test-Path -LiteralPath (Join-Path $r 'lib\PhoneTorch.ps1'))) { $lib = Join-Path $r 'lib\PhoneTorch.ps1'; break }
    }
    if (-not $lib) { Write-QuestLog 'Phone torch: windows_tools not found - skipped.'; if ($Manual) { Set-Content -LiteralPath $stamp -Value 'Not lit: windows_tools not found.' -NoNewline }; exit 1 }

    if ($DeviceSerial) {
        Initialize-QuestToolsFromSettings
        $script:Adb = Find-QuestAdbExe
        $settings = Get-QuestLegacySettingsPath
        $reachLib = if ($settings) { Join-Path (Split-Path -Parent $settings) 'quest\PhoneWifiReset.ps1' } else { '' }
        if ($reachLib -and (Test-Path -LiteralPath $reachLib)) { . $reachLib }   # Get-QuestPhoneReach
        $why = Get-QuestTorchBlock -DeviceSerial $DeviceSerial -Phone (Get-QuestTorchPhone)
        if ($why) { Write-QuestLog "Phone torch: skipped - $why."; exit 0 }
    }
    if ($DryRun) { Write-QuestLog 'Phone torch: would light it now (dry run).'; exit 0 }
    . $lib
    # The control page shows this text.
    Set-Content -LiteralPath $stamp -Value 'Asking the phone...' -NoNewline
    $script:TorchLast = ''
    $ok = Invoke-PhoneTorch -Log { param($Message) $script:TorchLast = [string]$Message; Write-QuestLog "Phone torch: $Message" }
    Set-Content -LiteralPath $stamp -Value $(if ($ok) { 'the phone is lighting it.' } else { "Not lit: $script:TorchLast" }) -NoNewline
    exit $(if ($ok) { 0 } else { 1 })
} catch {
    Write-QuestLog "Phone torch: $($_.Exception.Message)"
    if ($Manual) { try { Set-Content -LiteralPath $script:QuestTorchStamp -Value "Not lit: $($_.Exception.Message)" -NoNewline } catch {} }
    exit 1
}
