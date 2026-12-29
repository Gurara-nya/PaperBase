<#
.SYNOPSIS
Registers and starts the background Windows Scheduled Task `PaperBase-Codex-Worker`
so Android / macOS / Windows PaperBase clients can remotely trigger local Codex analysis 24/7
whenever this PC is powered on.
#>

param(
    [string]$TaskName = "PaperBase-Codex-Worker",
    [string]$RepoRoot = "G:\Tools\PaperBase",
    [string]$WorkerName = ""
)

$ErrorActionPreference = "Stop"

$pythonExe = (Get-Command pythonw.exe -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (-not $pythonExe) {
    $pythonExe = (Get-Command python.exe -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $pythonExe) {
    throw "未找到 python.exe / pythonw.exe，请先安装 Python 3.11+"
}

$workerScript = Join-Path $RepoRoot "server\paperbase_codex_worker.py"
if (-not (Test-Path $workerScript)) {
    throw "未找到脚本：$workerScript"
}

$logDir = Join-Path $RepoRoot "library\index"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$logFile = Join-Path $logDir "codex_worker.log"

$launcherPs1 = Join-Path $logDir "run_codex_worker_bg.ps1"
$extraArg = if ($WorkerName.Trim()) { " --worker-name `"$($WorkerName.Trim())`"" } else { "" }

@"
`$ErrorActionPreference = 'Continue'
`$env:PYTHONUTF8 = '1'
`$python = '$pythonExe'
if (`$python -like '*pythonw.exe') {
    `$pyConsole = Join-Path (Split-Path `$python) 'python.exe'
    if (Test-Path `$pyConsole) { `$python = `$pyConsole }
}
& `$python -u '$workerScript' --workdir '$RepoRoot' --log-file '$logFile'$extraArg
"@ | Set-Content -Path $launcherPs1 -Encoding UTF8

$action = New-ScheduledTaskAction `
    -Execute "powershell.exe" `
    -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$launcherPs1`"" `
    -WorkingDirectory $RepoRoot

$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 5 `
    -RestartInterval (New-TimeSpan -Minutes 1) `
    -MultipleInstances IgnoreNew

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger $trigger `
    -Settings $settings `
    -Description "PaperBase remote Codex analysis worker daemon (connects to 2TB NAS queue)" `
    -Force | Out-Null

Start-ScheduledTask -TaskName $TaskName
Start-Sleep -Seconds 2
$info = Get-ScheduledTask -TaskName $TaskName
Write-Host "Task '$TaskName' registered & started. State=$($info.State) | Log=$logFile"
