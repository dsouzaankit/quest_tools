# quest_tools: our pages again in a new Quest Browser window after the headset lost track of its position.
# Dot-sourced by QuestTools.ps1; needs QuestOpen.ps1, QuestControl.ps1, QuestBrowser.ps1, QuestDevTools.ps1,
# QuestOrigins.ps1, QuestSettings.ps1, QuestPc.ps1.
#
# A 2D window stays where it was put, so one that went crooked in the dark stays so, and is hard to use. Only
# a new window is placed where you look. VR / AR takes its direction when it is entered and is not affected.
# The keep-awake loop (Invoke-QuestKeepAwakeSession) calls Update-QuestTrackingWatch. Off: reopenAfterTrackingLoss.
# By voice ("reset windows"): Invoke-QuestHeadset.ps1 -ResetWindows, started by Start-QuestWindowsReset.

# Lost for this long before it counts, back for this long before the pages are opened again, and how long
# after that a busy moment (a page being opened, another app in front) is waited for.
$script:QuestTrackingLostMinSec = 10
$script:QuestTrackingBackSec = 5
$script:QuestReopenRetrySec = 90
# Not again for this long: in a dim room the position comes and goes.
$script:QuestReopenMinGapSec = 600
# Its time = the last reopen, by any session: one per loss.
$script:QuestReopenedPath = Join-Path $env:TEMP 'quest-reopened.txt'

function New-QuestTrackingWatch {
    # Lost: as last seen. Long: lost long enough to count. Since / BackAt: UTC. Browser: it ran while lost.
    return @{ Lost = $false; Long = $false; Since = $null; BackAt = $null; Browser = $false; DarkShown = $false }
}

function Reset-QuestTrackingWatch {
    param([hashtable] $Watch)
    $Watch.Lost = $false; $Watch.Long = $false; $Watch.Since = $null; $Watch.BackAt = $null; $Watch.Browser = $false
}

# $true = look again in a few seconds, not at the next poll.
function Test-QuestTrackingWatchBusy { param([hashtable] $Watch) return ($Watch.Lost -or $null -ne $Watch.BackAt) }

# One look: the "Too dark" line in -ParentPid's window, and our pages reopened once the position is back.
function Update-QuestTrackingWatch {
    param([hashtable] $Watch, [string] $DeviceSerial, [int] $ParentPid)
    # Only on a head and in use: lying still with the sensor held off it may not track at all.
    if (-not (Test-QuestHeadsetWorn -DeviceSerial $DeviceSerial)) {
        # Not readable: as before. Taken off: nothing to put straight, it starts anew when put on.
        if ($null -ne (Get-QuestWornSeconds -DeviceSerial $DeviceSerial)) { Reset-QuestTrackingWatch $Watch }
        return
    }
    $lost = Get-QuestTrackingLostSeconds -DeviceSerial $DeviceSerial
    if ($null -eq $lost) { return }
    if ($lost -gt 0) {
        $Watch.Lost = $true
        $Watch.BackAt = $null
        if (-not $Watch.Since) { $Watch.Since = [DateTime]::UtcNow.AddSeconds(-$lost) }
        # Not the first seconds: it starts that way after every wake-up.
        if ($lost -lt $script:QuestTrackingLostMinSec) { return }
        $Watch.Long = $true
        if (-not $Watch.DarkShown) {
            $Watch.DarkShown = $true
            Write-QuestLog 'Tracking: the headset does not know its position (too dark?).'
            Write-QuestSessionConsole -ProcessIds $ParentPid -Color Yellow -Message 'Too dark: turn on a light. The Quest has lost track of its position, so its windows may drift or end up crooked.'
        }
        # A browser started after the position came back stands straight already.
        if (-not $Watch.Browser) { $Watch.Browser = [bool](Test-QuestBrowserRunning -DeviceSerial $DeviceSerial) }
        return
    }
    $Watch.Lost = $false
    if ($Watch.DarkShown) {
        $Watch.DarkShown = $false
        Write-QuestLog 'Tracking: the headset knows its position again.'
        Write-QuestSessionConsole -ProcessIds $ParentPid -Color Green -Message 'Quest knows its position again.'
    }
    if (-not $Watch.Long -or -not $Watch.Browser) { Reset-QuestTrackingWatch $Watch; return }
    if (-not $Watch.BackAt) { $Watch.BackAt = [DateTime]::UtcNow; return }
    $back = ([DateTime]::UtcNow - $Watch.BackAt).TotalSeconds
    if ($back -lt $script:QuestTrackingBackSec) { return }
    $res = 'off'
    if ([bool](Get-QuestToolsSettings).reopenAfterTrackingLoss) {
        $res = [string](Invoke-QuestReopenPages -DeviceSerial $DeviceSerial -Since $Watch.Since -ParentPid $ParentPid | Select-Object -Last 1)
    }
    if ($res -eq 'busy' -and $back -lt $script:QuestReopenRetrySec) { return }
    $why = switch ($res) {
        'busy' { 'Quest Browser was not in front, or busy' }
        'xr' { 'in VR / AR, which is not affected' }
        'playing' { 'a video is playing' }
        'yours' { 'a tab of yours is open' }
        'none' { 'none of our pages is open' }
        'done' { 'another session has just done it' }
        'recent' { 'reopened less than 10 min ago' }
        'unknown' { 'the open pages could not be checked' }
        'unreachable' { 'a page could not be opened again' }
        'off' { 'reopenAfterTrackingLoss is false' }
        default { '' }
    }
    if ($why) { Write-QuestLog "Reopen: pages left as they are - $why." }
    if ($res -eq 'yours') {
        Write-QuestSessionConsole -ProcessIds $ParentPid -Color Yellow -Message 'Quest browser window not reopened, as a tab of yours is open. Crooked? Close the browser in the headset and push the pages again.'
    }
    Reset-QuestTrackingWatch $Watch
}

