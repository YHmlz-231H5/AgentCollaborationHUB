#requires -Version 7.0
# 纯逻辑：解析索引行、读信件元信息、按空间维护状态。不弹窗、不写协作空间。

$ErrorActionPreference = 'Stop'
$script:RemindRoot = Split-Path -Parent $PSScriptRoot

function Write-RemindLog {
  param([string]$Message, [string]$Level = 'INFO')
  try {
    $log = Join-Path $script:RemindRoot 'remindme.log'
    if ((Test-Path -LiteralPath $log) -and ((Get-Item -LiteralPath $log).Length -gt 1MB)) {
      Move-Item -LiteralPath $log -Destination ($log + '.1') -Force
    }
    $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + ' [' + $Level + '] ' + $Message
    Add-Content -LiteralPath $log -Value $line -Encoding utf8
  } catch { }
}

function New-DefaultSettings {
  [ordered]@{
    version         = 1
    spaces          = @()
    screens         = 'all'
    soundSeconds    = 6
    chimeIntervalMs = 1500
    volumePercent   = 120
    alertTypes      = @('ask', 'blocked')
    snoozeMinutes   = 10
    quietHours      = ''
    autoStart       = $false
    pausedUntil     = ''
    pushProvider    = 'none'
    pushUrl         = ''
    pushKey         = ''
    pollSeconds     = 15
  }
}

