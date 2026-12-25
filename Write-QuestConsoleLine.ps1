<#
.SYNOPSIS
  Print one line in another process's console window (a workflow's or the companion's).

.DESCRIPTION
  The Quest helpers run hidden, so their Write-Host is seen by nobody. Write-QuestSessionConsole
  (lib\QuestLog.ps1) starts this, hidden, for the few lines worth showing in the session's own window.
  A process of its own because it has to leave its console to attach to the other one. Attached only
  for the write, with Ctrl+C ignored meanwhile. -Color: text colour of the line (the window's own is
  put back after it). A process with no console, or gone: nothing happens.
  Exit codes: 0 written, 1 not attached, 3 write failed.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [int] $ProcessId,
    [Parameter(Mandatory)] [string] $Message,
    [ConsoleColor] $Color
)

Add-Type -Namespace QuestTools -Name ConsoleLine -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)]
public struct Info { public short SizeX, SizeY, CurX, CurY; public ushort Attr; public short L, T, R, B, MaxX, MaxY; }
[DllImport("kernel32.dll")] static extern bool FreeConsole();
[DllImport("kernel32.dll")] static extern bool AttachConsole(uint pid);
[DllImport("kernel32.dll")] static extern bool SetConsoleCtrlHandler(IntPtr handler, bool add);
[DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
[DllImport("kernel32.dll")] static extern bool GetConsoleScreenBufferInfo(IntPtr h, out Info i);
[DllImport("kernel32.dll")] static extern bool SetConsoleTextAttribute(IntPtr h, ushort attr);
[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr sec, uint mode, uint flags, IntPtr template);
[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool WriteConsoleW(IntPtr h, string s, uint n, out uint written, IntPtr reserved);
public static int Write(uint pid, string text, int color) {
    FreeConsole();
    if (!AttachConsole(pid)) return 1;
    try {
        SetConsoleCtrlHandler(IntPtr.Zero, true);
        IntPtr h = CreateFileW("CONOUT$", 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
        if (h == new IntPtr(-1)) return 3;
        try {
            Info i; uint n;
            // Not at the start of a line (a progress line is being drawn): start a new one.
            bool known = GetConsoleScreenBufferInfo(h, out i);
            string s = (known && i.CurX > 0 ? "\r\n" : "") + text + "\r\n";
            // color -1: the window's current one. Only the text colour (low 4 bits) changes.
            bool tint = known && color >= 0 && SetConsoleTextAttribute(h, (ushort)((i.Attr & 0xFFF0) | color));
            try { return WriteConsoleW(h, s, (uint)s.Length, out n, IntPtr.Zero) ? 0 : 3; }
            finally { if (tint) SetConsoleTextAttribute(h, i.Attr); }
        } finally { CloseHandle(h); }
    } finally { FreeConsole(); }
}
'@
# [Environment]::Exit: PowerShell's own exit would touch the console this process no longer has.
$tint = if ($PSBoundParameters.ContainsKey('Color')) { [int]$Color } else { -1 }
[Environment]::Exit([QuestTools.ConsoleLine]::Write([uint32]$ProcessId, $Message, $tint))
