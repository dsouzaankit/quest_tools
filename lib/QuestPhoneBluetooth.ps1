# quest_tools: the iPhone's Bluetooth connection to this PC, for the control page's status line. Dot-sourced by
# QuestControlHost.ps1 only.
#
#   Get-QuestPhoneBluetoothStatus    { state, ageSec, lastOk, lastWhy, lastAtUtc }; returns at once
#
# Only looks, never connects: the iPhone ends a connection after about 6 s, which starts its automations. So
# "not connected" is normal, and the last real try (torch, hotspot hold, Wi-Fi reset) says more: windows_tools'
# Connect-Iphone leaves it in %TEMP%\windows-tools-phone-bluetooth.json.
# state: connected | paired | unpaired | off (this PC's Bluetooth) | stuck (Windows does not answer) | error | ''
# (not checked yet).

$script:QuestPhoneBtLastPath = Join-Path $env:TEMP 'windows-tools-phone-bluetooth.json'
$script:QuestPhoneBtJob = $null      # the look now running: Shell, Async, Since
$script:QuestPhoneBtState = ''
$script:QuestPhoneBtAt = [DateTime]::MinValue

# Runs in its own runspace: a Bluetooth that hangs must not freeze the page.
$script:QuestPhoneBtLook = {
    param([string] $PhoneName)
    if (-not ('QuestBt' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class QuestBt {
    [StructLayout(LayoutKind.Sequential)] struct RadioParams { public int Size; }
    [StructLayout(LayoutKind.Sequential)] struct SearchParams {
        public int Size; public int Authenticated, Remembered, Unknown, Connected, Inquiry; public byte Timeout; public IntPtr Radio; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct DeviceInfo {
        public int Size; public ulong Address; public uint Class; public int Connected, Remembered, Authenticated;
        public long Seen1, Seen2, Used1, Used2;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 248)] public string Name; }
    [DllImport("bluetoothapis.dll", SetLastError = true)] static extern IntPtr BluetoothFindFirstRadio(ref RadioParams p, out IntPtr radio);
    [DllImport("bluetoothapis.dll")] static extern bool BluetoothFindRadioClose(IntPtr find);
    [DllImport("bluetoothapis.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr BluetoothFindFirstDevice(ref SearchParams p, ref DeviceInfo d);
    [DllImport("bluetoothapis.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool BluetoothFindNextDevice(IntPtr find, ref DeviceInfo d);
    [DllImport("bluetoothapis.dll")] static extern bool BluetoothFindDeviceClose(IntPtr find);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    // null = Bluetooth is off. Else "1|name" (connected) or "0|name" for each paired device.
    public static string[] Paired() {
        var rp = new RadioParams { Size = Marshal.SizeOf(typeof(RadioParams)) };
        IntPtr radio, fr = BluetoothFindFirstRadio(ref rp, out radio);
        if (fr == IntPtr.Zero) return null;
        BluetoothFindRadioClose(fr);
        var list = new List<string>();
        try {
            var sp = new SearchParams { Size = Marshal.SizeOf(typeof(SearchParams)), Authenticated = 1, Remembered = 1, Connected = 1, Radio = radio };
            var d = new DeviceInfo { Size = Marshal.SizeOf(typeof(DeviceInfo)) };
            IntPtr fd = BluetoothFindFirstDevice(ref sp, ref d);
            if (fd == IntPtr.Zero) return list.ToArray();
            do { if (d.Authenticated != 0) list.Add((d.Connected != 0 ? "1|" : "0|") + d.Name); } while (BluetoothFindNextDevice(fd, ref d));
            BluetoothFindDeviceClose(fd);
        } finally { CloseHandle(radio); }
        return list.ToArray();
    }
}
'@
    }
    $all = [QuestBt]::Paired()
    if ($null -eq $all) { return 'off' }
    # Same rule as windows_tools' Test-PhoneName: no name set = any iPhone; both apostrophes are the same.
    $want = $PhoneName.Trim() -replace "[\u2018\u2019]", "'"
    $mine = @($all | Where-Object { $n = $_.Substring(2).Trim() -replace "[\u2018\u2019]", "'"; if ($want) { $n -eq $want } else { $n -match 'iPhone' } })
    if (-not $mine.Count) { return 'unpaired' }
    if (@($mine | Where-Object { $_.StartsWith('1') }).Count) { return 'connected' }
    return 'paired'
}

# Starts a look when the last one is 4 s old, and takes the result of the one before.
function Update-QuestPhoneBluetooth {
    $now = [DateTime]::UtcNow
    $j = $script:QuestPhoneBtJob
    if ($j) {
        if (-not $j.Async.IsCompleted) {
            # One hanging look is enough: no second one until it ends.
            if (($now - $j.Since).TotalSeconds -ge 10) { $script:QuestPhoneBtState = 'stuck'; $script:QuestPhoneBtAt = $now }
            return
        }
        try { $script:QuestPhoneBtState = [string](@($j.Shell.EndInvoke($j.Async)) | Select-Object -Last 1) } catch { $script:QuestPhoneBtState = 'error' }
        $script:QuestPhoneBtAt = $j.Since
        $j.Shell.Dispose()
        $script:QuestPhoneBtJob = $null
    }
    if (($now - $script:QuestPhoneBtAt).TotalSeconds -lt 4) { return }
    $ps = [powershell]::Create()
    [void]$ps.AddScript($script:QuestPhoneBtLook.ToString()).AddArgument([string]$env:WINDOWS_TOOLS_PHONE_NAME)
    $script:QuestPhoneBtJob = [pscustomobject]@{ Shell = $ps; Async = $ps.BeginInvoke(); Since = $now }
}

function Get-QuestPhoneBluetoothStatus {
    try { Update-QuestPhoneBluetooth } catch { $script:QuestPhoneBtState = 'error'; $script:QuestPhoneBtAt = [DateTime]::UtcNow }
    $o = [ordered]@{ state = $script:QuestPhoneBtState; ageSec = $null; lastOk = $null; lastWhy = ''; lastAtUtc = $null }
    if ($o.state) { $o.ageSec = [int]([DateTime]::UtcNow - $script:QuestPhoneBtAt).TotalSeconds }
    try {
        $f = Get-Item -LiteralPath $script:QuestPhoneBtLastPath -ErrorAction Stop
        $l = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json
        $o.lastOk = [bool]$l.ok; $o.lastWhy = [string]$l.why; $o.lastAtUtc = $f.LastWriteTimeUtc.ToString('o')
    } catch {}
    return $o
}
