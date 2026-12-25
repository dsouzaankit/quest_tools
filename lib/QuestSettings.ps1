# quest_tools settings: quest_tools\quest-tools.json (per PC, git-ignored; quest-tools.example.json
# lists every key). A key missing there falls back to the matching quest* key of the older shared
# file, ios_3d_loop_segments\windows\loop-segments-windows.json (read as plain JSON), then to the
# default below. Re-read on every call (cheap; a running helper picks up an edit).
#
#   adbExe / adbSerial / adbHost / adbPort / adbRediscoverSec   adb and finding the headset
#   controlPort           Quest control page host (QuestControlHost.ps1); the after-quit helper page
#                         falls back to controlPort + 1
#   closeTabsOnExit       session cleanup closes the registered pages' tabs
#   clearHistoryOnExit    ... and deletes their history
#   clearHistoryFallback  history range deleted when the per-entry delete fails: '' | hour | day | week | fourweeks | all
#   historyRetryMinutes   how long the after-quit helper waits for the headset to be worn
#   wifiOffOnExit         switch the headset's Wi-Fi off at the end of the cleanup
#   ensureInsecureOriginFlag  fix Quest Browser's insecure-origin flag when a page opened is not a secure context
#   lockPcOnXrEnter       Watch-QuestXrLock.ps1: lock this PC when one of our pages enters VR / AR
#   handSensorOn          Watch-QuestXrLock.ps1: a gun shape (index + middle forward, thumb up) in VR / AR closes our pages
#                         and turns the proximity sensor on until the next wake-up; no older key
#   setupLight            white page + full brightness on this PC while tabs open on a worn headset in a dark room; no older key
#   setupLightPhoneTorch  ... and the iPhone's torch, over Bluetooth (needs its shortcut set up); no older key
#   wifiWhitelist         router APs we trust for the PC and the headset (mDNS works, we have admin
#                         access): text in the saved Wi-Fi profile name / SSID, in preference order.
#                         Read by the 3d_playlist_local workflows (Get-QuestWifiWhitelist; only with
#                         pcWifiJoin=true); the Loop Segments companion keys its Wi-Fi off the phone's
#                         address range instead; no older key
#   wifiIgnore            exact Wi-Fi profile names / SSIDs never used even when on the whitelist (case
#                         ignored); no older key

$script:QuestSettingsPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'quest-tools.json'

$script:QuestSettingsDefaults = [ordered]@{
    adbExe                   = ''
    adbSerial                = ''
    adbHost                  = ''
    adbPort                  = 5555
    adbRediscoverSec         = 60
    controlPort              = 18766
    closeTabsOnExit          = $true
    clearHistoryOnExit       = $true
    clearHistoryFallback     = 'day'
    historyRetryMinutes      = 120
    wifiOffOnExit            = $true
    ensureInsecureOriginFlag = $true
    lockPcOnXrEnter          = $true
    handSensorOn             = $true
    setupLight               = $true
    setupLightPhoneTorch     = $false
    wifiWhitelist            = @('5pmY', '3pKe')
    wifiIgnore               = @('ATT-WIFI-3pKe_2.4GHz')
}

# quest_tools key -> the older loop-segments-windows.json key.
$script:QuestSettingsLegacyKeys = [ordered]@{
    adbExe                   = 'questAdbExe'
    adbSerial                = 'questAdbSerial'
    adbHost                  = 'questAdbHost'
    adbPort                  = 'questAdbPort'
    adbRediscoverSec         = 'questAdbRediscoverSec'
    controlPort              = 'questControlPort'
    closeTabsOnExit          = 'questCloseLanTabsOnExit'
    clearHistoryOnExit       = 'questClearHistoryOnExit'
    clearHistoryFallback     = 'questClearHistoryFallback'
    historyRetryMinutes      = 'questHistoryRetryMinutes'
    wifiOffOnExit            = 'questWifiOffOnExit'
    ensureInsecureOriginFlag = 'questEnsureInsecureOriginFlag'
    lockPcOnXrEnter          = 'questLockPcOnXrEnter'
}

