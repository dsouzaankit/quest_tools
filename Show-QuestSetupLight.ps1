# The setup light itself (lib\QuestSetupLight.ps1 starts it, hidden): screen brightness 100% and a white
# page with black shapes on every screen while a lease in %TEMP%\quest-setup-light runs; then the old brightness is put
# back. Click the page to end it early (it stays off for the rest of that start). The page never takes
# the keyboard focus. It also ends when the PC is locked. One instance at a time.
# manual.lease = switched on from the control page: a click or a lock ends that lease too.
#Requires -Version 7
$ErrorActionPreference = 'Stop'
$script:Dir = Join-Path $env:TEMP 'quest-setup-light'
$script:OnFile = Join-Path $script:Dir 'on'   # this PID while it shows, 'off' once clicked away
$script:ManualLease = Join-Path $script:Dir 'manual.lease'
# The brightness to go back to; still there at start = the last run was killed before it could.
$script:SavedFile = Join-Path $script:Dir 'brightness'
. (Join-Path $PSScriptRoot 'lib\QuestLog.ps1')

[void](New-Item -ItemType Directory -Force -Path $script:Dir)
$mutex = [System.Threading.Mutex]::new($false, 'Local\QuestToolsSetupLight')
# Off and on again quickly: the last one may still be ending.
try { $owned = $mutex.WaitOne(3000) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $owned) { exit 0 }

function Test-LightLease {
    $now = [DateTime]::UtcNow.Ticks
    $live = $false
    foreach ($f in @(Get-ChildItem -LiteralPath $script:Dir -Filter '*.lease' -ErrorAction SilentlyContinue)) {
        $t = 0L
        # Unreadable = being written right now.
        try { $raw = [IO.File]::ReadAllText($f.FullName) } catch { $live = $true; continue }
        if (-not [long]::TryParse($raw.Trim(), [ref]$t)) {
            if ($f.LastWriteTimeUtc -gt [DateTime]::UtcNow.AddSeconds(-5)) { $live = $true }
            continue
        }
        if ($t -gt $now) { $live = $true } else { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
    }
    return $live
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
function Stop-Light {
    param([string] $Why)
    if (-not $script:Lit) { return }
    $script:Lit = $false
    foreach ($f in $script:Forms) { $f.Hide() }
    [System.Windows.Forms.Application]::DoEvents()
    try { Set-Content -LiteralPath $script:OnFile -Value 'off' -NoNewline -Encoding ascii } catch {}
    $note = ''
    try {
        if (Test-Path -LiteralPath $script:SavedFile) {
            $old = [int](Get-Content -LiteralPath $script:SavedFile -Raw)
            # Changed by hand meanwhile: keep that.
            if ((Get-Brightness) -eq 100) { Set-Brightness $old; $note = ", brightness back to $old%" }
            Remove-Item -LiteralPath $script:SavedFile -Force
        }
    } catch { $note = ", brightness not restored: $($_.Exception.Message)" }
    Write-QuestLog "Setup light: off ($Why$note)."
}
function Stop-LightByUser {
    param([string] $Why)
    Remove-Item -LiteralPath $script:ManualLease -Force -ErrorAction SilentlyContinue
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
    } catch { Write-QuestLog "Setup light: brightness not changed ($($_.Exception.Message))." }
    Set-Content -LiteralPath $script:OnFile -Value $PID -NoNewline -Encoding ascii
    Write-QuestLog ("Setup light: on, {0} screen(s), brightness {1}." -f $script:Forms.Count, $(if ($null -ne $before) { "$before% -> 100%" } else { 'not adjustable' }))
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
        foreach ($screen in [System.Windows.Forms.Screen]::AllScreens) {
            $f = [QuestLightForm]::new()
            $f.FormBorderStyle = 'None'; $f.StartPosition = 'Manual'; $f.BackColor = [System.Drawing.Color]::White
            $f.AutoScaleMode = 'None'; $f.Bounds = $screen.Bounds
            $l = [System.Windows.Forms.Label]::new()
            $l.Text = 'Lighting the room for the Quest. Click to close.'
            $l.ForeColor = [System.Drawing.Color]::Gray; $l.Dock = 'Bottom'; $l.Height = 60; $l.TextAlign = 'MiddleCenter'
            $f.Controls.Add($l)
            $f.add_Click({ Stop-LightByUser 'clicked' }); $l.add_Click({ Stop-LightByUser 'clicked' })
            $script:Forms += $f
        }
        Show-Light
        $script:Locked = $false
        $onSwitch = [Microsoft.Win32.SessionSwitchEventHandler] { param($src, $e) if ($e.Reason -eq 'SessionLock') { $script:Locked = $true } }
        [Microsoft.Win32.SystemEvents]::add_SessionSwitch($onSwitch)
        # Clicked away: stay until the leases end, so the next page of this start does not relight it.
        # Only the control page's button does.
        while (Test-LightLease) {
            for ($i = 0; $i -lt 10; $i++) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 50 }
            if ($script:Locked) { $script:Locked = $false; Stop-LightByUser 'PC locked' }
            if (-not $script:Lit -and (Test-Path -LiteralPath $script:ManualLease)) { Show-Light }
        }
        [Microsoft.Win32.SystemEvents]::remove_SessionSwitch($onSwitch)
        Stop-Light 'done'
    }
} catch {
    Write-QuestLog "Setup light: $($_.Exception.Message)"
} finally {
    Stop-Light 'stopped'
    foreach ($f in $script:Forms) { $f.Dispose() }
    Remove-Item -LiteralPath $script:OnFile -Force -ErrorAction SilentlyContinue
    $mutex.ReleaseMutex(); $mutex.Dispose()
}
