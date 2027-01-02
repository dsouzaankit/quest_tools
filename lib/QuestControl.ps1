# Quest control page: one page on this PC (QuestControlHost.ps1, port controlPort, default 18766)
# that any project fills with its own tiles. A project registers a tile module for as long as one of
# its processes runs; the host is started by the first registration and exits when no registered
# process is alive any more. See README "Quest control page".
#
#   Register-QuestControlTiles -Owner playlist -OwnerPid $workflowPid -Module <path to tiles .ps1>
#   Open-QuestControlPage -DeviceSerial $dev       # signed-in tab on the headset (needs DevTools closed)
#   Get-QuestControlPcLink                         # http://127.0.0.1:<port>/pc?t=<token> for a PC browser
#   Show-QuestControlTab -DeviceSerial $dev        # its open tab in front of the browser's others
#   Enable-QuestControlVoice -DeviceSerial $dev    # microphone for its voice button (restarts the browser)
#
# State (shared by every caller and the host):
#   %TEMP%\quest-control-tiles.json            { owners: [ { owner, pid, started, module, registeredUtc } ] }
#   %TEMP%\quest-control-host.json             { port, pid } while the host runs
#   %TEMP%\loopsegments-quest-control-pctoken.txt  sign-in token (kept across sessions: open tabs stay signed in)
#   %TEMP%\quest-control-origins.json          control page origins opened on the headset (last 8)
#   %TEMP%\quest-voice-setup.txt               what the last voice setup says ('' = done)

$script:QuestControlRegistryPath = Join-Path $env:TEMP 'quest-control-tiles.json'
$script:QuestControlStatePath = Join-Path $env:TEMP 'quest-control-host.json'
$script:QuestControlTokenPath = Join-Path $env:TEMP 'loopsegments-quest-control-pctoken.txt'
$script:QuestVoiceSetupPath = Join-Path $env:TEMP 'quest-voice-setup.txt'
$script:QuestControlOriginsPath = Join-Path $env:TEMP 'quest-control-origins.json'
$script:QuestControlHostScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'QuestControlHost.ps1'
$script:QuestControlOwner = 'quest-control'

function Get-QuestControlPort {
    $p = 18766
    try { $v = [int](Get-QuestToolsSettings).controlPort; if ($v -gt 0) { $p = $v } } catch {}
    return $p
}

