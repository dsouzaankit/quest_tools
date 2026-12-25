# quest_tools: the shared log. Dot-sourced by QuestTools.ps1.
# One log for every Quest helper (Loop Segments companion, 3d_playlist_local, these scripts), so the
# file keeps its old name. Initialize-QuestTools -LogPath changes it for this process.

$script:QuestLogPath = Join-Path $env:TEMP 'loopsegments-quest-lantab.log'
# Transcript of the last Connect-QuestUsbOrWifi.ps1 run; the control page shows it.
$script:QuestConnectOutputPath = Join-Path $env:TEMP 'quest-connect-last.txt'

# -Color: of the console line only.
function Write-QuestLog {
    param([string] $Message, [ConsoleColor] $Color)
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    try { Add-Content -LiteralPath $script:QuestLogPath -Value $line -Encoding utf8 } catch {}
    if ($PSBoundParameters.ContainsKey('Color')) { Write-Host "[quest] $Message" -ForegroundColor $Color }
    else { Write-Host "[quest] $Message" }
}

# One line in the console window of each process in -ProcessIds (the hidden helpers' own Write-Host is
# seen by nobody): Write-QuestConsoleLine.ps1, hidden and not waited for. Never throws.
function Write-QuestSessionConsole {
    param([int[]] $ProcessIds, [string] $Message, [ConsoleColor] $Color)
    $colorArgs = if ($PSBoundParameters.ContainsKey('Color')) { @('-Color', "$Color") } else { @() }
    $script = Join-Path (Split-Path -Parent $PSScriptRoot) 'Write-QuestConsoleLine.ps1'
    foreach ($id in @($ProcessIds | Where-Object { $_ -gt 0 } | Select-Object -Unique)) {
        try { [void](Start-QuestHiddenProcess -Script $script -Arguments (@('-ProcessId', "$id", '-Message', "[quest] $Message") + $colorArgs)) } catch {}
    }
}

# The sessions running now: the -ParentPid of every keep-awake helper (companion, workflows).
function Get-QuestSessionPids {
    try {
        return @(Get-CimInstance Win32_Process -Filter "Name = 'pwsh.exe'" -ErrorAction Stop |
                Where-Object { ([string]$_.CommandLine) -like '*-KeepAwakeSession*' } |
                ForEach-Object { if ($_.CommandLine -match '-ParentPid\s+"?(\d+)') { [int]$Matches[1] } } | Select-Object -Unique)
    } catch { return @() }
}
