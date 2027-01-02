# quest_tools: generic Meta Quest headset helpers over adb (Windows, PowerShell 7).
#
# Dot-source this file at the top level of your script (not inside a function): every helper lands
# in your script scope and shares its $script: state.
#
#   . (Join-Path $questToolsRepo 'QuestTools.ps1')
#   Initialize-QuestTools -AdbExe $cfgAdbExe -QuestHost $cfgHost   # all optional
#   $script:Adb = Find-QuestAdbExe                                  # needed before Invoke-Adb
#   $dev = Get-OnlineQuestSerial; if (-not $dev) { $dev = Connect-Quest }
#
# lib\QuestLog.ps1       Write-QuestLog (%TEMP%\loopsegments-quest-lantab.log), Write-QuestSessionConsole
#                        (a line in a session's own console window)
# lib\QuestAdbServer.ps1 Reset-QuestAdbServer (incl. a stuck server), Start-QuestAdbServerDetached
# lib\QuestAdb.ps1       Find-QuestAdbExe, Invoke-Adb, Get-/Find-OnlineQuestSerial, Connect-Quest (last
#                        address, questAdbHost, mDNS, adb server restart), Connect-QuestWifiFromUsb
#                        (on USB: port read there, connected over Wi-Fi too), Repair-QuestAdbStuckServer,
#                        Get-QuestAdbTransports (online Wi-Fi and USB entries), Get-QuestWakefulness,
#                        Test-QuestAsleep, Test-QuestHeadsetWorn, Save-QuestAdbStatus, Get-AdbMessage,
#                        Get-QuestTrackingLostSeconds (position tracking lost, mostly a dark room)
# lib\QuestDevice.ps1    proximity sensor (Invoke-Quest{Enable,Disable,Toggle}Proximity), keep-awake
#                        (Invoke-QuestKeepAwakeSession), sensor on by gesture until the next wake-up
#                        (Invoke-/Update-/Get-QuestSensorRelease), Invoke-QuestWifiOff
# lib\QuestBrowser.ps1   Quest Browser process / activity checks, Close-QuestBrowserIfEmpty
# lib\QuestDevTools.ps1  Quest Browser over its DevTools socket: tabs, CDP, chrome://flags, history,
#                        Recently closed
# lib\QuestOrigins.ps1   shared list of origins opened in Quest Browser by any project
#                        (Register-QuestBrowserOrigin, Get-QuestRegisteredOrigins): every cleanup uses it
# lib\QuestPc.ps1        this PC as the headset sees it: Get-QuestPcAddress, Resolve-QuestPcHost (its name
#                        when the headset resolves it); Get-QuestWifiState;
#                        Start-QuestHiddenProcess, Get-QuestPwshExe, Test-QuestPcLocked
# lib\QuestRoomLight.ps1 Set-QuestRoomLight, Start-QuestPhoneTorch: light for a dark room, by hand (the
#                        control page's tile; Show-QuestRoomLight.ps1, Invoke-QuestPhoneTorch.ps1)
# lib\QuestPhoneBluetooth.ps1 the iPhone's Bluetooth status for the control page (loaded by its host only)
# lib\QuestParents.ps1   the sessions a shared watcher runs for (loaded by the two watchers only)
# lib\QuestOpen.ps1      Wait-QuestHeadsetAwake, Open-QuestPage (Push to Quest: registered, normal or
#                        signed in, isSecureContext + insecure-origin flag fix)
# lib\QuestCleanup.ps1   Invoke-QuestBrowserCleanup: close our tabs, delete our history and Recently
#                        closed items, close the browser when empty (Clear-QuestHistoryAndClosed)
# lib\QuestHelperPage.ps1 the sweep's helper page: Resolve-QuestHelperUrl (a project's page, else one
#                        served from this PC)
# lib\QuestHistoryRetry.ps1 after-quit history helper: Start-QuestHistoryRetry hands a failed delete
#                        to Invoke-QuestHistoryRetry.ps1 (detached; deletes once the headset is worn),
#                        Stop-QuestHistoryRetry, Get-QuestHistoryRetryProcesses
# lib\QuestSkybox.ps1    SKYBOX VR Player: add / update / remove a WebDAV server in its database
# lib\QuestSettings.ps1  Get-QuestToolsSettings (quest-tools.json, falling back to the older
#                        loop-segments-windows.json quest* keys), Initialize-QuestToolsFromSettings
# lib\QuestControl.ps1   the shared Quest control page (QuestControlHost.ps1): Register-QuestControlTiles,
#                        Open-QuestControlPage, Get-QuestControlPcLink, Get-QuestControlToken,
#                        Show-QuestControlTab, Enable-QuestControlVoice
# lib\QuestReopen.ps1    our pages in a new window after position tracking was lost (Update-QuestTrackingWatch,
#                        Invoke-QuestReopenPages), or asked for by voice (Start-QuestWindowsReset)
# lib\QuestSession.ps1   end-of-session cleanup: Invoke-QuestSessionCleanup (tabs, history, sensor, Wi-Fi)
# lib\QuestMediaActivity.ps1 "our page is playing": Set-/Get-QuestMediaActivity (one file per owner)
#
# State shared across processes (keep these names: a running caller and a newer one must agree):
#   %TEMP%\loopsegments-quest-last-adb.txt    last ip:port the headset was on adb at
#   %TEMP%\quest-adb-status.json             how the headset is on adb, for the control page (keep-awake loops)
#   %TEMP%\quest-tracking-lost.txt          since when the headset does not know its position (QuestAdb.ps1)
#   %TEMP%\quest-windows-reset.txt           what the last "reset windows" says (QuestReopen.ps1)
#   %TEMP%\quest-reopened.txt                its time = our pages last reopened after that (QuestReopen.ps1)
#   %TEMP%\quest-last-seen.txt               its time = when a keep-awake loop last had the headset on adb
#   %TEMP%\loopsegments-adb-rediscover.txt    last adb server restart for mDNS rediscovery
#   %TEMP%\loopsegments-adb-stuck-reset.txt   last stuck-server reset
#   %TEMP%\loopsegments-skybox-webdav.json    SKYBOX servers this PC added
#   %TEMP%\quest-sensor-release.json          sensor turned on by gesture, until the next wake-up (QuestDevice.ps1)
#   %TEMP%\quest-browser-origins.json         origins opened in Quest Browser (QuestOrigins.ps1)
#   %TEMP%\loopsegments-quest-history-pending.json  the delete the after-quit helper waits to do
#   %TEMP%\quest-room-light\                  lease, old brightness (QuestRoomLight.ps1), your lock screen picture
#                                             (Set-QuestLockPicture.ps1)
#   %TEMP%\quest-phone-torch.txt              last iPhone torch and its result (QuestRoomLight.ps1)
#   %TEMP%\windows-tools-phone-bluetooth.json  last Bluetooth connection to the iPhone (written by windows_tools)
#   %TEMP%\quest-connect-last.txt             output of the last Connect-QuestUsbOrWifi.ps1 run (QuestLog.ps1)
#   %TEMP%\quest-media-activity-<owner>.json  last media request a project's page made (QuestMediaActivity.ps1)

