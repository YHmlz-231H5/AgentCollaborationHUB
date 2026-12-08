#requires -Version 7.0
<#
.SYNOPSIS  持久监听（后台作业用）：内部循环 Watch，收到"发给我的消息"才退出。
.DESCRIPTION
  - 单实例：.watch-<agent>.lock 用 OpenOrCreate + FileShare.None 持有到进程结束；
    第二个实例只看这个 lock 能否打开，不看 pid 是否存活，也不用 CreateNew。
  - .watch-<agent>.pid 只写数字，给 health 读；进程退出时尽量删除。
  - 心跳：.heartbeat-<agent>，每轮写 UTC 时间 + round。
  - 退出码：0=命中消息；2=通道脚本报错；3=已有实例/拿不到 lock。
  - 用法（放进托管后台作业）：
      pwsh -NoProfile -File .\watch-loop.ps1 -Agent ds
#>
param(
  [Parameter(Mandatory=$true)][string]$Agent,
  [string]$Root = $PSScriptRoot,
  [int]$IntervalSec = 15,
  [int]$TimeoutSec = 280,
  [ValidateSet('poll','auto')][string]$WaitMode = 'poll'
)

$ErrorActionPreference = 'Continue'
$PSNativeCommandUseErrorActionPreference = $false

$Agent = $Agent.Trim().ToLowerInvariant()
if ($Agent -notmatch '^[a-z0-9_]{1,20}$') { Write-Output ("WATCHLOOP_ERROR bad agent: " + $Agent); exit 2 }
$chan = Join-Path $Root 'channel.ps1'
if (-not (Test-Path -LiteralPath $chan)) { Write-Output ("WATCHLOOP_ERROR channel.ps1 not found: " + $chan); exit 2 }

$lockPath = Join-Path $Root ('.watch-' + $Agent + '.lock')
$pidPath  = Join-Path $Root ('.watch-' + $Agent + '.pid')
$hbPath   = Join-Path $Root ('.heartbeat-' + $Agent)

$lock = $null
try {
  $lock = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
} catch {
  Write-Output ("WATCHLOOP_ALREADY_RUNNING lock=" + $lockPath)
  exit 3
}

$round = 0
$exitCode = 0
try {
  [System.IO.File]::WriteAllText($pidPath, [string]$PID, [System.Text.Encoding]::ASCII)
  Write-Output ("WATCHLOOP_READY agent=" + $Agent + " pid=" + $PID + " root=" + $Root)
  [Console]::Out.Flush()

  while ($true) {
    $round++
    try {
      $stamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss') + 'Z'
      [System.IO.File]::WriteAllText($hbPath, ($stamp + ' round=' + $round + ' state=watching'), [System.Text.Encoding]::ASCII)
    } catch {}

    $out = & pwsh -NoProfile -File $chan -Mode Watch -Agent $Agent -IntervalSec $IntervalSec -TimeoutSec $TimeoutSec -WaitMode $WaitMode 2>&1
    $code = $LASTEXITCODE
    $lines = @($out | ForEach-Object { [string]$_ })
    $msgs = @($lines | Where-Object { $_ -match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z \| \d{4,5} \| ' })
    if ($msgs.Count -gt 0) {
      Write-Output ("WATCHLOOP_HIT round=" + $round)
      $msgs | ForEach-Object { Write-Output $_ }
      $exitCode = 0
      break
    }

    $errs = @($lines | Where-Object { $_ -and $_ -notmatch '^WATCH_TIMEOUT' })
    if ($code -ne 0 -or $errs.Count -gt 0) {
      Write-Output ("WATCHLOOP_ERROR round=" + $round + " exit=" + $code)
      $errs | ForEach-Object { Write-Output $_ }
      $exitCode = 2
      break
    }
  }
}
finally {
  try { $lock.Dispose() } catch {}
  try {
    $cur = Get-Content -LiteralPath $pidPath -Raw -ErrorAction SilentlyContinue
    if ($cur -and $cur.Trim() -eq [string]$PID) { Remove-Item -LiteralPath $pidPath -Force -ErrorAction SilentlyContinue }
  } catch {}
}
exit $exitCode
