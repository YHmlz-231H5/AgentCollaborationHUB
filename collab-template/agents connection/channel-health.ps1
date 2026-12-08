#requires -Version 7.0
<#
.SYNOPSIS  通道体检 + 一致性检查（v4.1）。
.DESCRIPTION
  - 检查：BOM / 字段数 / 时间戳 / 编号重复 / 方向 / 名单成员 / 正文 / 编号与文件名 / 游标 / pending / 心跳 / 残留 pid。
  - AGENTS.txt 缺失或为空：报 FAIL，但体检本身继续跑（channel.ps1 会拒绝所有模式）。
  - -Fix：只处理"游标大于事件总数"→ 归零重放（不是拉到末尾）；数字游标要跳过用 channel.ps1 -Mode Init -Force；非法游标 -Fix 不改，Init -Force 也只写 0 重放。
            非数字游标不改写；offset <= 事件数时 -Fix 不动。
  - 退出码：0 = fail=0；1 = 有 FAIL。
.EXAMPLE
  pwsh -NoProfile -File .\channel-health.ps1
  pwsh -NoProfile -File .\channel-health.ps1 -Fix
  pwsh -NoProfile -File .\channel-check.ps1   # 兼容旧命令
#>
param(
  [string]$Dir = $PSScriptRoot,
  [string[]]$Agents = @(),
  [int]$HeartbeatStaleSec = 600,
  [switch]$Fix
)

$ErrorActionPreference = 'Stop'
$ARROW = [char]0x2192
$channel = Join-Path $Dir 'CHANNEL.log'
if (-not (Test-Path -LiteralPath $channel)) { throw "CHANNEL.log not found: $channel" }

$agentsFile = Join-Path $Dir 'AGENTS.txt'
$known = @()
$agentsMissing = $false
if (Test-Path -LiteralPath $agentsFile) {
  $known = @(Get-Content -LiteralPath $agentsFile -Encoding UTF8 |
    ForEach-Object { ($_ -split '#')[0].Trim().ToLowerInvariant() } | Where-Object { $_ })
  if ($known.Count -eq 0) { $agentsMissing = $true }
} else {
  $agentsMissing = $true
}

if (-not $Agents -or $Agents.Count -eq 0) {
  if ($known.Count -gt 0) { $Agents = $known }
  else {
    $Agents = @(Get-ChildItem -LiteralPath $Dir -Filter '.offset-*' -Force -ErrorAction SilentlyContinue |
      ForEach-Object { $_.Name.Substring('.offset-'.Length) })
  }
}
$Agents = @($Agents | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })

$fails = New-Object System.Collections.Generic.List[string]
$warns = New-Object System.Collections.Generic.List[string]
if ($agentsMissing) { $fails.Add('AGENTS.txt 缺失或为空') }

function Test-ForAgent([string]$line, [string]$target) {
  $parts = $line -split '\|'
  if ($parts.Count -lt 3) { return $false }
  $p = $parts[2].Trim().Split($ARROW)
  if ($p.Count -ne 2) { return $false }
  $from = $p[0].Trim().ToLowerInvariant()
  $to = $p[1].Trim().ToLowerInvariant()
  if ($from -eq $target) { return $false }
  return ($to -eq $target -or $to -eq 'all')
}

function Get-FromOf([string]$line) {
  $parts = $line -split '\|'
  if ($parts.Count -lt 3) { return '' }
  $p = $parts[2].Trim().Split($ARROW)
  if ($p.Count -ne 2) { return '' }
  return $p[0].Trim().ToLowerInvariant()
}

# 1) 编码
$bytes = [System.IO.File]::ReadAllBytes($channel)
if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
  $fails.Add('CHANNEL.log 带 UTF-8 BOM（应无 BOM）')
}

$lines = @(Get-Content -LiteralPath $channel -Encoding UTF8)
$events = @($lines | Where-Object { $_ -and -not $_.StartsWith('#') })