# Defaults (Initialize-QuestTools overrides them).
$script:QtAdbExe = ''
$script:QtSerial = ''
$script:QtHost = ''
$script:QtPort = 5555
$script:QtBrowserPackage = 'com.oculus.browser'
if (-not (Get-Variable -Name AdbRediscoverSec -Scope Script -ErrorAction SilentlyContinue)) { $script:AdbRediscoverSec = 60 }
if (-not (Get-Variable -Name Adb -Scope Script -ErrorAction SilentlyContinue)) { $script:Adb = $null }
$script:LastConnectMsg = ''

foreach ($qtLib in 'QuestLog', 'QuestSettings', 'QuestAdbServer', 'QuestAdb', 'QuestDevice', 'QuestBrowser', 'QuestDevTools', 'QuestOrigins', 'QuestPc', 'QuestRoomLight', 'QuestOpen', 'QuestHelperPage', 'QuestCleanup', 'QuestHistoryRetry', 'QuestSkybox', 'QuestControl', 'QuestReopen', 'QuestSession', 'QuestMediaActivity') {
    . (Join-Path $PSScriptRoot "lib\$qtLib.ps1")
}
Remove-Variable -Name qtLib -ErrorAction SilentlyContinue

# Settings for the helpers. Empty / 0 = keep the default:
#   -AdbExe        adb.exe to use (else PATH, Android SDK, WinGet, Meta Quest Developer Hub)
#   -Serial        only this adb serial counts as the headset
#   -QuestHost     `adb connect <QuestHost>:<Port>` before mDNS (default port 5555)
#   -RediscoverSec restart the adb server after this many seconds without the headset (0 = never)
#   -LogPath       log file (default %TEMP%\loopsegments-quest-lantab.log)
function Initialize-QuestTools {
    param(
        [string] $AdbExe = '',
        [string] $Serial = '',
        [string] $QuestHost = '',
        [int] $Port = 0,
        [Nullable[int]] $RediscoverSec = $null,
        [string] $LogPath = ''
    )
    $script:QtAdbExe = [string]$AdbExe
    $script:QtSerial = [string]$Serial
    $script:QtHost = [string]$QuestHost
    $script:QtPort = if ($Port -gt 0) { $Port } else { 5555 }
    if ($null -ne $RediscoverSec) { $script:AdbRediscoverSec = [int]$RediscoverSec }
    if ($LogPath) { $script:QuestLogPath = $LogPath }
}
