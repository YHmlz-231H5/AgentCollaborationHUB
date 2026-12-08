#requires -Version 7.0
# P0 验收：解析、半行、状态推断、md 可读、通道只读（每次快照前后整树指纹不变）。
$ErrorActionPreference = 'Stop'
$script:Pass = 0
$script:Fail = 0
$script:HashOk = 0
$script:HashBad = 0
$PSScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$board = Split-Path -Parent $PSScriptRoot
$root = Split-Path -Parent $board

function Check([string]$name, [bool]$ok, [string]$detail) {
  if ($ok) { $script:Pass++; Write-Host ('[PASS] ' + $name) }
  else { $script:Fail++; Write-Host ('[FAIL] ' + $name + ' :: ' + $detail) }
}

function Get-SpaceHash([string]$p) {
  $files = @(Get-ChildItem -LiteralPath $p -Recurse -File | Sort-Object FullName)
  $sb = New-Object System.Text.StringBuilder
  foreach ($f in $files) {
    $h = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash
    [void]$sb.Append($f.FullName.Substring($p.Length).Replace('\', '/'))
    [void]$sb.Append('|'); [void]$sb.Append($h); [void]$sb.Append("`n")
  }
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($sb.ToString())
  $sha = [System.Security.Cryptography.SHA256]::Create()
  return [Convert]::ToHexString($sha.ComputeHash($bytes))
}

function Run-Snapshot([string]$spacePath, [string]$outDir) {
  $h1 = Get-SpaceHash $spacePath
  $null = & node (Join-Path $board 'tools\snapshot.mjs') $spacePath --out $outDir 2>&1
  $h2 = Get-SpaceHash $spacePath
  if ($h1 -eq $h2) { $script:HashOk++ } else { $script:HashBad++; Write-Host ('[HASH-CHANGED] ' + $spacePath) }
  return (Get-Content -LiteralPath (Join-Path $outDir 'snapshot.json') -Raw -Encoding UTF8 | ConvertFrom-Json)
}

$tmp = Join-Path $env:TEMP ('board-p0-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$space = Join-Path $tmp 'spaceA'
New-Item -ItemType Directory -Path $space -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $root 'collab-template\agents connection') -Destination (Join-Path $space 'agents connection') -Recurse -Force
$ch = Join-Path $space 'agents connection\channel.ps1'
$out = Join-Path $board 'out\p0'

$letters = @(
  @{ Id = '0001'; Agent = 'operator'; To = 'reviewer'; Topic = 'task'; Name = '0001-operator-to-reviewer-task.md';
     Body = "# 验收用任务`n> 回 0000 · task=T-001 · type=task · owner=operator · round=1 · verdict=n-a`n`n## 目标`n验收`n" },
  @{ Id = '0002'; Agent = 'reviewer'; To = 'operator'; Topic = 'verdict'; Name = '0002-reviewer-to-operator-verdict.md';
     Body = "# 审核结论：fail`n> 回 0001 · task=T-001 · type=verdict · verdict=fail · round=1`n`n## 复跑`n未通过。`n" },
  @{ Id = '0003'; Agent = 'operator'; To = 'reviewer'; Topic = 'ask'; Name = '0003-operator-to-reviewer-ask.md';
     Body = "# 要不要把 X 做成 Y？`n> 回 0002 · task=T-001 · type=ask · 需人类回答`n`n## 问题`n这条是验收用的假问题。`n## 选项`nA / B`n" }
)
foreach ($l in $letters) {
  $p = Join-Path $space ('agents connection\' + $l.Name)
  Set-Content -LiteralPath $p -Value $l.Body -Encoding utf8 -NoNewline
  $null = & $ch -Mode Append -Agent $l.Agent -Id $l.Id -To $l.To -Topic $l.Topic -File $l.Name 2>&1
}

$logPath = Join-Path $space 'agents connection\CHANNEL.log'

# ---- 第一次：三封完整信 ----
$snap = Run-Snapshot $space $out
$sp = $snap.spaces[0]
Check 'C1 三封完整信被解析' ($sp.entries.Count -eq 3) ('actual=' + $sp.entries.Count)
Check 'C2 序号与方向正确' ($sp.entries[0].id -eq '0001' -and $sp.entries[1].from -eq 'reviewer' -and $sp.entries[2].to -eq 'reviewer') ('entries=' + (($sp.entries | ForEach-Object { $_.id + ':' + $_.from + '>' + $_.to }) -join ', '))
Check 'C3 类型与标题从 md 取到' ($sp.entries[0].type -eq 'task' -and $sp.entries[2].type -eq 'ask' -and $sp.entries[2].title -eq '要不要把 X 做成 Y？') ('type=' + $sp.entries[2].type + ' title=' + $sp.entries[2].title)
Check 'C4 最新是 ask -> 状态=等人拍板' ($sp.status.key -eq 'waiting') ('status=' + $sp.status.key)
Check 'C5 双指标时长存在' ($null -ne $sp.durationMin -and $null -ne $sp.activeMin) ('duration=' + $sp.durationMin + ' active=' + $sp.activeMin)

# ---- 第二次：追加半行（4 段变 5 段的最后一段还没写完） ----
Add-Content -LiteralPath $logPath -Value ('2026-12-08T10:00:00Z | 0009 | operator' + [char]0x2192 + 'reviewer | half | half-line') -Encoding utf8
$snap2 = Run-Snapshot $space $out
Check 'C6 半行不产生条目' ($snap2.spaces[0].entries.Count -eq 3) ('actual=' + $snap2.spaces[0].entries.Count)

# ---- 第三次：补全 md 文件名后出现 ----
Set-Content -LiteralPath (Join-Path $space 'agents connection\half-line.md') -Value "# 半行补全`n> 回 0003 · task=T-001 · type=progress · state=normal · verdict=n-a`n" -Encoding utf8 -NoNewline
$c = @(Get-Content -LiteralPath $logPath -Encoding UTF8)
$c[$c.Count - 1] = $c[$c.Count - 1] + '.md'
Set-Content -LiteralPath $logPath -Value $c -Encoding utf8
$snap3 = Run-Snapshot $space $out
Check 'C7 半行补全后出现' ($snap3.spaces[0].entries.Count -eq 4) ('actual=' + $snap3.spaces[0].entries.Count)
Check 'C8 补全后最老是 0001、最新是 0009' ($snap3.spaces[0].entries[0].id -eq '0001' -and $snap3.spaces[0].entries[3].id -eq '0009') 'order wrong'

# ---- HTML ----
$html = Get-Content -LiteralPath (Join-Path $out 'index.html') -Raw -Encoding UTF8
Check 'C9 HTML 含编号与标题' ($html.Contains('0001') -and $html.Contains('要不要把 X 做成 Y？')) 'html missing content'
Check 'C10 HTML 无 script 标签（纯静态）' (-not $html.Contains('<script')) 'unexpected script tag'

# ---- 只读红线：每次快照前后指纹一致 ----
Check ('C11 通道只读：本轮 ' + $script:HashOk + ' 次快照前后指纹均不变') ($script:HashBad -eq 0 -and $script:HashOk -ge 3) ('ok=' + $script:HashOk + ' bad=' + $script:HashBad)

Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ('SUMMARY pass=' + $script:Pass + ' fail=' + $script:Fail)
if ($script:Fail -gt 0) { exit 1 } else { exit 0 }