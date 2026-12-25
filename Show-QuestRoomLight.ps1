# The room light itself (lib\QuestRoomLight.ps1 starts it, hidden): screen brightness 100% and a white page
# with black shapes on every screen while %TEMP%\quest-room-light\lease runs; then the old brightness is put
# back. A click on the page ends it too, and so does locking the PC, unless the lock screen's picture is the
# white one: then it stays on as below. The page never takes the keyboard focus. One instance at a time.
# Started on a locked PC: no page, only the brightness, and the display kept on; unlocking ends it. The lock
# screen's picture is white while a session runs (Set-QuestLockPicture.ps1); put back early, it is set again here.
#Requires -Version 7
$ErrorActionPreference = 'Stop'
$script:Dir = Join-Path $env:TEMP 'quest-room-light'
$script:OnFile = Join-Path $script:Dir 'on'   # this PID while it shows
$script:Lease = Join-Path $script:Dir 'lease'
# The brightness to go back to; still there at start = the last run was killed before it could.
$script:SavedFile = Join-Path $script:Dir 'brightness'
. (Join-Path $PSScriptRoot 'lib\QuestLog.ps1')
. (Join-Path $PSScriptRoot 'lib\QuestPc.ps1')   # Test-QuestPcLocked

[void](New-Item -ItemType Directory -Force -Path $script:Dir)
$mutex = [System.Threading.Mutex]::new($false, 'Local\QuestToolsRoomLight')
# Off and on again quickly: the last one may still be ending.
try { $owned = $mutex.WaitOne(3000) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $owned) { exit 0 }

function Test-LightLease {
    if (-not (Test-Path -LiteralPath $script:Lease)) { return $false }
    $t = 0L
    # Unreadable = being written right now.
    try { $raw = [IO.File]::ReadAllText($script:Lease) } catch { return (Test-Path -LiteralPath $script:Lease) }
    if ([long]::TryParse($raw.Trim(), [ref]$t)) { return ($t -gt [DateTime]::UtcNow.Ticks) }
    return ((Get-Item -LiteralPath $script:Lease -ErrorAction SilentlyContinue).LastWriteTimeUtc -gt [DateTime]::UtcNow.AddSeconds(-5))
}

# Built-in panel only (WMI); $null when there is none.
function Get-Brightness {
    try { return [int](Get-CimInstance -Namespace root/wmi -ClassName WmiMonitorBrightness -ErrorAction Stop | Where-Object Active | Select-Object -First 1).CurrentBrightness } catch { return $null }
}
function Set-Brightness {
    param([int] $Percent)
    Get-CimInstance -Namespace root/wmi -ClassName WmiMonitorBrightnessMethods -ErrorAction Stop | Where-Object Active |
        Invoke-CimMethod -MethodName WmiSetBrightness -Arguments @{ Timeout = [uint32]0; Brightness = [byte]$Percent } -ErrorAction Stop | Out-Null
}

$script:Forms = @()
$script:Lit = $false
$script:Behind = $false   # behind the lock screen
function Stop-Light {
    param([string] $Why)
    if (-not $script:Lit) { return }
    $script:Lit = $false
    foreach ($f in $script:Forms) { $f.Hide() }
    [System.Windows.Forms.Application]::DoEvents()
    Remove-Item -LiteralPath $script:OnFile -Force -ErrorAction SilentlyContinue
    $note = ''
    try {
        if (Test-Path -LiteralPath $script:SavedFile) {
            $old = [int](Get-Content -LiteralPath $script:SavedFile -Raw)
            # Changed by hand meanwhile: keep that.
            if ((Get-Brightness) -ge 99) { Set-Brightness $old; $note = ", brightness back to $old%" }
            Remove-Item -LiteralPath $script:SavedFile -Force
        }
    } catch { $note = ", brightness not restored: $($_.Exception.Message)" }
    Write-QuestLog "Room light: off ($Why$note)."
}
function Stop-LightByUser {
    param([string] $Why)
    Remove-Item -LiteralPath $script:Lease -Force -ErrorAction SilentlyContinue
    Stop-Light $Why
}
function Show-Light {
    $script:Lit = $true
    $before = Get-Brightness
    # The page first: brightness is a bonus (an external or virtual screen has none).
    foreach ($f in $script:Forms) {
        $f.Show()
        if (-not $f.Visible) { $f.Visible = $true }
    }
    [System.Windows.Forms.Application]::DoEvents()
    try {
        if ($null -ne $before) {
            if (-not (Test-Path -LiteralPath $script:SavedFile)) { Set-Content -LiteralPath $script:SavedFile -Value $before -NoNewline -Encoding ascii }
            Set-Brightness 100
        }
    } catch { Write-QuestLog "Room light: brightness not changed ($($_.Exception.Message))." }
    Set-Content -LiteralPath $script:OnFile -Value $PID -NoNewline -Encoding ascii
    Write-QuestLog ("Room light: on, {0}, brightness {1}." -f $(if ($script:Behind) { 'PC locked' } else { "$($script:Forms.Count) screen(s)" }), $(if ($null -ne $before) { "$before% -> 100%" } else { 'not adjustable' }))
}

