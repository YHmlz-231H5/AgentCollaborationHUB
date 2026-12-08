#requires -Version 7.0
<#
.SYNOPSIS  协作通道 v4.1：Unread / Watch / Append / Status / All / Init / Ack
.DESCRIPTION
  - 索引只有 CHANNEL.log 一个文件；游标是"已确认处理的事件条数"，由本脚本维护。
  - 列出来不算已读：Unread / Watch 只显示最老的一封发给我的信，不写游标；
    处理并 Append 成功后，用 Ack -Id <编号> 显式消费。
  - Append 不推自己的游标；自己写的不投递给自己。
  - 方向：<FROM>→<TO>，agent 名不区分大小写，令牌统一大写。
  - AGENTS.txt 必须存在且至少一个名字；Append 的 -To 必填。
  - 写入：.channel.lock 独占 + 最后一行精确回读；失败抛错，不换号重试。
.EXAMPLE
  pwsh -NoProfile -File .\channel.ps1 -Mode Unread -Agent ds
  pwsh -NoProfile -File .\channel.ps1 -Mode Ack    -Agent ds -Id 0003
  pwsh -NoProfile -File .\channel.ps1 -Mode Append -Agent ds -Id 0005 -To cursor -Topic review -File 0005-ds-to-cursor-review.md
  pwsh -NoProfile -File .\channel.ps1 -Mode Init   -Agent cursor -Force
#>
param(
  [Parameter(Mandatory=$true)][ValidateSet("Unread","Watch","Append","Status","All","Init","Ack")][string]$Mode,
  [Parameter(Mandatory=$true)][string]$Agent,
  [string]$To = "",
  [string]$Id = "",
  [string]$Topic = "",
  [string]$File = "",
  [int]$IntervalSec = 15,
  [int]$TimeoutSec = 280,
  [ValidateSet("poll","auto")][string]$WaitMode = "poll",
  [switch]$IncludeMine,
  [switch]$Force,
  [string]$Root = $PSScriptRoot
)

$ErrorActionPreference = "Stop"
$ARROW = [char]0x2192
$UTF8  = New-Object System.Text.UTF8Encoding($false)

$Agent = $Agent.Trim().ToLowerInvariant()
if ($Agent -notmatch '^[a-z0-9_]{1,20}$') { throw "Agent 名只能是 1-20 位小写字母/数字/下划线：$Agent" }
$me = $Agent.ToUpperInvariant()

$channel    = Join-Path $Root "CHANNEL.log"
$offsetFile = Join-Path $Root (".offset-" + $Agent)
$agentsFile = Join-Path $Root "AGENTS.txt"
if (-not (Test-Path -LiteralPath $channel)) { throw "CHANNEL.log not found: $channel" }

function Get-KnownAgents {
  if (-not (Test-Path -LiteralPath $agentsFile)) { return @() }
  $names = @()
  foreach ($l in (Get-Content -LiteralPath $agentsFile -Encoding UTF8)) {
    $n = ($l -split '#')[0].Trim().ToLowerInvariant()
    if ($n) { $names += $n }
  }
  return $names
}

$known = @(Get-KnownAgents)
if ($known.Count -eq 0) {
  throw "AGENTS.txt 缺失或为空：先写参与者名单（一行一个名字）"
}
if (-not ($known -contains $Agent)) {
  throw ("Agent " + $Agent + " 不在 AGENTS.txt 里（现有：" + ($known -join ", ") + "）")
}

function Get-Lines  { @(Get-Content -LiteralPath $channel -Encoding UTF8) }
function Get-Events { @(Get-Lines | Where-Object { $_ -and -not $_.StartsWith("#") }) }

# 只认"以 .md 结尾"的完整行：Append 写出的每一行都以文件名结尾，半行不会。
function Get-CompleteEvents([object[]]$lines) {
  $n = $lines.Count
  if ($n -le 0) { return @() }
  if ([string]$lines[$n - 1] -match '\|\s*\S+\.md\s*$') { return $lines }
  if ($n -eq 1) { return @() }
  return @($lines[0..($n - 2)])
}