# The sign-in token (created once, kept): /pc?t= on loopback, /s?t= from the headset.
function Get-QuestControlToken {
    try { $t = (Get-Content -LiteralPath $script:QuestControlTokenPath -Raw -ErrorAction Stop).Trim(); if ($t -match '^[A-Za-z0-9]{32,}$') { return $t } } catch {}
    $bytes = [byte[]]::new(24)
    [System.Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
    $t = -join ($bytes | ForEach-Object { $_.ToString('x2') })
    Set-Content -LiteralPath $script:QuestControlTokenPath -Value $t -Encoding ascii -NoNewline
    return $t
}

function Get-QuestControlPcLink {
    return ('http://127.0.0.1:{0}/pc?t={1}' -f (Get-QuestControlPort), (Get-QuestControlToken))
}

# Start time of a process as 't<ticks>' (a PID can be reused; ConvertFrom-Json would turn an ISO
# string into a DateTime, hence the prefix).
function Get-QuestProcessStartStamp {
    param([int] $ProcessId)
    try { return 't' + (Get-Process -Id $ProcessId -ErrorAction Stop).StartTime.ToUniversalTime().Ticks } catch { return '' }
}

# The running host: @{ Port; Pid } or $null.
function Get-QuestControlHost {
    if (-not (Test-Path -LiteralPath $script:QuestControlStatePath)) { return $null }
    try {
        $s = Get-Content -LiteralPath $script:QuestControlStatePath -Raw -ErrorAction Stop | ConvertFrom-Json
        if (Get-Process -Id ([int]$s.pid) -ErrorAction SilentlyContinue) { return [pscustomobject]@{ Port = [int]$s.port; Pid = [int]$s.pid } }
    } catch {}
    return $null
}

# Registered owners whose process still runs (same PID and start time).
function Get-QuestControlOwners {
    $list = @()
    try { $list = @((Get-Content -LiteralPath $script:QuestControlRegistryPath -Raw -ErrorAction Stop | ConvertFrom-Json).owners) } catch { return @() }
    return @($list | Where-Object { $_ -and [int]$_.pid -gt 0 -and (Get-QuestProcessStartStamp -ProcessId ([int]$_.pid)) -eq [string]$_.started })
}

function Save-QuestControlOwners {
    param([object[]] $Owners)
    $tmp = "$($script:QuestControlRegistryPath).$PID.tmp"
    @{ owners = @($Owners) } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $tmp -Encoding utf8
    Move-Item -LiteralPath $tmp -Destination $script:QuestControlRegistryPath -Force
}

# Adds (or replaces) -Owner's entry: its tiles show while -OwnerPid runs. Starts the host when none
# runs. Returns @{ Port; Pid; Started } (Pid 0 = the host did not come up within -WaitSec).
function Register-QuestControlTiles {
    param(
        [Parameter(Mandatory)] [string] $Owner,
        [Parameter(Mandatory)] [int] $OwnerPid,
        [Parameter(Mandatory)] [string] $Module,
        [int] $WaitSec = 15
    )
    $stamp = Get-QuestProcessStartStamp -ProcessId $OwnerPid
    if (-not $stamp) { Write-QuestLog "Control page: owner $Owner PID $OwnerPid is not running - tiles not registered."; return [pscustomobject]@{ Port = 0; Pid = 0; Started = $false } }
    $mutex = [System.Threading.Mutex]::new($false, 'Local\quest-control-tiles')
    try {
        [void]$mutex.WaitOne(10000)
        $keep = @(Get-QuestControlOwners | Where-Object { [string]$_.owner -ne $Owner })
        $entry = [pscustomobject]@{ owner = $Owner; pid = $OwnerPid; started = $stamp; module = [System.IO.Path]::GetFullPath($Module); registeredUtc = [DateTime]::UtcNow.ToString('o') }
        Save-QuestControlOwners -Owners @($keep + $entry)
    } finally { try { $mutex.ReleaseMutex() } catch {}; $mutex.Dispose() }
    [void](Get-QuestControlToken)
    $h = Get-QuestControlHost
    if ($h) { Write-QuestLog "Control page: $Owner tiles registered (host PID $($h.Pid), port $($h.Port))."; return [pscustomobject]@{ Port = $h.Port; Pid = $h.Pid; Started = $false } }
    $port = Get-QuestControlPort
    # Shell-executed (Start-Process), not Start-QuestHiddenProcess: the host outlives the caller and
    # must not inherit its handles. Inheriting a caller's redirected stdout kept that pipe open, so a
    # caller reading it to the end (the Loop Segments companion's startup hook) waited forever.
    $hostFile = [System.IO.Path]::GetFullPath($script:QuestControlHostScript) -replace '\\', '/'
    $p = Start-Process -FilePath (Get-QuestPwshExe) -WindowStyle Hidden -PassThru `
        -ArgumentList ('-NoProfile -NoLogo -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Port {1}' -f $hostFile, $port)
    $t0 = [DateTime]::UtcNow
    while (([DateTime]::UtcNow - $t0).TotalSeconds -lt $WaitSec) {
        $h = Get-QuestControlHost
        if ($h) { Write-QuestLog "Control page: host started on port $($h.Port) (PID $($h.Pid)) with $Owner tiles."; return [pscustomobject]@{ Port = $h.Port; Pid = $h.Pid; Started = $true } }
        if ($p.HasExited) { break }
        Start-Sleep -Milliseconds 300
    }
    Write-QuestLog "Control page: host did not start on port $port (see %TEMP%\quest-control-host.log)."
    return [pscustomobject]@{ Port = $port; Pid = 0; Started = $false }
}

function Unregister-QuestControlTiles {
    param([Parameter(Mandatory)] [string] $Owner)
    $mutex = [System.Threading.Mutex]::new($false, 'Local\quest-control-tiles')
    try {
        [void]$mutex.WaitOne(10000)
        Save-QuestControlOwners -Owners @(Get-QuestControlOwners | Where-Object { [string]$_.owner -ne $Owner })
    } finally { try { $mutex.ReleaseMutex() } catch {}; $mutex.Dispose() }
}

# This PC's control page origin as the headset reaches it (route to the headset; a USB serial has no
# address, so the route to adbHost stands in, else the default route).
function Get-QuestControlOrigin {
    param([string] $DeviceSerial)
    $target = ''
    if ($DeviceSerial -notmatch '^\d{1,3}(\.\d{1,3}){3}:\d+$' -and $script:QtHost -match '^\d{1,3}(\.\d{1,3}){3}$') { $target = $script:QtHost }
    $ip = Get-QuestPcAddress -DeviceSerial $DeviceSerial -Target $target
    if (-not $ip) { $ip = Get-QuestPcAddress -DefaultRoute }
    if (-not $ip) { return $null }
    return ('http://{0}:{1}' -f $ip, (Get-QuestControlPort))
}

function Get-QuestSavedControlOrigins {
    try { return @((Get-Content -LiteralPath $script:QuestControlOriginsPath -Raw -ErrorAction Stop | ConvertFrom-Json).origins | Where-Object { $_ }) } catch { return @() }
}

function Add-QuestSavedControlOrigin {
    param([string] $Origin)
    if (-not $Origin) { return }
    $list = @(@($Origin) + @(Get-QuestSavedControlOrigins | Where-Object { $_ -ne $Origin }) | Select-Object -First 8)
    try { @{ origins = $list } | ConvertTo-Json | Set-Content -LiteralPath $script:QuestControlOriginsPath -Encoding utf8 } catch {}
}

# Opens the control page on the headset in its own normal tab, signed in with the token link (an
# open tab is reused), and registers its origin so every cleanup closes it and deletes its history.
# Returns $true when the tab opened. Opens and closes its own DevTools session.
function Open-QuestControlPage {
    param([Parameter(Mandatory)] [string] $DeviceSerial)
    if (-not (Get-QuestControlHost)) { Write-QuestLog 'Control page: host not running on this PC - not opened.'; return $false }
    $origin = Get-QuestControlOrigin -DeviceSerial $DeviceSerial
    if (-not $origin) { Write-QuestLog 'Control page: no PC address on the route to the headset - not opened.'; return $false }
    $plain = "$origin/"
    $login = '{0}/s?t={1}' -f $origin, (Get-QuestControlToken)
    # Before the open: a half-failed one can still leave a tab or a history entry behind.
    Register-QuestBrowserOrigin -Origin $origin -Owner $script:QuestControlOwner
    Add-QuestSavedControlOrigin -Origin $origin
    $lock = Enter-QuestPageLock
    try {
        if (-not (Open-QuestDevTools -DeviceSerial $DeviceSerial)) { Write-QuestLog 'Control page: no DevTools connection to Quest Browser.'; return $false }
        # Keep-awake may have the notifications list open (proximity OFF toast): bring the browser
        # forward so the VIEW intent is not dropped behind that UI. Only with a tab open: started cold,
        # this opened one window and the VIEW intent a second one at another angle (2026-12-25). The
        # VIEW intent starts the browser by itself, and is sent again when it is dropped.
        if (@(Get-QuestTabs).Count -gt 0) { Show-QuestBrowserTab -DeviceSerial $DeviceSerial }
        if (Open-QuestSignedInTab -DeviceSerial $DeviceSerial -PlainUrl $plain -LoginUrl $login -Origins @($origin)) {
            $which = if ($script:QuestReusedTab) { 'reused open tab' } else { 'new tab' }
            Write-QuestLog "Control page: opened $plain in Quest browser ($which)."
            Close-QuestEmptyTabs   # now, so the next page cannot open in a leftover window
            return $true
        }
        if (@(Get-QuestLanTabs -Origins @($origin)).Count -gt 0) {
            Write-QuestLog "Control page: $plain did not load on the Quest (Windows Firewall blocking port $(Get-QuestControlPort)?)."
        } else {
            Write-QuestLog "Control page: Quest Browser did not open a tab for $plain (VIEW intent dropped)."
        }
        return $false
    } finally { Close-QuestDevTools; Exit-QuestPageLock $lock }
}

# Mutes the headset's speech service (that app only): it plays a tone each time listening starts or ends, and
# Quest Browser ends it every few seconds. For its user id (--uid): set for the package only, new tones
# stopped being muted within half an hour (2026-12-25), with the setting still in place.
# Undo: adb shell appops set --uid <app> PLAY_AUDIO default, and the same without --uid.
$script:QuestSpeechApp = 'com.oculus.systemintelligence'
function Disable-QuestSpeechTone {
    param([Parameter(Mandatory)] [string] $DeviceSerial)
    $r = Invoke-Adb -TimeoutSec 8 -Arguments @('-s', $DeviceSerial, 'shell', 'appops', 'set', '--uid', $script:QuestSpeechApp, 'PLAY_AUDIO', 'ignore')
    $said = (([string]$r.Out) + ' ' + ([string]$r.Err)).Trim()
    Write-QuestLog "Control page: speech tones $(if ($r.Code -eq 0 -and -not $said) { 'muted.' } else { "not muted - $said" })"
}

# The control page as a secure context, which its voice button needs (microphone): its origin goes into the
# insecure-origin flag. That restarts Quest Browser, which closes every tab; only the control page is opened
# again. Started by the page itself (POST /voice/setup), so never by surprise. '' = done, else why not.
function Enable-QuestControlVoice {
    param([Parameter(Mandatory)] [string] $DeviceSerial)
    $origin = Get-QuestControlOrigin -DeviceSerial $DeviceSerial
    if (-not $origin) { return 'No PC address on the route to the headset.' }
    Disable-QuestSpeechTone -DeviceSerial $DeviceSerial
    $h = Resolve-QuestHelperUrl -FallbackPort ((Get-QuestControlPort) + 1) -PcAddress ([Uri]$origin).Host
    if (-not $h.Url) { return 'The helper page could not be served from this PC.' }
    Register-QuestBrowserOrigin -Url $h.Url -Owner $script:QuestControlOwner   # the cleanup deletes its history
    if (-not (Open-QuestDevTools -DeviceSerial $DeviceSerial)) { return 'No DevTools connection to Quest Browser.' }
    try { $res = Sync-QuestInsecureOriginFlag -DeviceSerial $DeviceSerial -Origins @($origin) -HelperUrl $h.Url -SkipConfirm }
    finally { Close-QuestDevTools }
    if ($res -eq 'failed') { return 'The browser flag could not be set.' }
    if (-not (Open-QuestControlPage -DeviceSerial $DeviceSerial)) { return 'The browser restarted, but the control page did not open again.' }
    if ((Test-QuestPageSecure -DeviceSerial $DeviceSerial -Url $origin) -eq 'insecure') { return 'The browser restarted, but still does not allow the microphone here.' }
    return ''
}

# The open control page's tab in front of Quest Browser's other tabs; not open = nothing happens. Only within
# the browser: another app in front stays there. Opens and closes its own DevTools session. Never throws.
function Show-QuestControlTab {
    param([Parameter(Mandatory)] [string] $DeviceSerial)
    try {
        $origins = @(@(Get-QuestSavedControlOrigins) + @(Get-QuestRegisteredOrigins -Owner $script:QuestControlOwner) | Where-Object { $_ } | Select-Object -Unique)
        if (-not $origins.Count -or -not (Open-QuestDevTools -DeviceSerial $DeviceSerial)) { return }
        try {
            $tab = @(Get-QuestLanTabs -Origins $origins) | Select-Object -First 1
            if (-not $tab) { return }
            for ($i = 0; $i -lt 3; $i++) {
                [void](Invoke-WebRequest -Uri "http://127.0.0.1:$($script:QuestCdpPort)/json/activate/$($tab.id)" -TimeoutSec 4 -NoProxy)
                Start-Sleep -Milliseconds 500
                if ((Invoke-QuestEval -Tab $tab -Expression 'document.visibilityState' -TimeoutSec 5) -eq 'visible') {
                    Write-QuestLog 'Control page: its tab is in front.'
                    return
                }
            }
            Write-QuestLog 'Control page: its tab was asked to the front, but does not show (headset off the head, or another app in front?).'
        } finally { Close-QuestDevTools }
    } catch { Write-QuestLog "Control page: tab not brought to the front - $($_.Exception.Message)" }
}
