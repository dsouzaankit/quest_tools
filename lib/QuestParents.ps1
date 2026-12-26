# quest_tools: the sessions a shared watcher runs for (Watch-QuestXrLock.ps1, Watch-QuestScreenLightKey.ps1
# dot-source it), as a JSON list in a file, one per watcher.
#
# An entry is "<process ID>:<start time, UTC ticks>": Windows gives the ID of an ended process to a new one,
# and with the ID alone the watcher would then never stop.

# '' = not running. Start time 0 = Windows does not tell it (a process with more rights).
function Get-QuestParentKey {
    param([int] $ProcessId)
    $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if (-not $p) { return '' }
    $ticks = 0
    try { if ($p.StartTime) { $ticks = $p.StartTime.ToUniversalTime().Ticks } } catch {}
    return "${ProcessId}:$ticks"
}

# The entries still running. One without a start time (older versions wrote those) does not count.
function Get-QuestLiveParents {
    param([string] $Path)
    try { $all = @(Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json) } catch { return @() }
    return @($all | Select-Object -Unique | Where-Object { "$_" -match '^(\d+):\d+$' -and (Get-QuestParentKey ([int]$Matches[1])) -eq "$_" })
}

# Adds -ProcessId (0 = none) and drops the ended ones; -Reset: drops all others.
function Add-QuestParent {
    param([string] $Path, [int] $ProcessId, [switch] $Reset)
    $keys = @(if (-not $Reset) { Get-QuestLiveParents $Path })
    if ($ProcessId -gt 0) { $keys += @(Get-QuestParentKey $ProcessId | Where-Object { $_ }) }
    ConvertTo-Json -InputObject @($keys | Select-Object -Unique) -Compress | Set-Content -LiteralPath $Path -Encoding ascii
}