function Get-Dir([string]$line) {
  $parts = $line -split '\|'
  if ($parts.Count -lt 3) { return $null }
  $p = $parts[2].Trim().Split($ARROW)
  if ($p.Count -ne 2) { return $null }
  return [pscustomobject]@{ From = $p[0].Trim().ToUpperInvariant(); To = $p[1].Trim().ToUpperInvariant() }
}

function Test-ForMe([string]$line, [bool]$includeOwn = $false) {
  $d = Get-Dir $line
  if (-not $d) { return $false }
  if ($d.From -eq $me -and -not $includeOwn) { return $false }
  return ($d.To -eq $me -or $d.To -eq 'ALL')
}

function Get-IdOf([string]$line) {
  $p = $line -split '\|'
  if ($p.Count -ge 2) { return $p[1].Trim() }
  return ''
}

function Get-Offset {
  if (Test-Path -LiteralPath $offsetFile) {
    $raw = (Get-Content -LiteralPath $offsetFile -Raw)
    if ($null -eq $raw -or $raw.Trim() -eq '') {
      throw ("CURSOR_INVALID .offset-" + $Agent + " 为空；把该文件写成 0，再 Unread 重放（不要用 Init -Force 跳过）")
    }
    if ($raw.Trim() -notmatch '^\d+$') {
      throw ("CURSOR_INVALID .offset-" + $Agent + " 不是纯数字（" + $raw.Trim() + "）；把该文件写成 0，再 Unread 重放（不要用 Init -Force 跳过）")
    }
    return [int]$raw.Trim()
  }
  return 0
}

function Set-Offset([int]$n) {
  [System.IO.File]::WriteAllText($offsetFile, [string]$n, [System.Text.Encoding]::ASCII)
}

function Find-FirstForMe([object[]]$lines, [int]$start, [bool]$includeOwn = $false) {
  for ($i = $start; $i -lt $lines.Count; $i++) {
    if (Test-ForMe $lines[$i] $includeOwn) { return $i }
  }
  return -1
}

function Get-PendingCount([object[]]$lines, [int]$start) {
  $n = 0
  for ($i = $start; $i -lt $lines.Count; $i++) {
    if (Test-ForMe $lines[$i] $false) { $n++ }
  }
  return $n
}

