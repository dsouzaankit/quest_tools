# quest_tools: light the room with this PC's screen while tabs are opened on the headset. Dot-sourced
# by QuestTools.ps1; needs QuestSettings.ps1, QuestAdb.ps1, QuestPc.ps1, Write-QuestLog.
#
# In the dark the headset can lose tracking. Made for browser windows in odd places, which turned out to have
# other causes, in a lit room too (README, Setup light); the light has not been seen to help yet.
# Open-QuestPage and Open-QuestControlPage call Start-QuestSetupLight before they touch Quest Browser
# and Stop-QuestSetupLight after: full brightness and a white page on this PC (Show-QuestSetupLight.ps1),
# only while the headset is worn and says the room is too dark (Test-QuestTooDark).
#
# Each opening process holds a lease file, %TEMP%\quest-setup-light\<pid>.lease (UTC ticks when it
# ends). The light is on while any lease runs, so pages opened one after the other by different
# processes share one light. Nothing here ever throws or stops a page from opening.
#
# By hand (the control page's Room light tile, whatever the settings say): Set-QuestManualLight,
# Start-QuestManualTorch, Get-QuestLightStatus. Its lease is manual.lease.

$script:QuestSetupLightDir = Join-Path $env:TEMP 'quest-setup-light'
$script:QuestSetupLightDepth = 0      # nested opens in this process (Open-QuestPage -> Open-QuestControlPage)
$script:QuestSetupLightHeld = $false
$script:QuestSetupLightMaxSec = 120   # a lease never released (its process was killed) ends by itself
$script:QuestSetupLightGraceSec = 15  # stays on after a page, for the next one of the same start
$script:QuestManualLightMaxSec = 600  # switched on by hand and forgotten: goes off by itself
$script:QuestTorchStamp = Join-Path $env:TEMP 'quest-phone-torch.txt'   # Invoke-QuestPhoneTorch.ps1: time = last run, text = its result
$script:QuestTorchPauseSec = 120

# Too dark for the headset's tracking right now? Its tracking service logs "Images too dark" (tag
# Tracking) about every 3 s while the room is dark, and stops within seconds of light. Recorded
# 2026-12-25 on a Quest 3; not a documented interface, so a headset update may change it (then this is
# always $false: no light). Two or more lines in the last 15 s: a single one also turns up in dim light.
function Test-QuestTooDark {
    param([string] $DeviceSerial)
    # The start time is worked out on the headset: its clock and time zone differ from this PC's.
    $cmd = 'logcat -d -b main -T "$(date -d @$(($(date +%s)-15)) +''%m-%d %H:%M:%S.000'')" -s Tracking:W'
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', $cmd)
    if ($r.Code -ne 0) { return $false }
    return ([regex]::Matches([string]$r.Out, 'Images too dark').Count -ge 2)
}