# The display kept on while this process runs (ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED). From the
# start: asked only once the PC is locked, Windows had already turned an idle display off (2026-12-26).
function Enable-DisplayHold {
    Add-Type -Namespace QuestTools -Name Display -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);
[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
'@
    [void][QuestTools.Display]::SetThreadExecutionState([uint32]2147483651)
}
# On a locked PC: the display on if it went dark already (WM_SYSCOMMAND, SC_MONITORPOWER, to every window).
function Enter-Behind {
    $script:Behind = $true
    [void][QuestTools.Display]::PostMessage([IntPtr]0xFFFF, 0x112, [IntPtr]0xF170, [IntPtr](-1))
}

# Set while the display is still waking up, the brightness reads 100% but the panel can stay dark (2026-12-26), and
# 100 again changes nothing: so 99, then 100, 2 s and 6 s after the light goes on, the PC locks or it is asked again.
$script:Again = @()
function Request-Again { $now = [DateTime]::UtcNow; $script:Again = @($now.AddSeconds(2), $now.AddSeconds(6)) }
function Update-Brightness {
    if (-not $script:Again.Count -or [DateTime]::UtcNow -lt $script:Again[0]) { return }
    $script:Again = @($script:Again | Select-Object -Skip 1)
    try {
        $now = Get-Brightness
        if ($null -eq $now) { return }
        Set-Brightness 99; Start-Sleep -Milliseconds 300; Set-Brightness 100; Start-Sleep -Milliseconds 300
        # Windows can drop the second one when it follows quickly.
        if ((Get-Brightness) -ne 100) { Set-Brightness 100 }
        if ($now -lt 99) { Write-QuestLog "Room light: brightness was $now%, set to 100% again." }
    } catch { Write-QuestLog "Room light: brightness not set again ($($_.Exception.Message))." }
}

# The lock screen's picture is the white one (Set-QuestLockPicture.ps1 keeps yours there meanwhile).
function Test-WhiteLockPicture { return (Test-Path -LiteralPath (Join-Path $script:Dir 'lock-before.json')) }

# Only while a session runs: its watcher (Watch-QuestScreenLightKey.ps1, holds this mutex) puts yours back.
function Restore-WhiteLockPicture {
    if (Test-WhiteLockPicture) { return }
    $session = $null
    if (-not [System.Threading.Mutex]::TryOpenExisting('Local\QuestScreenLightKey', [ref]$session)) { return }
    $session.Dispose()
    try { [void](Start-QuestHiddenProcess -Script (Join-Path $PSScriptRoot 'Set-QuestLockPicture.ps1') -Arguments @('-State', 'On') -Pwsh (Get-Process -Id $PID).Path) }
    catch { Write-QuestLog "Lock screen picture: not set to white ($($_.Exception.Message))." }
}