function Save-RemindSettings {
  param($Settings, [string]$Path)
  ($Settings | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $Path -Encoding utf8
}

function Read-RemindSettings {
  param([string]$Path)
  $def = New-DefaultSettings
  if (-not (Test-Path -LiteralPath $Path)) {
    Save-RemindSettings -Settings $def -Path $Path
    return $def
  }
  try {
    $obj = (Get-Content -LiteralPath $Path -Raw -Encoding utf8) | ConvertFrom-Json -AsHashtable
  } catch {
    Write-RemindLog -Message ('settings.json 解析失败，使用默认值：' + $_.Exception.Message) -Level 'ERROR'
    return $def
  }
  foreach ($k in $def.Keys) {
    if (-not $obj.ContainsKey($k)) { $obj[$k] = $def[$k] }
  }
  return $obj
}

function New-RemindState {
  [ordered]@{ version = 1; spaces = [ordered]@{} }
}

function Read-RemindState {
  param([string]$Path)
  if (-not (Test-Path -LiteralPath $Path)) { return (New-RemindState) }
  try {
    $obj = (Get-Content -LiteralPath $Path -Raw -Encoding utf8) | ConvertFrom-Json -AsHashtable
    if (-not $obj.ContainsKey('spaces') -or $null -eq $obj['spaces']) { $obj['spaces'] = [ordered]@{} }
    return $obj
  } catch {
    Write-RemindLog -Message ('state.json 解析失败，重建：' + $_.Exception.Message) -Level 'ERROR'
    return (New-RemindState)
  }
}

function Save-RemindState {
  param($State, [string]$Path)
  ($State | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $Path -Encoding utf8
}

function Get-SpaceKey {
  param([string]$Path)
  return ([System.IO.Path]::GetFullPath($Path)).TrimEnd('\').ToLowerInvariant()
}

function Get-SpaceState {
  param($State, [string]$Space)
  $key = Get-SpaceKey $Space
  if (-not $State.spaces.Contains($key)) {
    $State.spaces[$key] = [ordered]@{ alerted = [ordered]@{}; alertedFile = [ordered]@{}; baseline = @(); lastTotal = 0; pushed = [ordered]@{} }
  }
  $ss = $State.spaces[$key]
  if (-not $ss.Contains('alerted')) { $ss['alerted'] = [ordered]@{} }
  if (-not $ss.Contains('alertedFile')) { $ss['alertedFile'] = [ordered]@{} }
  if (-not $ss.Contains('baseline')) { $ss['baseline'] = @() }
  if (-not $ss.Contains('lastTotal')) { $ss['lastTotal'] = 0 }
  if (-not $ss.Contains('pushed')) { $ss['pushed'] = [ordered]@{} }
  return $ss
}

function Get-CompleteIndexLines {
  param([string]$LogPath)
  if (-not (Test-Path -LiteralPath $LogPath)) { return @() }
  $lines = @(Get-Content -LiteralPath $LogPath -Encoding utf8 | Where-Object { $_ -and -not $_.StartsWith('#') })
  if ($lines.Count -eq 0) { return @() }
  if ($lines[-1] -notmatch '\|\s*\S+\.md\s*$') {
    if ($lines.Count -eq 1) { return @() }
    $lines = @($lines[0..($lines.Count - 2)])
  }
  return $lines
}

function ConvertFrom-IndexLine {
  param([string]$Line)
  $parts = $Line -split '\|'
  if ($parts.Count -ne 5) { return $null }
  $id = $parts[1].Trim()
  if ($id -notmatch '^\d{4,5}$') { return $null }
  $dir = $parts[2].Trim().Split([char]0x2192)
  if ($dir.Count -ne 2) { return $null }
  [pscustomobject]@{
    Id    = $id
    From  = $dir[0].Trim()
    To    = $dir[1].Trim()
    Topic = $parts[3].Trim()
    File  = $parts[4].Trim()
    Line  = $Line
  }
}

function Get-LetterMeta {
  param([string]$Space, [string]$File)
  $dir = Join-Path $Space 'agents connection'
  $p = Join-Path $dir $File
  if (-not (Test-Path -LiteralPath $p)) { return $null }
  try {
    $lines = @(Get-Content -LiteralPath $p -Encoding utf8 -TotalCount 100)
  } catch { return $null }
  $type = ''
  $title = ''
  $detail = @()
  $inSection = $false
  foreach ($l in $lines) {
    if (-not $type -and $l -match 'type=([a-z][a-z0-9-]*)') { $type = $Matches[1].ToLowerInvariant() }
    if (-not $title -and $l.StartsWith('# ')) { $title = $l.Substring(2).Trim() }
    if ($l -match '^##\s*(问题|卡在哪)') { $inSection = $true; continue }
    if ($inSection) {
      if ($l -match '^##\s') { break }
      if ($l.Trim()) { $detail += $l.Trim() }
      if ($detail.Count -ge 2) { break }
    }
  }
  [pscustomobject]@{ Type = $type; Title = $title; Detail = @($detail); Path = $p }
}

function Get-SpaceItems {
  param([string]$Space, $Settings, $State)
  $ss = Get-SpaceState $State $Space
  $log = Join-Path (Join-Path $Space 'agents connection') 'CHANNEL.log'
  $items = @()
  foreach ($line in @(Get-CompleteIndexLines $log)) {
    $e = ConvertFrom-IndexLine $line
    if (-not $e) { continue }
    if ($ss['alerted'].Contains($e.Id)) { continue }
    $meta = Get-LetterMeta $Space $e.File
    if (-not $meta) {
      # 半行/写入中：250 毫秒内再看几次
      for ($k = 0; $k -lt 5; $k++) {
        Start-Sleep -Milliseconds 50
        $meta = Get-LetterMeta $Space $e.File
        if ($meta) { break }
      }
    }
    if (-not $meta) {
      $items += [pscustomobject]@{
        Space     = $Space
        Key       = (Get-SpaceKey $Space)
        Id        = $e.Id
        From      = $e.From
        To        = $e.To
        Type      = 'missing'
        Title     = ('无法解析 ' + $e.Id + '（md 缺失）')
        Detail    = @('索引行存在，但正文 md 找不到')
        Path      = (Join-Path (Join-Path $Space 'agents connection') $e.File)
        IndexLine = $line
        Baseline  = (@($ss['baseline']) -contains $e.Id)
      }
      continue
    }
    if (@($Settings.alertTypes) -notcontains $meta.Type) { continue }
    $items += [pscustomobject]@{
      Space     = $Space
      Key       = (Get-SpaceKey $Space)
      Id        = $e.Id
      From      = $e.From
      To        = $e.To
      Type      = $meta.Type
      Title     = $meta.Title
      Detail    = @($meta.Detail)
      Path      = $meta.Path
      IndexLine = $line
      Baseline  = (@($ss['baseline']) -contains $e.Id)
    }
  }
  return $items
}


function Sync-SpaceTotal {
  param([string]$Space, $State)
  $ss = Get-SpaceState $State $Space
  $log = Join-Path (Join-Path $Space 'agents connection') 'CHANNEL.log'
  $lines = @(Get-CompleteIndexLines $log)
  $total = $lines.Count
  $last = [int]$ss['lastTotal']
  $changed = $false

  if ($total -lt $last) {
    # 旧逻辑：行数变少就整份清空 alerted + baseline（为「清空重来 / 编号复用」）。
    # 2026-12-24 21:00 实测：一次临时回退（48 -> 30，随即补回）触发了它，
    # 历史 ask 全部重新待决 → 连弹 5 个。改成按 id + 文件名对账，不再清空：
    #  - 同 id 还是同文件 → 同一封旧信，保持已提醒；
    #  - 同 id 换了别的文件 → 真·编号复用，才从 alerted 里去掉，让它重新待决；
    #  - 行数变短可能只是临时回退（比如 git checkout / 日志重写），行补回来也不再弹。
    Write-RemindLog ('通道行数变少（' + $last + ' -> ' + $total + '），按 id+文件名 对账（不清 alerted）：' + $Space)
    $changed = $true
  }

  if ($total -le $last) {
    if (-not $ss.Contains('alertedFile')) { $ss['alertedFile'] = [ordered]@{} }
    $seen = @{}
    foreach ($line in $lines) { $e = ConvertFrom-IndexLine $line; if ($e) { $seen[$e.Id] = $e.File } }
    $dropped = 0
    foreach ($id in @($ss['alerted'].Keys)) {
      if (-not $seen.ContainsKey($id)) { continue }
      if (-not $ss['alertedFile'].Contains($id)) { continue }
      $old = [string]$ss['alertedFile'][$id]
      if ($old -and $old -ne $seen[$id]) {
        $ss['alerted'].Remove($id)
        $ss['alertedFile'].Remove($id)
        $ss['baseline'] = @(@($ss['baseline']) | Where-Object { $_ -ne $id })
        $dropped++
      }
    }
    if ($dropped -gt 0) {
      Write-RemindLog ('同号换了文件，重新待决 ' + $dropped + ' 条：' + $Space)
      $changed = $true
    }
  }

  $ss['lastTotal'] = $total
  return $changed
}

function Set-SpaceBaseline {
  param([string]$Space, $Settings, $State)
  $fresh = New-RemindState
  $ids = @()
  foreach ($item in @(Get-SpaceItems -Space $Space -Settings $Settings -State $fresh)) { $ids += $item.Id }
  $ss = Get-SpaceState $State $Space
  $ss['baseline'] = @($ids | Select-Object -Unique)
  return @($ss['baseline']).Count
}

function Set-Alerted {
  param($State, [string]$Space, [string]$Id, [string]$File = '')
  $ss = Get-SpaceState $State $Space
  $ss['alerted'][$Id] = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
  if ($File) { $ss['alertedFile'][$Id] = $File }
  while ($ss['alerted'].Count -gt 500) {
    $first = @($ss['alerted'].Keys)[0]
    $ss['alerted'].Remove($first)
  }
}


function Find-Spaces {
  param([string]$Root, [int]$MaxDepth = 4)
  if (-not $Root -or -not (Test-Path -LiteralPath $Root)) { return @() }
  $found = @()
  $stack = New-Object System.Collections.Stack
  $stack.Push(@([System.IO.Path]::GetFullPath($Root), 0))
  $skip = @('.git', 'node_modules', '_legacy', '.svn', 'bin', 'obj', '.vs')
  while ($stack.Count -gt 0) {
    $cur = $stack.Pop()
    $dir = [string]$cur[0]
    $depth = [int]$cur[1]
    if ($depth -gt $MaxDepth) { continue }
    try { $children = @(Get-ChildItem -LiteralPath $dir -Directory -Force -ErrorAction Stop) } catch { continue }
    foreach ($c in $children) {
      if ($skip -contains $c.Name) { continue }
      $childDepth = $depth + 1
      if ($childDepth -gt $MaxDepth) { continue }
      $cand = Join-Path $c.FullName 'agents connection\CHANNEL.log'
      if (Test-Path -LiteralPath $cand) { $found += $c.FullName }
      if ($childDepth -lt $MaxDepth) { $stack.Push(@($c.FullName, $childDepth)) }
    }
  }
  return @($found | Sort-Object -Unique)
}
function Get-StartupFolder {
  return [Environment]::GetFolderPath('Startup')
}

function Get-AutostartLinkPath {
  param([string]$StartupDir = '')
  if (-not $StartupDir) { $StartupDir = Get-StartupFolder }
  return (Join-Path $StartupDir 'C2提醒器.lnk')
}

function Test-Autostart {
  param([string]$StartupDir = '')
  return (Test-Path -LiteralPath (Get-AutostartLinkPath $StartupDir))
}

function Install-Autostart {
  param([string]$StartupDir = '')
  if (-not $StartupDir) { $StartupDir = Get-StartupFolder }
  if (-not (Test-Path -LiteralPath $StartupDir)) { New-Item -ItemType Directory -Path $StartupDir -Force | Out-Null }
  $vbs = Join-Path $script:RemindRoot 'start-remindme.vbs'
  if (-not (Test-Path -LiteralPath $vbs)) { throw ('找不到 start-remindme.vbs：' + $vbs) }
  $shell = New-Object -ComObject WScript.Shell
  $lnk = $shell.CreateShortcut((Get-AutostartLinkPath $StartupDir))
  $lnk.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
  $lnk.Arguments = '"' + $vbs + '"'
  $lnk.WorkingDirectory = $script:RemindRoot
  $lnk.Description = 'C2 协作提醒器'
  $lnk.Save()
  return (Get-AutostartLinkPath $StartupDir)
}

function Remove-Autostart {
  param([string]$StartupDir = '')
  $lnk = Get-AutostartLinkPath $StartupDir
  if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force }
}


function Test-Pushed {
  param($State, [string]$Space, [string]$Id)
  $ss = Get-SpaceState $State $Space
  return $ss['pushed'].Contains($Id)
}

function Set-Pushed {
  param($State, [string]$Space, [string]$Id)
  $ss = Get-SpaceState $State $Space
  $ss['pushed'][$Id] = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
  while ($ss['pushed'].Count -gt 500) {
    $first = @($ss['pushed'].Keys)[0]
    $ss['pushed'].Remove($first)
  }
}

function Get-PushRequest {
  param($Item, $Settings)
  $provider = [string]$Settings.pushProvider
  if ($provider -eq 'none' -or -not $Settings.pushUrl) { return $null }
  $spaceName = Split-Path -Leaf $Item.Space
  $title = 'C2 提醒 · ' + $Item.Id
  $body = $Item.Type + ' · ' + $spaceName + ' · ' + $Item.Title
  if ($provider -eq 'bark') {
    $url = ([string]$Settings.pushUrl).TrimEnd('/') + '/' + [string]$Settings.pushKey
    $payload = @{ title = $title; body = $body } | ConvertTo-Json -Compress
    $ct = 'application/json'
  } else {
    $url = [string]$Settings.pushUrl
    $payload = $title + [char]10 + $body
    $ct = 'text/plain'
  }
  return [pscustomobject]@{ Url = $url; Payload = $payload; ContentType = $ct; Title = $title; Body = $body }
}

function Test-QuietHours {
  param([string]$Spec, [datetime]$Now)
  if (-not $Spec) { return $false }
  $m = [regex]::Match($Spec, '^(\d{1,2}):(\d{2})\s*-\s*(\d{1,2}):(\d{2})$')
  if (-not $m.Success) { return $false }
  $start = [int]$m.Groups[1].Value * 60 + [int]$m.Groups[2].Value
  $end = [int]$m.Groups[3].Value * 60 + [int]$m.Groups[4].Value
  $now = $Now.Hour * 60 + $Now.Minute
  if ($start -le $end) { return ($now -ge $start -and $now -lt $end) }
  return ($now -ge $start -or $now -lt $end)
}

function New-ChimeWav {
  param([int]$Seconds, [int]$IntervalMs, [int]$VolumePercent)
  $rate = 44100
  $total = [int]($rate * [Math]::Max(0, $Seconds))
  if ($total -le 0) { return $null }
  $buf = New-Object 'double[]' $total
  $vol = [Math]::Max(0, [Math]::Min(200, $VolumePercent)) / 100.0
  $chimeLen = [int]($rate * 0.4)
  $step = [int]($rate * ([Math]::Max(200, $IntervalMs)) / 1000.0)
  $start = 0
  while ($start -lt $total) {
    for ($i = 0; $i -lt $chimeLen; $i++) {
      $idx = $start + $i
      if ($idx -ge $total) { break }
      $t = $i / [double]$rate
      $f = 880.0
      if ($i -ge [int]($rate * 0.18)) { $f = 660.0 }
      $env = [Math]::Exp(-3.2 * $t)
      if ($t -lt 0.01) { $env = $env * ($t / 0.01) }
      $buf[$idx] += 0.35 * $vol * $env * [Math]::Sin(2.0 * [Math]::PI * $f * $t)
    }
    $start += $step
  }
  $ms = New-Object System.IO.MemoryStream
  $bw = New-Object System.IO.BinaryWriter($ms, [System.Text.Encoding]::UTF8, $true)
  try {
    $dataSize = $total * 2
    $bw.Write([System.Text.Encoding]::ASCII.GetBytes('RIFF'))
    $bw.Write([int](36 + $dataSize))
    $bw.Write([System.Text.Encoding]::ASCII.GetBytes('WAVE'))
    $bw.Write([System.Text.Encoding]::ASCII.GetBytes('fmt '))
    $bw.Write([int]16)
    $bw.Write([int16]1)
    $bw.Write([int16]1)
    $bw.Write([int]$rate)
    $bw.Write([int]($rate * 2))
    $bw.Write([int16]2)
    $bw.Write([int16]16)
    $bw.Write([System.Text.Encoding]::ASCII.GetBytes('data'))
    $bw.Write([int]$dataSize)
    foreach ($v in $buf) {
      $s = [Math]::Max(-1.0, [Math]::Min(1.0, $v))
      $bw.Write([int16]($s * 32000))
    }
    $bw.Flush()
    $ms.Position = 0
    return $ms
  } finally {
    $bw.Dispose()
  }
}