function Set-QuestSetupLightLease {
    param([int] $Seconds)
    [void](New-Item -ItemType Directory -Force -Path $script:QuestSetupLightDir -ErrorAction Stop)
    Set-Content -LiteralPath (Join-Path $script:QuestSetupLightDir "$PID.lease") -NoNewline -Encoding ascii -ErrorAction Stop `
        -Value ([DateTime]::UtcNow.AddSeconds($Seconds).Ticks)
}

# The iPhone's torch too, when setupLightPhoneTorch is true (Invoke-QuestPhoneTorch.ps1). Not waited
# for: it takes some seconds, and the phone may not be there.
function Start-QuestPhoneTorch {
    param([string] $DeviceSerial = '')
    if (-not (Get-QuestToolsSettings).setupLightPhoneTorch) { return }
    $pwsh = Get-QuestPwshExe
    if (-not $pwsh) { return }
    $script = Join-Path (Split-Path -Parent $PSScriptRoot) 'Invoke-QuestPhoneTorch.ps1'
    $line = "-NoProfile -NoLogo -NonInteractive -ExecutionPolicy Bypass -File `"$script`""
    if ($DeviceSerial) { $line += " -DeviceSerial `"$DeviceSerial`"" }
    Start-Process -FilePath $pwsh -WindowStyle Hidden -ErrorAction Stop -ArgumentList $line
}

# -Force: skip the setting, worn and dark checks (testing without a headset).
function Start-QuestSetupLight {
    param([string] $DeviceSerial = '', [switch] $Force)
    $script:QuestSetupLightDepth++
    if ($script:QuestSetupLightDepth -gt 1) { return }
    try {
        if (-not $Force) {
            $s = Get-QuestToolsSettings
            if (-not $s.setupLight) { return }
            if (-not (Test-QuestHeadsetWorn -DeviceSerial $DeviceSerial)) { return }
            if (-not (Test-QuestTooDark -DeviceSerial $DeviceSerial)) { return }
        }
        Set-QuestSetupLightLease -Seconds $script:QuestSetupLightMaxSec
        $script:QuestSetupLightHeld = $true
        $on = Join-Path $script:QuestSetupLightDir 'on'
        # Already on, or a crash left the marker: the helper started here sorts it out (single instance).
        $running = $false
        $m = $null
        if ([System.Threading.Mutex]::TryOpenExisting('Local\QuestToolsSetupLight', [ref]$m)) { $running = $true; $m.Dispose() }
        if (-not $running) {
            Remove-Item -LiteralPath $on -Force -ErrorAction SilentlyContinue
            $pwsh = Get-QuestPwshExe
            if (-not $pwsh) { return }
            $script = Join-Path (Split-Path -Parent $PSScriptRoot) 'Show-QuestSetupLight.ps1'
            # Start-Process -WindowStyle (ShellExecute) hands down no handles: a caller reading this
            # process's output does not wait for the light to go off.
            Start-Process -FilePath $pwsh -WindowStyle Hidden -ErrorAction Stop `
                -ArgumentList "-NoProfile -NoLogo -NonInteractive -STA -ExecutionPolicy Bypass -File `"$script`""
            Start-QuestPhoneTorch -DeviceSerial $DeviceSerial
        }
        for ($i = 0; $i -lt 25 -and -not (Test-Path -LiteralPath $on); $i++) { Start-Sleep -Milliseconds 200 }
    } catch { Write-QuestLog "Setup light: $($_.Exception.Message)" }
}

function Stop-QuestSetupLight {
    if ($script:QuestSetupLightDepth -gt 0) { $script:QuestSetupLightDepth-- }
    if ($script:QuestSetupLightDepth -gt 0 -or -not $script:QuestSetupLightHeld) { return }
    $script:QuestSetupLightHeld = $false
    try { Set-QuestSetupLightLease -Seconds $script:QuestSetupLightGraceSec } catch {}
}

# Really showing now (not only started, or clicked away).
function Test-QuestLightShowing {
    try {
        $v = ([IO.File]::ReadAllText((Join-Path $script:QuestSetupLightDir 'on'))).Trim()
        return ($v -match '^\d+$' -and $null -ne (Get-Process -Id ([int]$v) -ErrorAction SilentlyContinue))
    } catch { return $false }
}

# Off ends every lease, the pages' own ones too. '' = done, else why not.
function Set-QuestManualLight {
    param([Parameter(Mandatory)] [bool] $On)
    if (-not $On) {
        Remove-Item -Path (Join-Path $script:QuestSetupLightDir '*.lease') -Force -ErrorAction SilentlyContinue
        return ''
    }
    # Behind the lock screen nobody would see it.
    $session = (Get-Process -Id $PID).SessionId
    if (@(Get-Process -Name LogonUI -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session }).Count) { return 'This PC is locked.' }
    $pwsh = Get-QuestPwshExe
    if (-not $pwsh) { return 'PowerShell 7 not found.' }
    [void](New-Item -ItemType Directory -Force -Path $script:QuestSetupLightDir)
    Set-Content -LiteralPath (Join-Path $script:QuestSetupLightDir 'manual.lease') -NoNewline -Encoding ascii `
        -Value ([DateTime]::UtcNow.AddSeconds($script:QuestManualLightMaxSec).Ticks)
    if (Test-QuestLightShowing) { return '' }
    # One that is just ending still holds the mutex: the new one waits for it.
    $script = Join-Path (Split-Path -Parent $PSScriptRoot) 'Show-QuestSetupLight.ps1'
    Start-Process -FilePath $pwsh -WindowStyle Hidden `
        -ArgumentList "-NoProfile -NoLogo -NonInteractive -STA -ExecutionPolicy Bypass -File `"$script`""
    return ''
}

function Start-QuestManualTorch {
    $wait = (Get-QuestLightStatus).torchWaitSec
    if ($wait -gt 0) { return "The torch was asked for a moment ago: try again in $wait s." }
    $pwsh = Get-QuestPwshExe
    if (-not $pwsh) { return 'PowerShell 7 not found.' }
    # Now, not in the script: two quick taps would both get through.
    Set-Content -LiteralPath $script:QuestTorchStamp -Value 'Asking the phone...' -NoNewline
    $script = Join-Path (Split-Path -Parent $PSScriptRoot) 'Invoke-QuestPhoneTorch.ps1'
    Start-Process -FilePath $pwsh -WindowStyle Hidden -ArgumentList "-NoProfile -NoLogo -NonInteractive -ExecutionPolicy Bypass -File `"$script`" -Manual"
    return ''
}

function Get-QuestLightStatus {
    $wait = 0; $text = ''
    try {
        $f = Get-Item -LiteralPath $script:QuestTorchStamp -ErrorAction Stop
        $wait = [int][Math]::Max(0, [Math]::Ceiling($script:QuestTorchPauseSec - ([DateTime]::UtcNow - $f.LastWriteTimeUtc).TotalSeconds))
        if ($wait -gt 0) { $text = ([IO.File]::ReadAllText($f.FullName)).Trim() }
    } catch {}
    return [ordered]@{ screenOn = (Test-QuestLightShowing); torchWaitSec = $wait; torchResult = $text }
}