try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Windows.Forms.Primitives, System.Drawing.Common, System.Drawing.Primitives, System.ComponentModel.Primitives -TypeDefinition @'
using System;
using System.Drawing;
using System.Windows.Forms;
public class QuestLightForm : Form {
    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams {
        // WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST
        get { var p = base.CreateParams; p.ExStyle |= 0x08000000 | 0x80 | 0x8; return p; }
    }
    // The screen may face the headset: large irregular shapes give its cameras corners to track, which
    // plain white does not. Mostly white, for the light; the same shapes every time (fixed seed).
    protected override void OnPaint(PaintEventArgs e) {
        base.OnPaint(e);
        var rnd = new Random(7);
        const int cols = 7, rows = 4;
        float w = ClientSize.Width / (float)cols, h = ClientSize.Height / (float)rows, r = Math.Min(w, h) * 0.42f;
        for (int y = 0; y < rows; y++) for (int x = 0; x < cols; x++) {
            int n = rnd.Next(3, 7);
            double turn = rnd.NextDouble() * Math.PI * 2, size = 0.6 + rnd.NextDouble() * 0.4;
            float cx = (x + 0.4f + (float)rnd.NextDouble() * 0.2f) * w, cy = (y + 0.4f + (float)rnd.NextDouble() * 0.2f) * h;
            var pts = new PointF[n];
            for (int i = 0; i < n; i++) {
                double a = turn + (i + rnd.NextDouble() * 0.5) * Math.PI * 2 / n, d = r * size * (0.6 + rnd.NextDouble() * 0.4);
                pts[i] = new PointF(cx + (float)(Math.Cos(a) * d), cy + (float)(Math.Sin(a) * d));
            }
            e.Graphics.FillPolygon(Brushes.Black, pts);
        }
    }
}
'@
    [void][System.Windows.Forms.Application]::SetHighDpiMode('PerMonitorV2')
    if (Test-LightLease) {
        Enable-DisplayHold
        $script:Behind = Test-QuestPcLocked
        if ($script:Behind) {
            Enter-Behind
        }
        else { foreach ($screen in [System.Windows.Forms.Screen]::AllScreens) {
            $f = [QuestLightForm]::new()
            $f.FormBorderStyle = 'None'; $f.StartPosition = 'Manual'; $f.BackColor = [System.Drawing.Color]::White
            $f.AutoScaleMode = 'None'; $f.Bounds = $screen.Bounds
            $l = [System.Windows.Forms.Label]::new()
            $l.Text = 'Lighting the room for the Quest. Click to close.'
            $l.ForeColor = [System.Drawing.Color]::Gray; $l.Dock = 'Bottom'; $l.Height = 60; $l.TextAlign = 'MiddleCenter'
            $f.Controls.Add($l)
            $f.add_Click({ Stop-LightByUser 'clicked' }); $l.add_Click({ Stop-LightByUser 'clicked' })
            $script:Forms += $f
        } }
        Show-Light
        Restore-WhiteLockPicture
        Request-Again
        $asked = (Get-Item -LiteralPath $script:Lease -ErrorAction SilentlyContinue).LastWriteTimeUtc
        while ($script:Lit -and (Test-LightLease)) {
            for ($i = 0; $i -lt 10; $i++) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 50 }
            # Asked, not SystemEvents.SessionSwitch: that handler never ran here (2026-12-25).
            $locked = Test-QuestPcLocked
            if ($locked -and -not $script:Behind -and (Test-WhiteLockPicture)) {
                foreach ($f in $script:Forms) { $f.Hide() }
                Enter-Behind
                Request-Again
                Write-QuestLog 'Room light: PC locked - stays on, behind the white lock screen picture.'
            }
            elseif ($locked -ne $script:Behind) { Stop-LightByUser $(if ($locked) { 'PC locked' } else { 'PC unlocked' }) }
            # "On" while it is on writes the lease again.
            $t = (Get-Item -LiteralPath $script:Lease -ErrorAction SilentlyContinue).LastWriteTimeUtc
            if ($script:Lit -and $t -and $t -ne $asked) {
                $asked = $t
                if ($script:Behind) { Enter-Behind }
                Request-Again
            }
            if ($script:Lit) { Update-Brightness }
        }
        Stop-Light 'done'
    }
} catch {
    Write-QuestLog "Room light: $($_.Exception.Message)"
} finally {
    Stop-Light 'stopped'
    foreach ($f in $script:Forms) { $f.Dispose() }
    Remove-Item -LiteralPath $script:OnFile -Force -ErrorAction SilentlyContinue
    $mutex.ReleaseMutex(); $mutex.Dispose()
}