# The older shared settings file, if a Loop Segments checkout is around: $env:LOOPSEGMENTS_IOS_REPO,
# <ALL_SCRIPTS_ROOT>\iOS apps\ios_3d_loop_segments, next to this repo, then P:\all_scripts.
function Get-QuestLegacySettingsPath {
    $roots = @($env:LOOPSEGMENTS_IOS_REPO)
    if ($env:ALL_SCRIPTS_ROOT) { $roots += (Join-Path $env:ALL_SCRIPTS_ROOT 'iOS apps\ios_3d_loop_segments') }
    $roots += (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'iOS apps\ios_3d_loop_segments')
    $roots += 'P:\all_scripts\iOS apps\ios_3d_loop_segments'
    foreach ($r in $roots) {
        if ([string]::IsNullOrWhiteSpace($r)) { continue }
        $p = Join-Path $r 'windows\loop-segments-windows.json'
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    return $null
}

function Read-QuestJsonFile {
    param([string] $Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try { return (Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json) } catch {
        Write-QuestLog "Settings: could not read $Path ($($_.Exception.Message))."
        return $null
    }
}

# Merged settings as an ordered hashtable (every key present).
function Get-QuestToolsSettings {
    $own = Read-QuestJsonFile -Path $script:QuestSettingsPath
    $legacy = Read-QuestJsonFile -Path (Get-QuestLegacySettingsPath)
    $out = [ordered]@{}
    foreach ($k in $script:QuestSettingsDefaults.Keys) {
        $v = $script:QuestSettingsDefaults[$k]
        $old = $script:QuestSettingsLegacyKeys[$k]
        if ($legacy -and $old -and $legacy.PSObject.Properties[$old] -and $null -ne $legacy.$old) { $v = $legacy.$old }
        if ($own -and $own.PSObject.Properties[$k] -and $null -ne $own.$k) { $v = $own.$k }
        $out[$k] = $v
    }
    return $out
}

# Initialize-QuestTools from the settings; non-empty arguments win.
function Initialize-QuestToolsFromSettings {
    param([string] $AdbExe = '', [string] $Serial = '', [string] $QuestHost = '', [int] $Port = 0)
    $s = Get-QuestToolsSettings
    if (-not $AdbExe) { $AdbExe = [string]$s.adbExe }
    if (-not $Serial) { $Serial = [string]$s.adbSerial }
    if (-not $QuestHost) { $QuestHost = [string]$s.adbHost }
    if ($Port -le 0) { $Port = [int]$s.adbPort }
    Initialize-QuestTools -AdbExe $AdbExe -Serial $Serial -QuestHost $QuestHost -Port $Port -RediscoverSec ([int]$s.adbRediscoverSec)
}

# wifiWhitelist as a clean list of non-empty entries (a single string = one entry; [] = none).
function Get-QuestWifiWhitelist {
    return @(@((Get-QuestToolsSettings).wifiWhitelist) | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
}

# wifiIgnore as a clean list (exact names; a single string = one entry).
function Get-QuestWifiIgnore {
    return @(@((Get-QuestToolsSettings).wifiIgnore) | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
}

# $true when a Wi-Fi profile name / SSID contains one of the -Whitelist entries and is not on -Ignore
# (both case ignored).
function Test-QuestWifiWhitelisted {
    param([string] $Name, [string[]] $Whitelist = @(Get-QuestWifiWhitelist), [string[]] $Ignore = @(Get-QuestWifiIgnore))
    if (-not $Name) { return $false }
    if (@($Ignore | Where-Object { $_ -and $Name -eq $_ }).Count) { return $false }
    return [bool]@($Whitelist | Where-Object { $_ -and $Name -like "*$_*" }).Count
}

# History fallback range for Invoke-QuestBrowserCleanup / the after-quit helper ('' = none).
function Get-QuestHistoryFallbackRange {
    $raw = ([string](Get-QuestToolsSettings).clearHistoryFallback).Trim().ToLowerInvariant()
    if (@('', 'none', 'off', 'false') -contains $raw) { return '' }
    if (@('hour', 'day', 'week', 'fourweeks', 'all') -contains $raw) { return $raw }
    Write-QuestLog "History: clearHistoryFallback '$raw' unknown - using 'day'."
    return 'day'
}
