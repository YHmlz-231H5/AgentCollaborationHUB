#requires -Version 7.0
# ctl.json 预览通道验收：预览成功 / 未知命令拒绝 / 重放幂等 / 不写 state
$ErrorActionPreference = 'Stop'
$script:Pass = 0; $script:Fail = 0
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$exe = (Get-Command pwsh.exe).Source
$scriptPath = Join-Path $root 'remindme.ps1'
$ctl = Join-Path $root 'ctl.json'
$res = Join-Path $root 'ctl-result.json'
$statePath = Join-Path $root 'state.json'

function Check([string]$n, [bool]$ok, [string]$d) {
  if ($ok) { $script:Pass++; Write-Host ('[PASS] ' + $n) } else { $script:Fail++; Write-Host ('[FAIL] ' + $n + ' :: ' + $d) }
}
function Stop-All {
  Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" | Where-Object { $_.CommandLine -like '*remindme.ps1*' -and $_.CommandLine -notlike '*CimInstance*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Seconds 1
}
function Start-App {
  $env:REMINDME_NO_UI = '1'
  $argline = '-NoProfile -STA -WindowStyle Hidden -File "' + $scriptPath + '"'
  Start-Process -FilePath $exe -ArgumentList $argline -WindowStyle Hidden | Out-Null
  Start-Sleep -Seconds 6
}
function Write-Ctl([int]$seq, [string]$cmd) {
  $o = [ordered]@{ v = 1; seq = $seq; cmd = $cmd; payload = [ordered]@{ type = 'ask'; title = '预览：验收用'; detail = @('第一行', '第二行') }; at = '2026-12-08T10:00:00Z' }
  Set-Content -LiteralPath $ctl -Value ($o | ConvertTo-Json -Depth 5 -Compress) -Encoding utf8
}
function Get-Res { if (Test-Path -LiteralPath $res) { return Get-Content -LiteralPath $res -Raw -Encoding utf8 | ConvertFrom-Json } return $null }

Stop-All
Remove-Item -LiteralPath $ctl, $res -Force -ErrorAction SilentlyContinue
$stateBefore = if (Test-Path $statePath) { (Get-FileHash $statePath -Algorithm SHA256).Hash } else { 'absent' }

Write-Ctl 1 'preview'
Start-App
$r1 = Get-Res
Check 'C1 预览命令被执行并回执 ok' ($null -ne $r1 -and $r1.ok -eq $true -and [int]$r1.seq -eq 1) ('result=' + ($r1 | ConvertTo-Json -Compress))
Check 'C2 回执写明弹屏数' ($r1 -and [string]$r1.detail -match '已弹') ('detail=' + $r1.detail)

Write-Ctl 2 'bogus'
Start-Sleep -Seconds 4
$r2 = Get-Res
Check 'C3 未知命令被拒且不静默' ($null -ne $r2 -and $r2.ok -eq $false -and [int]$r2.seq -eq 2) ('result=' + ($r2 | ConvertTo-Json -Compress))

Write-Ctl 1 'preview'
Start-Sleep -Seconds 3
$r3 = Get-Res
Check 'C4 重放旧 seq 被忽略' ([int]$r3.seq -eq 2 -and $r3.ok -eq $false) ('seq=' + $r3.seq)

$stateAfter = if (Test-Path $statePath) { (Get-FileHash $statePath -Algorithm SHA256).Hash } else { 'absent' }
Check 'C5 预览不写 state.json' ($stateBefore -eq $stateAfter) ('before=' + $stateBefore + ' after=' + $stateAfter)

Stop-All
Remove-Item -LiteralPath $ctl, $res -Force -ErrorAction SilentlyContinue
$env:REMINDME_NO_UI = $null
Write-Host ('SUMMARY pass=' + $script:Pass + ' fail=' + $script:Fail)
if ($script:Fail -gt 0) { exit 1 } else { exit 0 }