function Get-AppendLock {
  $lockPath = Join-Path $Root '.channel.lock'
  for ($i = 0; $i -lt 50; $i++) {
    try {
      return [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    } catch {
      Start-Sleep -Milliseconds 100
    }
  }
  throw "APPEND_LOCK_TIMEOUT 5 秒内拿不到 .channel.lock（另一个 Append 在写？）"
}

switch ($Mode) {
  "All" { Get-Events | Select-Object -Last 20 }

  "Init" {
    $events = @(Get-Events)
    $total = $events.Count
    $off = 0
    $cursorOk = $true
    try { $off = Get-Offset } catch { $cursorOk = $false }
    if (-not $cursorOk) {
      if (-not $Force) {
        Write-Output "INIT_REFUSED cursor_invalid（把 .offset 写成 0，再 Unread 重放；不要用 -Force 跳过）"
        exit 2
      }
      Set-Offset 0
      Write-Output ("INIT agent=" + $Agent + " offset=0 replay all (cursor_invalid)")
      exit 0
    }
    $pending = if ($off -le $total) { Get-PendingCount $events $off } else { 0 }
    if (-not $Force) {
      Write-Output ("INIT_REFUSED pending=" + $pending + "（加 -Force 才会跳到末尾；跳过会丢这些信）")
      exit 2
    }
    Set-Offset $total
    Write-Output ("INIT agent=" + $Agent + " offset=" + $total + " skipped=" + $pending)
  }

  "Append" {
    if (-not $To) {
      throw "Append 需要 -To（广播写 -To all；缺省不再变成 ALL）"
    }
    if (-not $Id) { throw "Append 需要 -Id" }
    if ($Id -notmatch '^\d{4,5}$') { throw "Id 必须是 4-5 位数字：$Id" }
    if (-not $Topic) { throw "Append 需要 -Topic" }
    if ($Topic -notmatch '^[A-Za-z0-9_-]{1,40}$') { throw "Topic 只允许字母/数字/下划线/连字符，1-40 位：$Topic" }
    if (-not $File) { throw "Append 需要 -File" }
    if ($File -match '[|\r\n]' -or [System.IO.Path]::IsPathRooted($File) -or $File -match '\.\.') {
      throw "File 必须是通道目录内的相对路径，且不含 | 或换行：$File"
    }

    $fm = [regex]::Match($File, '^(\d{4,5})-([a-z0-9_]+)-to-([a-z0-9_]+)-([a-z0-9_-]+)\.md$')
    if (-not $fm.Success) { throw "文件名必须是 NNNN-<from>-to-<to>-<slug>.md：$File" }

    $to = $To.Trim().ToUpperInvariant()
    if ($to -notmatch '^[A-Z0-9_]{1,20}$') { throw "To 非法：$To" }
    $toLower = $to.ToLowerInvariant()
    if ($to -eq $me) { throw "不要发给自己：$me" }
    if ($to -ne 'ALL' -and -not ($known -contains $toLower)) {
      throw ("未知收件人 " + $to + "；AGENTS.txt 里只有：" + ($known -join ", "))
    }

    if ($fm.Groups[1].Value -ne $Id) { throw "文件名编号 $($fm.Groups[1].Value) 与 -Id $Id 不一致" }
    if ($fm.Groups[2].Value -ne $Agent) { throw "文件名发送方 $($fm.Groups[2].Value) 与 -Agent $Agent 不一致" }
    if ($fm.Groups[3].Value -ne $toLower) { throw "文件名收件人 $($fm.Groups[3].Value) 与 -To $toLower 不一致" }

    if (-not (Test-Path -LiteralPath (Join-Path $Root $File))) {
      throw "正文文件不存在：$File（先写 md 再 Append）"
    }

    $lock = Get-AppendLock
    try {
      $events = @(Get-Events)
      $ids = @($events | ForEach-Object { Get-IdOf $_ } | Where-Object { $_ -match '^\d{4,5}$' })
      if ($ids -contains $Id) { throw "编号 $Id 已存在（换一个未用过的号）" }
      $maxId = 0
      if ($ids.Count -gt 0) { $maxId = ($ids | ForEach-Object { [int]$_ } | Measure-Object -Maximum).Maximum }
      if ($maxId -gt 0 -and [int]$Id -lt $maxId) {
        Write-Output ("WARN 编号 " + $Id + " 小于当前最大 " + $maxId + "（奇偶分配允许跳号；只要不重复即可）")
      }

      $ts = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss") + "Z"
      $line = $ts + " | " + $Id + " | " + $me + $ARROW + $to + " | " + $Topic + " | " + $File

      $ok = $false
      for ($i = 1; $i -le 5; $i++) {
        try {
          [System.IO.File]::AppendAllText($channel, $line + [char]10, $UTF8)
          $ok = $true
          break
        } catch {
          Start-Sleep -Milliseconds (100 * $i)
          try {
            $tail = @(Get-Content -LiteralPath $channel -Encoding UTF8 -Tail 1)
            if ($tail.Count -eq 1 -and $tail[0] -eq $line) { $ok = $true; break }
          } catch {}
        }
      }
      if (-not $ok) { throw "APPEND_WRITE_FAILED 写 CHANNEL.log 失败（5 次）；未确认写入" }

      $last = @(Get-Content -LiteralPath $channel -Encoding UTF8 -Tail 1)
      if ($last.Count -ne 1 -or $last[0] -ne $line) {
        throw "APPEND_READBACK_MISMATCH 最后一行不是刚写的记录；不要重试换号，先跑 channel-health.ps1"
      }

      Write-Output ("appended " + $Id + " " + $me + "->" + $to + " topic=" + $Topic + " file=" + $File)
      Write-Output "cursor=unchanged（自己写的不投递）"
    } finally {
      if ($lock) { $lock.Dispose() }
    }
  }

  "Unread" {
    $events = @(Get-Events)
    $off = Get-Offset
    if ($off -gt $events.Count) {
      Write-Output ("CURSOR_AHEAD offset=" + $off + " total=" + $events.Count + "（先跑 channel-health.ps1 -Fix，归零重放）")
      exit 2
    }
    $idx = Find-FirstForMe $events $off ([bool]$IncludeMine)
    if ($idx -lt 0) {
      Write-Output ("NO_NEW_FOR_ME (read=" + $off + " total=" + $events.Count + " pending=0)")
      exit 0
    }
    $pending = Get-PendingCount $events $off
    Write-Output $events[$idx]
    Write-Output ("pending=" + $pending)
  }

  "Watch" {
    if ($IntervalSec -lt 3) { throw "IntervalSec 不要小于 3" }
    if ($TimeoutSec -lt 10) { throw "TimeoutSec 不要小于 10" }
    $events = @(Get-Events)
    $off = Get-Offset
    if ($off -gt $events.Count) {
      Write-Output ("CURSOR_AHEAD offset=" + $off + " total=" + $events.Count + "（先跑 channel-health.ps1 -Fix，归零重放）")
      exit 2
    }

    $seen = $off
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $hitLine = $null
    $watcher = $null

    if ($WaitMode -eq 'auto') {
      try {
        $watcher = New-Object System.IO.FileSystemWatcher
        $watcher.Path = Split-Path -Parent $channel
        $watcher.Filter = Split-Path -Leaf $channel
        $watcher.NotifyFilter = [System.IO.NotifyFilters]::LastWrite
        $watcher.EnableRaisingEvents = $true
      } catch {
        $watcher = $null
      }
    }

    try {
      while ($true) {
        $complete = @(Get-CompleteEvents @(Get-Events))
        if ($complete.Count -lt $seen) { $seen = 0 }
        $idx = Find-FirstForMe $complete $seen ([bool]$IncludeMine)
        if ($idx -ge 0) { $hitLine = $complete[$idx]; break }
        $seen = $complete.Count

        if ((Get-Date) -ge $deadline) { break }

        $remaining = [int](($deadline - (Get-Date)).TotalMilliseconds)
        if ($remaining -le 0) { break }
        $waitMs = [Math]::Min($IntervalSec * 1000, $remaining)

        if ($null -eq $watcher) {
          Start-Sleep -Milliseconds $waitMs
          continue
        }

        $changed = $watcher.WaitForChanged([System.IO.WatcherChangeTypes]::All, $waitMs)
        if ($changed.TimedOut) { continue }

        for ($k = 0; $k -lt 20; $k++) {
          Start-Sleep -Milliseconds 50
          $tail = @(Get-Events)
          if ($tail.Count -eq 0) { break }
          if ([string]$tail[$tail.Count - 1] -match '\|\s*\S+\.md\s*$') { break }
        }
      }
    } finally {
      if ($null -ne $watcher) {
        try { $watcher.EnableRaisingEvents = $false } catch {}
        try { $watcher.Dispose() } catch {}
      }
    }

    if ($null -ne $hitLine) {
      Write-Output $hitLine
      exit 0
    }
    Write-Output "WATCH_TIMEOUT no new events"
  }

  "Ack" {
    if (-not $Id) { throw "Ack 需要 -Id（必须等于最老一封待处理信）" }
    if ($Id -notmatch '^\d{4,5}$') { throw "Ack 的 Id 必须是 4-5 位数字：$Id" }
    $events = @(Get-Events)
    $off = Get-Offset
    if ($off -gt $events.Count) {
      Write-Output ("CURSOR_AHEAD offset=" + $off + " total=" + $events.Count + "；Ack 不消费，先跑 -Fix")
      exit 2
    }
    $idx = Find-FirstForMe $events $off $false
    if ($idx -lt 0) {
      Write-Output "ACK_EMPTY"
      exit 0
    }
    $oldest = Get-IdOf $events[$idx]
    if ($oldest -ne $Id) {
      Write-Output ("ACK_MISMATCH oldest=" + $oldest)
      exit 2
    }
    $newOffset = $idx + 1
    Set-Offset $newOffset
    $pending = Get-PendingCount $events $newOffset
    Write-Output ("ack id=" + $Id + " offset=" + $newOffset + " pending=" + $pending)
  }

  "Status" {
    $events = @(Get-Events)
    $off = Get-Offset
    $lag = [Math]::Max(0, $events.Count - $off)
    $pending = if ($off -le $events.Count) { Get-PendingCount $events $off } else { 0 }
    Write-Output ("channel=" + $channel + " total=" + $events.Count + " read=" + $off + " lag=" + $lag + " pending=" + $pending + " me=" + $me)
    $events | Select-Object -Last 5 | ForEach-Object { Write-Output ("  " + $_) }
  }
}
