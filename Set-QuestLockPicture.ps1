<#
.SYNOPSIS
  The lock screen's picture: white with the room light page's black shapes (a lamp for a dark room, behind the
  clock) without widgets, or back to your own.

.DESCRIPTION
  -State On saves what the lock screen shows now (picture, Windows Spotlight, widgets such as the news) in
  %TEMP%\quest-room-light\lock-before.json, turns Spotlight and the widgets off and sets the white picture;
  -State Off puts it all back. On while it is on, and Off while it is off, change nothing. README, "Room light".

  Windows PowerShell 5.1: PowerShell 7 cannot reach the Windows API for it, and starts 5.1 here.
  Exit codes: 0 done, 1 not done (logged).

.EXAMPLE
  .\Set-QuestLockPicture.ps1 -State Off
#>
[CmdletBinding()]
param([Parameter(Mandatory)] [ValidateSet('On', 'Off')] [string] $State)

if ($PSVersionTable.PSVersion.Major -ge 6) {
    & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $PSCommandPath -State $State
    exit $LASTEXITCODE
}
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\QuestLog.ps1')
$dir = Join-Path $env:TEMP 'quest-room-light'
$saved = Join-Path $dir 'lock-before.json'
$white = Join-Path $dir 'white.png'
$spotlight = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
# Off while the picture is white. One that this Windows does not have is left alone.
$settings = [ordered]@{
    RotatingLockScreenEnabled        = $spotlight
    RotatingLockScreenOverlayEnabled = $spotlight
    LockScreenWidgetsEnabled         = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lock Screen'
}

# The main screen in real pixels, whatever its scaling, so that Windows neither crops nor stretches the shapes.
function Get-ScreenSize {
    Add-Type -Namespace QuestTools -Name ScreenSize -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr w);
[DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr w, IntPtr dc);
[DllImport("gdi32.dll")] public static extern int GetDeviceCaps(IntPtr dc, int i);
'@
    $dc = [QuestTools.ScreenSize]::GetDC([IntPtr]::Zero)
    # DESKTOPHORZRES, DESKTOPVERTRES
    $w = [QuestTools.ScreenSize]::GetDeviceCaps($dc, 118); $h = [QuestTools.ScreenSize]::GetDeviceCaps($dc, 117)
    [void][QuestTools.ScreenSize]::ReleaseDC([IntPtr]::Zero, $dc)
    if ($w -lt 640 -or $h -lt 480) { $w = 1920; $h = 1080 }
    return $w, $h
}

function Set-LockImage {
    param([string] $Path)
    $as = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 }
    $open = ($as | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0].MakeGenericMethod([Windows.Storage.StorageFile])
    $act = ($as | Where-Object { -not $_.IsGenericMethod })[0]
    $f = $open.Invoke($null, @([Windows.Storage.StorageFile]::GetFileFromPathAsync($Path)))
    if (-not $f.Wait(10000)) { throw 'The picture could not be opened.' }
    $s = $act.Invoke($null, @([Windows.System.UserProfile.LockScreen]::SetImageFileAsync($f.Result)))
    if (-not $s.Wait(15000)) { throw 'Windows did not take the picture in 15 s.' }
}

$mutex = New-Object System.Threading.Mutex($false, 'Local\QuestLockPicture')
try { [void]$mutex.WaitOne(30000) } catch [System.Threading.AbandonedMutexException] {}
try {
    if (($State -eq 'On') -eq (Test-Path -LiteralPath $saved)) { exit 0 }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime, System.Drawing
    [void][Windows.System.UserProfile.LockScreen, Windows.System.UserProfile, ContentType = WindowsRuntime]
    [void][Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
    if ($State -eq 'On') {
        [void](New-Item -ItemType Directory -Force -Path $dir)
        $before = @{ image = [string][Windows.System.UserProfile.LockScreen]::OriginalImageFile }
        # Ours already (the saved file was lost): Off then goes to the Windows default.
        if ($before.image -like '*/quest-room-light/white.png') { $before.image = '' }
        foreach ($n in $settings.Keys) { $before[$n] = (Get-ItemProperty -Path $settings[$n] -ErrorAction SilentlyContinue).$n }
        Add-Type -Path (Join-Path $PSScriptRoot 'lib\QuestLightShapes.cs') -ReferencedAssemblies System.Drawing
        $w, $h = Get-ScreenSize
        $b = New-Object System.Drawing.Bitmap $w, $h
        $g = [System.Drawing.Graphics]::FromImage($b)
        $g.Clear([System.Drawing.Color]::White)
        [QuestLightShapes]::Draw($g, $w, $h, $true); $g.Dispose()
        $b.Save($white, [System.Drawing.Imaging.ImageFormat]::Png); $b.Dispose()
        # Before the first change, so that Off can always go back.
        $before | ConvertTo-Json | Set-Content -LiteralPath $saved -Encoding UTF8
        foreach ($n in $settings.Keys) { if ($null -ne $before[$n]) { Set-ItemProperty -Path $settings[$n] -Name $n -Value 0 } }
        Set-LockImage $white
        Write-QuestLog 'Lock screen picture: white.'
    } else {
        $before = Get-Content -LiteralPath $saved -Raw | ConvertFrom-Json
        $path = ''
        try { $path = ([Uri]$before.image).LocalPath } catch {}
        if (-not $path -or -not (Test-Path -LiteralPath $path)) { $path = Join-Path $env:SystemRoot 'Web\Screen\img100.jpg' }
        Set-LockImage $path
        foreach ($n in $settings.Keys) { if ($null -ne $before.$n) { Set-ItemProperty -Path $settings[$n] -Name $n -Value ([int]$before.$n) } }
        Remove-Item -LiteralPath $saved -Force
        Write-QuestLog "Lock screen picture: back to yours$(if ($before.RotatingLockScreenEnabled) { ' (Windows Spotlight)' })."
    }
    exit 0
} catch {
    Write-QuestLog "Lock screen picture: $State failed - $($_.Exception.Message)"
    exit 1
} finally { try { $mutex.ReleaseMutex() } catch {}; $mutex.Dispose() }