# 2) 逐行检查
$ids = New-Object System.Collections.Generic.List[int]
$seenIds = @{}
$lastTs = $null
for ($i = 0; $i -lt $events.Count; $i++) {
  $line = $events[$i]; $no = $i + 1
  $parts = $line -split '\|'
  if ($parts.Count -ne 5) { $fails.Add("第 $no 条字段数=$($parts.Count)（应为 5）: $line"); continue }
  $ts = $parts[0].Trim(); $id = $parts[1].Trim(); $direction = $parts[2].Trim(); $topic = $parts[3].Trim(); $file = $parts[4].Trim()

  if ($ts -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$') { $fails.Add("第 $no 条时间戳格式不对: $ts") }
  else { $lastTs = $ts }

  if ($id -notmatch '^\d{4,5}$') { $fails.Add("第 $no 条编号不是 4-5 位数字: [$id]") }
  else {
    $ids.Add([int]$id)
    if ($seenIds.ContainsKey($id)) { $fails.Add("编号重复: $id（第 $($seenIds[$id]) 条与第 $no 条）") } else { $seenIds[$id] = $no }
  }

  $dirRe = '^[A-Z0-9_]+' + $ARROW + '([A-Z0-9_]+|ALL)$'
  $from = ''
  $to = ''
  $dirOk = $false
  if ($direction -notmatch $dirRe) {
    $fails.Add("第 $no 条方向非法: [$direction]")
  } else {
    $dirOk = $true
    $dp = $direction.Split($ARROW)
    $from = $dp[0].Trim().ToLowerInvariant()
    $to = $dp[1].Trim().ToLowerInvariant()
    if ($from -eq 'all') { $warns.Add("第 $no 条 from=ALL（发送方应为具体 agent）") }
    if (-not $agentsMissing) {
      if (-not ($known -contains $from)) { $fails.Add("第 $no 条发送方 $from 不在 AGENTS.txt") }
      if ($to -ne 'all' -and -not ($known -contains $to)) { $fails.Add("第 $no 条收件人 $to 不在 AGENTS.txt（永远不会被投递）") }
    }
  }

  if (-not $topic) { $warns.Add("第 $no 条 topic 为空") }
  elseif ($topic -notmatch '^[A-Za-z0-9_-]{1,40}$') { $warns.Add("第 $no 条 topic 不是 slug（建议字母/数字/下划线/连字符）: $topic") }

  if (-not (Test-Path -LiteralPath (Join-Path $Dir $file))) {
    $fails.Add("第 $no 条指向不存在的文件: $file")
  } else {
    $fm = [regex]::Match($file, '^(\d{4,5})-([a-z0-9_]+)-to-([a-z0-9_]+)-([a-z0-9_-]+)\.md$')
    if (-not $fm.Success) {
      $warns.Add("第 $no 条文件名不符合 NNNN-from-to-to-slug.md: $file")
    } else {
      if ($fm.Groups[1].Value -ne $id) { $fails.Add("第 $no 条编号 $id 与文件名 $file 不一致") }
      if ($dirOk -and $fm.Groups[2].Value -ne $from) { $fails.Add("第 $no 条发送方 $from 与文件名 $file 不一致") }
      if ($dirOk -and $fm.Groups[3].Value -ne $to) { $fails.Add("第 $no 条收件人 $to 与文件名 $file 不一致") }
    }
  }
}

# 3) 编号连续性（只 WARN）
$sorted = @($ids | Sort-Object -Unique)
for ($i = 1; $i -lt $sorted.Count; $i++) {
  if ($sorted[$i] -ne $sorted[$i - 1] + 1) { $warns.Add("编号不连续: $($sorted[$i-1]) -> $($sorted[$i])") }
}
if ($sorted.Count -gt 0 -and $sorted[0] -ne 1) { $warns.Add("首个编号不是 1（是 $($sorted[0])）") }

# 4) 游标 + pending + 心跳 + 残留 pid
Write-Output ("== CHANNEL ==")
Write-Output ("channel=" + $channel)
Write-Output ("events={0}  ids={1}..{2}  agents={3}" -f $events.Count, ($(if ($sorted.Count) { $sorted[0] } else { 0 })), ($(if ($sorted.Count) { $sorted[-1] } else { 0 })), ($Agents -join ','))
Write-Output ("last: " + ($(if ($events.Count) { $events[-1] } else { '(none)' })))
if ($lastTs) {
  $ageMin = [int](((Get-Date).ToUniversalTime() - [datetime]::Parse($lastTs).ToUniversalTime()).TotalMinutes)
  Write-Output ("last_message_age_minutes={0}" -f $ageMin)
}
Write-Output ""

Write-Output "== CURSORS / PENDING / HEARTBEATS =="
foreach ($a in $Agents) {
  $of = Join-Path $Dir ('.offset-' + $a)
  if (-not (Test-Path -LiteralPath $of)) {
    $warns.Add("缺少游标: .offset-$a（Unread 不写游标；Ack 或数字游标上的 Init -Force 才会创建）")
  } else {
    $raw = (Get-Content -LiteralPath $of -Raw)
    $rawText = if ($null -eq $raw) { '' } else { $raw.Trim() }
    if ($rawText -eq '' -or $rawText -notmatch '^\d+$') {
      $fails.Add(".offset-$a 不是纯数字: [$rawText]（-Fix 不会改写非数字游标）")
    } else {
      $n = [int]$raw.Trim()
      if ($n -gt $events.Count) {
        if ($Fix) {
          [System.IO.File]::WriteAllText($of, '0', [System.Text.Encoding]::ASCII)
          Write-Output ("offset-{0}=FIXED {1}->0（归零重放；数字游标要跳过用 Init -Force）" -f $a, $n)
          $n = 0
        } else {
          $fails.Add(".offset-$a=$n 大于事件总数 $($events.Count)（会跳过这些信 → 跑 -Fix 归零重放）")
        }
      }
      $lag = $events.Count - $n
      $pending = 0
      $fromCounts = @{}
      if ($n -le $events.Count) {
        for ($k = $n; $k -lt $events.Count; $k++) {
          if (Test-ForAgent $events[$k] $a) {
            $pending++
            $f = Get-FromOf $events[$k]
            if ($f) {
              if ($fromCounts.ContainsKey($f)) { $fromCounts[$f]++ } else { $fromCounts[$f] = 1 }
            }
          }
        }
      }
      $breakdown = @()
      foreach ($f in $known) {
        $c = if ($fromCounts.ContainsKey($f)) { $fromCounts[$f] } else { 0 }
        $breakdown += ("from_" + $f + "=" + $c)
      }
      $verdict = if ($lag -gt 0) { "BEHIND $lag" } elseif ($lag -lt 0) { 'AHEAD' } else { 'OK' }
      Write-Output ("offset-{0}={1}  lag={2}  pending={3}  {4}  {5}" -f $a, $n, $lag, $pending, ($breakdown -join ' '), $verdict)
    }
  }

  $hb = Join-Path $Dir ('.heartbeat-' + $a)
  if (Test-Path -LiteralPath $hb) {
    $hraw = (Get-Content -LiteralPath $hb -Raw)
    if ($hraw -match '^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})Z') {
      $hage = [int](((Get-Date).ToUniversalTime() - [datetime]::Parse($Matches[1] + 'Z').ToUniversalTime()).TotalSeconds)
      if ($hage -gt $HeartbeatStaleSec) { $warns.Add(".heartbeat-$a 已 " + $hage + "s 未更新（watch-loop 可能已停 → 重新挂）") }
      Write-Output ("heartbeat-{0}={1}s ago  {2}" -f $a, $hage, ($(if ($hage -gt $HeartbeatStaleSec) { 'STALE' } else { 'OK' })))
    } else { $warns.Add(".heartbeat-$a 内容非法: [$hraw]") }
  } else {
    Write-Output ("heartbeat-{0}=none（未运行 watch-loop 或从未启动）" -f $a)
  }

  $pf = Join-Path $Dir ('.watch-' + $a + '.pid')
  if (Test-Path -LiteralPath $pf) {
    $praw = (Get-Content -LiteralPath $pf -Raw)
    $prawText = if ($null -eq $praw) { '' } else { $praw.Trim() }
    if ($prawText -match '^\d+$') {
      $proc = Get-Process -Id ([int]$prawText) -ErrorAction SilentlyContinue
      if ($null -eq $proc) {
        if ($Fix) { Remove-Item -LiteralPath $pf -Force; Write-Output ("watch-pid-{0}=FIXED removed stale pid {1}" -f $a, $prawText) }
        else { $warns.Add(".watch-$a.pid 残留（进程 $prawText 已不在；watch-loop 会自行清理）") }
      } else {
        Write-Output ("watch-pid-{0}={1} alive" -f $a, $prawText)
      }
    } else { $warns.Add(".watch-$a.pid 内容非法: [$prawText]") }
  }
}

Write-Output ""
Write-Output "== ISSUES =="
foreach ($w in $warns) { Write-Output ('[WARN] ' + $w) }
foreach ($f in $fails) { Write-Output ('[FAIL] ' + $f) }
if ($fails.Count -eq 0 -and $warns.Count -eq 0) { Write-Output '(none)' }
Write-Output ''
Write-Output ("SUMMARY fail={0} warn={1}" -f $fails.Count, $warns.Count)
if ($fails.Count -gt 0) { exit 1 }
