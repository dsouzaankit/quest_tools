# quest_tools: light the room with this PC's screen while tabs are opened on the headset. Dot-sourced
# by QuestTools.ps1; needs QuestSettings.ps1, QuestAdb.ps1, QuestPc.ps1, Write-QuestLog.
#
# In the dark the headset loses tracking, and Horizon OS then puts browser windows in odd places. So
# Open-QuestPage and Open-QuestControlPage call Start-QuestSetupLight before they touch Quest Browser
# and Stop-QuestSetupLight after: full brightness and a white page on this PC (Show-QuestSetupLight.ps1),
# only while the headset is worn and says the room is too dark (Test-QuestTooDark).
#
# Each opening process holds a lease file, %TEMP%\quest-setup-light\<pid>.lease (UTC ticks when it
# ends). The light is on while any lease runs, so pages opened one after the other by different
# processes share one light. Nothing here ever throws or stops a page from opening.

$script:QuestSetupLightDir = Join-Path $env:TEMP 'quest-setup-light'
$script:QuestSetupLightDepth = 0      # nested opens in this process (Open-QuestPage -> Open-QuestControlPage)
$script:QuestSetupLightHeld = $false
$script:QuestSetupLightMaxSec = 120   # a lease never released (its process was killed) ends by itself
$script:QuestSetupLightGraceSec = 15  # stays on after a page, for the next one of the same start
$script:QuestSetupLightSettleSec = 7  # no tracking complaint for this long (they come every ~3 s) = tracking is back
$script:QuestSetupLightSettleMaxSec = 20   # then open anyway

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

# How often the headset's tracking complained in the last -Seconds: too dark, or its position is a
# guess. -1 = could not ask.
function Get-QuestTrackingComplaints {
    param([string] $DeviceSerial, [int] $Seconds)
    $cmd = 'logcat -d -b main -T "$(date -d @$(($(date +%s)-' + $Seconds + ')) +''%m-%d %H:%M:%S.000'')" -s Tracking:I'
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', $cmd)
    if ($r.Code -ne 0) { return -1 }
    return [regex]::Matches([string]$r.Out, 'Images too dark|Bad tracking while').Count
}

# The light has just come on: let the headset find its position before Quest Browser opens a window.
# On 2026-12-25 the window opened in the same second as the light, too early for the light to help.
function Wait-QuestTrackingSettled {
    param([string] $DeviceSerial)
    $on = Join-Path $script:QuestSetupLightDir 'on'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $script:QuestSetupLightSettleMaxSec) {
        if (-not (Test-Path -LiteralPath $on)) { Write-QuestLog 'Setup light: went off - opening without waiting for tracking.'; return }
        $n = Get-QuestTrackingComplaints -DeviceSerial $DeviceSerial -Seconds $script:QuestSetupLightSettleSec
        if ($n -lt 0) { Write-QuestLog 'Setup light: could not ask the headset about its tracking - opening now.'; return }
        if ($n -eq 0) { Write-QuestLog "Setup light: tracking settled after $([int]$sw.Elapsed.TotalSeconds) s - opening now."; return }
        Start-Sleep -Milliseconds 700
    }
    Write-QuestLog "Setup light: still too dark for the headset after $([int]$sw.Elapsed.TotalSeconds) s - opening anyway."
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
        # Only by the open that turned it on: if the light is not enough, the next pages need not wait too.
        if (-not $running -and -not $Force -and (Test-Path -LiteralPath $on)) {
            Wait-QuestTrackingSettled -DeviceSerial $DeviceSerial
            Set-QuestSetupLightLease -Seconds $script:QuestSetupLightMaxSec
        }
    } catch { Write-QuestLog "Setup light: $($_.Exception.Message)" }
}

function Stop-QuestSetupLight {
    if ($script:QuestSetupLightDepth -gt 0) { $script:QuestSetupLightDepth-- }
    if ($script:QuestSetupLightDepth -gt 0 -or -not $script:QuestSetupLightHeld) { return }
    $script:QuestSetupLightHeld = $false
    try { Set-QuestSetupLightLease -Seconds $script:QuestSetupLightGraceSec } catch {}
}