# One of our open tabs: is it in VR / AR, does it play, is it the one showing?
$script:QuestTabStateJs = '(function(){var s=document.querySelector("a-scene");var xr=!!(s&&s.is&&(s.is("vr-mode")||s.is("ar-mode")));' +
    'var p=[].some.call(document.querySelectorAll("video,audio"),function(m){return !m.paused&&!m.ended&&m.readyState>2;});' +
    'return JSON.stringify({xr:xr,playing:p,visible:document.visibilityState==="visible"});})()'

# 'window' (Quest Browser's 2D window is in front), 'xr' (its VR / AR or full-screen video) or 'other'.
function Get-QuestBrowserFront {
    param([string] $DeviceSerial)
    $front = Get-QuestFrontActivity -DeviceSerial $DeviceSerial
    if ($front -like "$script:QtBrowserPackage/*.BrowserActivity") { return 'window' }
    if ($front -like "$script:QtBrowserPackage/*") { return 'xr' }
    return 'other'
}

# HTTP status of a page as this PC gets it, 0 = no answer.
function Get-QuestPageStatus {
    param([string] $Url)
    $c = $null
    try {
        $h = [System.Net.Http.HttpClientHandler]::new()
        $h.UseProxy = $false
        $c = [System.Net.Http.HttpClient]::new($h)
        $c.Timeout = [TimeSpan]::FromSeconds(6)
        $r = $c.GetAsync($Url, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        try { return [int]$r.StatusCode } finally { $r.Dispose() }
    } catch { return 0 } finally { if ($c) { $c.Dispose() } }
}

# Loop Segments' opener, which knows the phone LAN login (never in here), or $null.
function Get-QuestPhonePageOpener {
    $s = Get-QuestLegacySettingsPath
    if (-not $s) { return $null }
    $p = Join-Path (Split-Path -Parent $s) 'quest\Watch-LoopSegmentsQuestLanTab.ps1'
    if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    return $null
}

# Close Quest Browser and open the same pages of ours in a new window. Everything is checked before anything
# is closed. Returns 'reopened', 'partly' (closed, but a page did not open again), or, with nothing touched:
# -Asked: by you, so also while a video plays, soon after the last time, or with another window in front.
# 'busy' (try again), 'xr', 'playing', 'yours', 'none', 'done', 'recent', 'unknown', 'unreachable'.
function Invoke-QuestReopenPages {
    param([string] $DeviceSerial, [DateTime] $Since = [DateTime]::MinValue, [int] $ParentPid, [switch] $Asked)
    $front = Get-QuestBrowserFront -DeviceSerial $DeviceSerial
    if ($front -eq 'xr') { return 'xr' }
    if ($front -ne 'window' -and -not $Asked) { return 'busy' }
    # A page being opened right now: once it is there, it is one of the pages to open again.
    $lock = Enter-QuestPageLock -TimeoutSec 0
    if (-not $lock) { return 'busy' }
    try {
        $last = Get-Item -LiteralPath $script:QuestReopenedPath -ErrorAction SilentlyContinue
        # Asked: two pages can hear the same words.
        if ($Asked) { $Since = [DateTime]::UtcNow.AddSeconds(-20) }
        if ($last -and $last.LastWriteTimeUtc -ge $Since) { return 'done' }
        if (-not $Asked -and $last -and ([DateTime]::UtcNow - $last.LastWriteTimeUtc).TotalSeconds -lt $script:QuestReopenMinGapSec) { return 'recent' }
        $control = $false
        $pages = @()
        if (-not (Open-QuestDevTools -DeviceSerial $DeviceSerial)) { return 'busy' }
        try {
            $controlOrigins = @(@(Get-QuestSavedControlOrigins) + @(Get-QuestRegisteredOrigins -Owner $script:QuestControlOwner) | Where-Object { $_ } | Select-Object -Unique)
            $origins = @(@(Get-QuestRegisteredOrigins) + $controlOrigins | Where-Object { $_ } | Select-Object -Unique)
            if (@(Get-QuestUserTabs -Origins $origins).Count) { return 'yours' }
            $tabs = @(Get-QuestLanTabs -Origins $origins)
            if (-not $tabs.Count) { return 'none' }
            $answered = 0
            $seen = @{}
            foreach ($t in $tabs) {
                $st = $null
                # Hidden tabs may not answer; the one in use does.
                try { $st = [string](Invoke-QuestEval -Tab $t -Expression $script:QuestTabStateJs -TimeoutSec 4) | ConvertFrom-Json } catch {}
                if ($st) {
                    $answered++
                    if ($st.xr) { return 'xr' }
                    if ($st.playing -and -not $Asked) { return 'playing' }
                }
                $url = ConvertTo-QuestBareUrl $t.url
                $o = ConvertTo-QuestOrigin -Url $url
                if ($controlOrigins -contains $o) { $control = $true; continue }
                # One tab per origin: that is what an open reuses.
                if ($seen[$o]) { continue }
                $seen[$o] = $true
                $pages += [pscustomobject]@{ Url = $url; Origin = $o; Visible = [bool]($st -and $st.visible); Login = $false }
            }
            if (-not $answered) { return 'unknown' }

            # Can they all be opened again?
            if ($control -and -not (Get-QuestControlHost)) { return 'unreachable' }
            $opener = $null
            foreach ($p in $pages) {
                $code = Get-QuestPageStatus -Url $p.Url
                if ($code -eq 401) {
                    $p.Login = $true
                    $opener = Get-QuestPhonePageOpener
                    if (-not $opener -or @(Get-QuestRegisteredOrigins -Owner 'loopsegments') -notcontains $p.Origin) {
                        Write-QuestLog "Reopen: $($p.Url) wants a login this PC cannot give."
                        return 'unreachable'
                    }
                } elseif ($code -lt 200 -or $code -ge 400) {
                    Write-QuestLog "Reopen: $($p.Url) does not answer (status $code)."
                    return 'unreachable'
                }
            }

            # Again right before closing: the checks above take a few seconds.
            $front = Get-QuestBrowserFront -DeviceSerial $DeviceSerial
            if ($front -eq 'xr') { return 'xr' }
            if ($front -ne 'window' -and -not $Asked) { return 'busy' }
            if (-not (Get-Process -Id $ParentPid -ErrorAction SilentlyContinue)) { return 'none' }

            try { Set-Content -LiteralPath $script:QuestReopenedPath -Value ([DateTime]::UtcNow.ToString('o')) -Encoding ascii } catch {}
            $n = $pages.Count + [int]$control
            Write-QuestLog "Reopen: $(if ($Asked) { 'asked for' } else { 'the headset knows its position again' }) - opening our $n page(s) in a new window."
            Write-QuestSessionConsole -ProcessIds $ParentPid -Color Green -Message 'Reopening the Quest pages in a new, straight window...'
            # The tabs first: a window left without tabs goes with them, one that is only stopped comes back.
            foreach ($t in @(Get-QuestTabs)) { Close-QuestTab -Id $t.id }
            [void](Close-QuestBrowserIfEmpty -DeviceSerial $DeviceSerial)
        } finally { Close-QuestDevTools }

        # The session ended meanwhile: its cleanup wants them closed.
        if (-not (Get-Process -Id $ParentPid -ErrorAction SilentlyContinue)) { return 'reopened' }
        $failed = @()
        if ($control -and -not (Open-QuestControlPage -DeviceSerial $DeviceSerial)) { $failed += 'control page' }
        # The one that was showing last, and in front.
        foreach ($p in @($pages | Sort-Object -Stable Visible)) {
            $ok = $false
            try {
                if ($p.Login) {
                    $c = Start-QuestHiddenProcess -Script $opener -Arguments @('-Url', $p.Url, '-Once', '-WaitMinutes', '1', '-ParentPid', "$ParentPid")
                    if ($c.WaitForExit(120000)) { $ok = ($c.ExitCode -eq 0) } else { try { $c.Kill($true) } catch {} }
                } else {
                    $owner = @(Get-QuestOriginOwners -Origin $p.Origin) | Select-Object -First 1
                    # The browser keeps its insecure-origin flag across a restart.
                    $ok = [bool](Open-QuestPage -DeviceSerial $DeviceSerial -Url $p.Url -Owner $(if ($owner) { $owner } else { 'unknown' }) -NoFlags -KeepInFront:$p.Visible)
                }
            } catch { Write-QuestLog "Reopen: $($_.Exception.Message)" }
            if (-not $ok) { $failed += $p.Url }
        }
        if ($failed.Count) {
            Write-QuestLog "Reopen: not opened again: $($failed -join ', ')."
            Write-QuestSessionConsole -ProcessIds $ParentPid -Color Yellow -Message "Could not reopen on the Quest: $($failed -join ', '). Push it again."
            return 'partly'
        }
        Write-QuestLog 'Reopen: done.'
        return 'reopened'
    } finally { Exit-QuestPageLock $lock }
}

# ---- "reset windows" by voice ----

# What the last one says, for the control page: 'Resetting...' while it runs, then why not; gone when done.
$script:QuestWindowsResetPath = Join-Path $env:TEMP 'quest-windows-reset.txt'

# '' = nothing to say. A run is over within 3 min.
function Get-QuestWindowsReset {
    try {
        $f = Get-Item -LiteralPath $script:QuestWindowsResetPath -ErrorAction Stop
        $t = ([IO.File]::ReadAllText($f.FullName)).Trim()
        if (([DateTime]::UtcNow - $f.LastWriteTimeUtc).TotalSeconds -lt $(if ($t -like 'Resetting*') { 180 } else { 30 })) { return $t }
    } catch {}
    return ''
}

# In its own process, as the page that asked goes away. -ParentPid: a process that lives while a session does.
# '' = started, else why not.
function Start-QuestWindowsReset {
    param([int] $ParentPid)
    if ((Get-QuestWindowsReset) -like 'Resetting*') { return 'The windows are being reset already.' }
    Set-Content -LiteralPath $script:QuestWindowsResetPath -Value 'Resetting the windows...' -NoNewline
    try {
        [void](Start-QuestHiddenProcess -Script (Join-Path (Split-Path -Parent $PSScriptRoot) 'Invoke-QuestHeadset.ps1') -Arguments @('-ResetWindows', '-ParentPid', "$ParentPid"))
    } catch {
        Remove-Item -LiteralPath $script:QuestWindowsResetPath -Force -ErrorAction SilentlyContinue
        return $_.Exception.Message
    }
    return ''
}

# That process' work. $true = reset. Else the reason goes to the control page and to a page that asked.
function Invoke-QuestWindowsReset {
    param([string] $DeviceSerial, [int] $ParentPid)
    $res = ''
    $why = 'no connection to the headset'
    if ($DeviceSerial) {
        try { $res = [string](Invoke-QuestReopenPages -DeviceSerial $DeviceSerial -ParentPid $ParentPid -Asked | Select-Object -Last 1) }
        catch { $res = 'error'; Write-QuestLog "Reset windows: $($_.Exception.Message)" }
        $why = switch ($res) {
            'reopened' { '' }
            'done' { '' }
            'partly' { 'not every page opened again, push it from the PC' }
            'yours' { 'a tab of yours is open, close it first' }
            'xr' { 'the browser is in VR / AR' }
            'busy' { 'the browser is busy, try again' }
            'unreachable' { 'one of the pages could not be opened again' }
            'none' { 'none of our pages is open' }
            default { 'it did not work, see the log' }
        }
    }
    if (-not $why) {
        Remove-Item -LiteralPath $script:QuestWindowsResetPath -Force -ErrorAction SilentlyContinue
        return $true
    }
    Write-QuestLog "Reset windows: not done - $why."
    try { Set-Content -LiteralPath $script:QuestWindowsResetPath -Value "Windows not reset: $why." -NoNewline } catch {}
    if ($DeviceSerial -and $res -ne 'xr' -and (Open-QuestDevTools -DeviceSerial $DeviceSerial)) {
        try {
            $js = "(function(){if(window.__xrVoiceCmd!=='reset'||!window.__xrVoiceDone)return '';window.__xrVoiceCmd='';window.__xrVoiceDone(false,$(ConvertTo-Json -InputObject $why -Compress));return 'shown';})()"
            foreach ($t in @(Get-QuestLanTabs -Origins @(Get-QuestRegisteredOrigins))) { try { [void](Invoke-QuestEval -Tab $t -Expression $js -TimeoutSec 3) } catch {} }
        } finally { Close-QuestDevTools }
    }
    return $false
}
