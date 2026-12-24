#requires -Version 7.0
# 提醒器逻辑自测：不弹窗、不碰真实协作空间。
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\detect.ps1')

$pass = 0
$fail = 0
$fails = New-Object System.Collections.Generic.List[string]
$utf8 = New-Object System.Text.UTF8Encoding($false)
$nl = [char]10
$arrow = [char]0x2192

function Assert([string]$Name, [bool]$Ok, [string]$Detail = '') {
  if ($Ok) { $script:pass++; Write-Output ('[PASS] ' + $Name) }
  else { $script:fail++; $script:fails.Add($Name + ': ' + $Detail); Write-Output ('[FAIL] ' + $Name + ' :: ' + $Detail) }
}

$root = Join-Path ([System.IO.Path]::GetTempPath()) ('remindme-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root -Force | Out-Null

function New-Space([string]$name) {
  $d = Join-Path $root $name
  $c = Join-Path $d 'agents connection'
  New-Item -ItemType Directory -Path $c -Force | Out-Null
  return $d
}
function Add-Letter([string]$space, [string]$id, [string]$type, [string]$title, [string]$detail) {
  $c = Join-Path $space 'agents connection'
  $file = $id + '-x-to-y-test.md'
  $lines = @(
    ('# ' + $title),
    ('> 回 0000 ' + [char]0x00B7 + ' task=T-1 ' + [char]0x00B7 + ' type=' + $type + ' ' + [char]0x00B7 + ' owner=x'),
    '',
    '## 问题',
    $detail,
    $detail
  )
  [System.IO.File]::WriteAllText((Join-Path $c $file), (($lines -join $nl) + $nl), $utf8)
  return $file
}
function Add-Index([string]$space, [string]$line) {
  $c = Join-Path $space 'agents connection'
  [System.IO.File]::AppendAllText((Join-Path $c 'CHANNEL.log'), ($line + $nl), $utf8)
}
function Index-Line([string]$id, [string]$file, [string]$type = 'x', [string]$to = 'y') {
  return ('2026-12-08T01:00:00Z | ' + $id + ' | X' + $arrow + $to.ToUpperInvariant() + ' | ' + $type + ' | ' + $file)
}

# 空间 A：ask + review + 半行 blocked
$a = New-Space 'spaceA'
$f1 = Add-Letter $a '0001' 'ask' '要不要包含备份站点' '铲除范围是否包含 nginx 的 12 个 c2.bak'
Add-Index $a (Index-Line '0001' $f1 'ask')
$f3 = Add-Letter $a '0003' 'review' '请审核部署脚本' '这不是给人拍板的'
Add-Index $a (Index-Line '0003' $f3 'review')
$f5 = Add-Letter $a '0005' 'blocked' '数据库连不上' '等运维开防火墙'
[System.IO.File]::AppendAllText((Join-Path (Join-Path $a 'agents connection') 'CHANNEL.log'), ('2026-12-08T01:00:05Z | 0005 | X' + $arrow + 'Y | blocked | 0005-x-to-y-tes'), $utf8)

# 空间 B：同样的编号 0001，但也是 ask
$b = New-Space 'spaceB'
$fb = Add-Letter $b '0001' 'ask' 'B 空间的问题' 'B 的细节'
Add-Index $b (Index-Line '0001' $fb 'ask')

$settings = New-DefaultSettings
$state = New-RemindState

$logA = Join-Path $a 'agents connection\CHANNEL.log'
$complete = @(Get-CompleteIndexLines $logA)
Assert 'complete-lines drop half line' ($complete.Count -eq 2) ('count=' + $complete.Count)

$e = ConvertFrom-IndexLine $complete[0]
Assert 'parse index line' ($null -ne $e -and $e.Id -eq '0001' -and $e.From -eq 'X' -and $e.To -eq 'Y') ('id=' + $e.Id)

$meta = Get-LetterMeta $a $f1
Assert 'meta type/title/detail' ($meta.Type -eq 'ask' -and $meta.Title -eq '要不要包含备份站点' -and $meta.Detail.Count -eq 2) ('type=' + $meta.Type + ' detail=' + $meta.Detail.Count)

$items = @(Get-SpaceItems -Space $a -Settings $settings -State $state)
Assert 'only ask passes filter' ($items.Count -eq 1 -and $items[0].Id -eq '0001') ('count=' + $items.Count)

# 补全半行 -> blocked 出现
[System.IO.File]::AppendAllText($logA, ('t.md' + $nl), $utf8)
$items2 = @(Get-SpaceItems -Space $a -Settings $settings -State $state)
Assert 'half line completes and appears' ($items2.Count -eq 2 -and (@($items2 | Where-Object { $_.Type -eq 'blocked' }).Count -eq 1)) ('count=' + $items2.Count)

# baseline
$n = Set-SpaceBaseline -Space $a -Settings $settings -State $state
$items3 = @(Get-SpaceItems -Space $a -Settings $settings -State $state)
Assert 'baseline marks history' ($n -eq 2 -and @($items3 | Where-Object { $_.Baseline }).Count -eq 2) ('n=' + $n)
$null = Sync-SpaceTotal -Space $a -State $state

# 两个空间同编号各自独立
$itemsB = @(Get-SpaceItems -Space $b -Settings $settings -State $state)
Assert 'same id in two spaces independent' ($itemsB.Count -eq 1 -and $itemsB[0].Id -eq '0001' -and $itemsB[0].Key -ne $items3[0].Key) ('count=' + $itemsB.Count)

# 标已提醒 -> 不再出现
Set-Alerted -State $state -Space $a -Id '0001' -File $f1
$afterA = @(Get-SpaceItems -Space $a -Settings $settings -State $state)
$afterB = @(Get-SpaceItems -Space $b -Settings $settings -State $state)
Assert 'alerted is per space' (@($afterA | Where-Object { $_.Id -eq '0001' }).Count -eq 0 -and @($afterB | Where-Object { $_.Id -eq '0001' }).Count -eq 1) ('A=' + $afterA.Count + ' B=' + $afterB.Count)

# md 缺失 -> 出一条 missing，而不是静默跳过
$c = New-Space 'spaceC'
Add-Index $c (Index-Line '0007' '0007-x-to-y-gone.md' 'ask')
$itemsC = @(Get-SpaceItems -Space $c -Settings $settings -State $state)
Assert 'missing md surfaces as missing' ($itemsC.Count -eq 1 -and $itemsC[0].Type -eq 'missing') ('count=' + $itemsC.Count + ' type=' + $itemsC[0].Type)

# 通道变短、同一文件还在 -> 不清 alerted，历史不重弹（2026-12-24 21:00 连弹 5 个的根因）
$beforeReset = @(Get-SpaceItems -Space $a -Settings $settings -State $state)
$logPathA = Join-Path $a 'agents connection\CHANNEL.log'
[System.IO.File]::WriteAllText($logPathA, ((Index-Line '0001' $f1 'ask') + $nl), $utf8)
$reset = Sync-SpaceTotal -Space $a -State $state
$afterShrink = @(Get-SpaceItems -Space $a -Settings $settings -State $state)
Assert 'shrink keeps alerted for same file' ($reset -and @($afterShrink | Where-Object { $_.Id -eq '0001' }).Count -eq 0) ('reset=' + $reset + ' count=' + $afterShrink.Count)

# 同号换成另一个文件（真·编号复用）-> 这个号重新待决
$cA = Join-Path $a 'agents connection'
$f1new = '0001-x-to-y-reuse.md'
Copy-Item (Join-Path $cA $f1) (Join-Path $cA $f1new) -Force
[System.IO.File]::WriteAllText($logPathA, ((Index-Line '0001' $f1new 'ask') + $nl), $utf8)
$reset2 = Sync-SpaceTotal -Space $a -State $state
$afterReuse = @(Get-SpaceItems -Space $a -Settings $settings -State $state)
Assert 'id reuse with new file alerts again' ($reset2 -and @($afterReuse | Where-Object { $_.Id -eq '0001' }).Count -eq 1) ('reset2=' + $reset2 + ' count=' + $afterReuse.Count)

# 安静时段
Assert 'quiet hours inside' (Test-QuietHours '12:00-13:00' (Get-Date '2026-12-08T12:30:00')) ''
Assert 'quiet hours outside' (-not (Test-QuietHours '12:00-13:00' (Get-Date '2026-12-08T14:00:00'))) ''

# 声音字节流
$wav = New-ChimeWav -Seconds 1 -IntervalMs 1500 -VolumePercent 120
$bytes = if ($wav) { $wav.ToArray() } else { @() }
$len = $bytes.Length
Assert 'wav generated' ($len -gt 1000) ('len=' + $len)
if ($wav) {
  $riff = [System.Text.Encoding]::ASCII.GetString($bytes[0..3])
  Assert 'wav has RIFF header' ($riff -eq 'RIFF') ('head=' + $riff)
  $wav.Dispose()
}

Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue

Write-Output ''
Write-Output ('SUMMARY pass=' + $pass + ' fail=' + $fail)
if ($fail -gt 0) {
  foreach ($f in $fails) { Write-Output ('  - ' + $f) }
  exit 1
}
