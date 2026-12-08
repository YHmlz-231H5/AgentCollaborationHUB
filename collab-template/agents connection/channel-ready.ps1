#requires -Version 7.0
<#
.SYNOPSIS  开工自检：本 agent 的监听是否真的挂着，对方是否也在听。
.DESCRIPTION
  只读：不改游标、不写信、不创建 .offset-*。
  判断"监听在跑"的唯一依据：.watch-<agent>.lock 能否以 FileShare.None 打开。
    打得开 = 没有进程持有 = 没在监听
    打不开 = 有进程持有 = 正在监听
  心跳只作旁证。watch-loop 每轮开始时写一次，而一轮最长 280 秒，
  所以心跳阈值默认 600 秒；锁还握着但心跳超过阈值才算可疑。
  退出码：0 = READY；2 = NOT_READY（reasons 里给原因）。
.EXAMPLE
  pwsh -NoProfile -File .\channel-ready.ps1 -Agent operator -Peer reviewer -RequirePeer
#>
param(
  [Parameter(Mandatory=$true)][string]$Agent,
  [string]$Peer = "",
  [string]$Root = $PSScriptRoot,
  [int]$FreshSec = 600,
  [switch]$RequirePeer
)

$ErrorActionPreference = 'Stop'
$ARROW = [char]0x2192
$Agent = $Agent.Trim().ToLowerInvariant()
$Peer  = $Peer.Trim().ToLowerInvariant()
if ($Agent -notmatch '^[a-z0-9_]{1,20}$') { Write-Output "NOT_READY reason=bad_agent"; exit 2 }

$chan = Join-Path $Root 'CHANNEL.log'
$agentsFile = Join-Path $Root 'AGENTS.txt'
$problems = New-Object System.Collections.Generic.List[string]

$known = @()
if (Test-Path -LiteralPath $agentsFile) {
  $known = @(Get-Content -LiteralPath $agentsFile -Encoding UTF8 |
    ForEach-Object { ($_ -split '#')[0].Trim().ToLowerInvariant() } | Where-Object { $_ })
}
if (-not ($known -contains $Agent)) { $problems.Add('agent_not_in_AGENTS') }
if ($Peer -and -not ($known -contains $Peer)) { $problems.Add('peer_not_in_AGENTS') }

function Test-LockHeld([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return $false }
  try {
    $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    $fs.Dispose()
    return $false
  } catch { return $true }
}

function Get-HbAge([string]$Name) {
  $p = Join-Path $Root ('.heartbeat-' + $Name)
  if (-not (Test-Path -LiteralPath $p)) { return -1 }
  $raw = Get-Content -LiteralPath $p -Raw
  if ($raw -match '^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})Z') {
    return [int](((Get-Date).ToUniversalTime() - [datetime]::Parse($Matches[1] + 'Z').ToUniversalTime()).TotalSeconds)
  }
  return -2
}

$held = Test-LockHeld (Join-Path $Root ('.watch-' + $Agent + '.lock'))
if (-not $held) { $problems.Add('watcher_not_running') }

$hbAge = Get-HbAge $Agent
if ($held -and $hbAge -gt $FreshSec) { $problems.Add('heartbeat_stale') }

$peerHeld = $false
$peerHb = -1
if ($Peer) {
  $peerHeld = Test-LockHeld (Join-Path $Root ('.watch-' + $Peer + '.lock'))
  $peerHb = Get-HbAge $Peer
  if (-not $peerHeld -and $RequirePeer) { $problems.Add('peer_not_listening') }
  elseif ($peerHeld -and $peerHb -gt $FreshSec -and $RequirePeer) { $problems.Add('peer_heartbeat_stale') }
}

$pending = -1
$offset = -1
$total = 0
if (Test-Path -LiteralPath $chan) {
  $events = @(Get-Content -LiteralPath $chan -Encoding UTF8 | Where-Object { $_ -and -not $_.StartsWith('#') })
  $total = $events.Count
  $of = Join-Path $Root ('.offset-' + $Agent)
  if (Test-Path -LiteralPath $of) {
    $r = Get-Content -LiteralPath $of -Raw
    if ($r -match '^\d+$') { $offset = [int]$r.Trim() }
  }
  if ($offset -ge 0 -and $offset -le $total) {
    $pending = 0
    for ($i = $offset; $i -lt $total; $i++) {
      $p = $events[$i] -split '\|'
      if ($p.Count -lt 3) { continue }
      $dir = $p[2].Trim().Split($ARROW)
      if ($dir.Count -ne 2) { continue }
      $from = $dir[0].Trim().ToLowerInvariant()
      $to = $dir[1].Trim().ToLowerInvariant()
      if ($from -ne $Agent -and ($to -eq $Agent -or $to -eq 'all')) { $pending++ }
    }
  }
}

$watcherState = if ($held) { 'running' } else { 'stopped' }
$hbText = if ($hbAge -ge 0) { [string]$hbAge + 's' } else { 'none' }
$line = 'me=' + $Agent + ' watcher=' + $watcherState + ' hb=' + $hbText
if ($Peer) {
  $peerState = if ($peerHeld) { 'running' } else { 'stopped' }
  $peerText = if ($peerHb -ge 0) { [string]$peerHb + 's' } else { 'none' }
  $line = $line + ' peer=' + $Peer + ' peer_watcher=' + $peerState + ' peer_hb=' + $peerText
}
$pendingText = if ($pending -ge 0) { [string]$pending } else { 'unknown' }
$offsetText = if ($offset -ge 0) { [string]$offset } else { 'none' }
$line = $line + ' pending=' + $pendingText + ' offset=' + $offsetText + ' total=' + $total

if ($problems.Count -gt 0) {
  Write-Output ('NOT_READY ' + $line + ' reasons=' + ($problems -join ','))
  Write-Output ('hint: 先在后台作业里起监听 pwsh -NoProfile -File .\watch-loop.ps1 -Agent ' + $Agent + '，再重跑本自检')
  exit 2
}
Write-Output ('READY ' + $line)
exit 0
