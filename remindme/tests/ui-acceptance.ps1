# 全屏点测（会真的铺满所有屏幕，约 40 秒）。跑完会自动还原 settings.json。

$ErrorActionPreference='Continue'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms

$remind = Split-Path -Parent $PSScriptRoot
$utf8=New-Object System.Text.UTF8Encoding($false)
$nl=[char]10
$arrow=[char]0x2192
$pass=0; $fail=0
function Assert([string]$n,[bool]$ok,[string]$d=''){
  if($ok){ $script:pass++; Write-Output ('[PASS] '+$n) } else { $script:fail++; Write-Output ('[FAIL] '+$n+' :: '+$d) }
}
$dir=Join-Path $env:TEMP ('remindme-ui-' + [guid]::NewGuid().ToString('N').Substring(0,6))
$space=Join-Path $dir 'space'
$chan=Join-Path $space 'agents connection'
New-Item -ItemType Directory -Path $chan -Force | Out-Null
function Add-Ask([string]$id,[string]$title,[string]$type='ask'){
  $f=$id + '-x-to-y-t.md'
  [System.IO.File]::WriteAllText((Join-Path $chan $f), (@('# '+$title,'> 回 0000 ' + [char]0x00B7 + ' type='+$type,'','## 问题','第一行细节','第二行细节') -join $nl) + $nl, $utf8)
  [System.IO.File]::AppendAllText((Join-Path $chan 'CHANNEL.log'), ('2026-12-08T03:00:00Z | '+$id+' | X'+$arrow+'Y | t | '+$f+$nl), $utf8)
}
Add-Ask '0001' '历史待决'

$settingsPath=Join-Path $remind 'settings.json'
$backup=Get-Content $settingsPath -Raw
function Set-Cfg([int]$snooze,[string[]]$spaces,[string]$screens='all',[int]$sound=6){
  $o=[ordered]@{ version=1; spaces=@($spaces); screens=$screens; soundSeconds=$sound; chimeIntervalMs=1500; volumePercent=120; alertTypes=@('ask','blocked'); snoozeMinutes=$snooze; quietHours=''; autoStart=$false; pollSeconds=2 }
  ($o | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $settingsPath -Encoding utf8
}
Set-Cfg 10 @($space)
$statePath=Join-Path $remind 'state.json'
$logPath=Join-Path $remind 'remindme.log'
Remove-Item $statePath,$logPath -Force -ErrorAction SilentlyContinue

$rootEl=[System.Windows.Automation.AutomationElement]::RootElement
function Find-Windows([string]$name){
  $c=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty,$name)
  return @($rootEl.FindAll([System.Windows.Automation.TreeScope]::Children,$c))
}
function Wait-Windows([string]$name,[int]$sec=6,[int]$expect=1){
  $d=(Get-Date).AddSeconds($sec)
  while((Get-Date) -lt $d){ $w=Find-Windows $name; if($w.Count -ge $expect){ return $w }; Start-Sleep -Milliseconds 200 }
  return @(Find-Windows $name)
}
function Get-Buttons($win){
  $c=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::Button)
  return @($win.FindAll([System.Windows.Automation.TreeScope]::Descendants,$c))
}
function Click-Button($win,[string]$name){
  foreach($b in (Get-Buttons $win)){
    if($b.Current.Name -eq $name){ $b.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke(); return $true }
  }
  return $false
}
function Get-AllAlertWindows(){
  $c=[System.Windows.Automation.Condition]::TrueCondition
  $all=@($rootEl.FindAll([System.Windows.Automation.TreeScope]::Children,$c))
  return @($all | Where-Object { $_.Current.Name -like '提醒 *' })
}
function Dismiss-All(){
  $guard=0
  while($guard -lt 10){
    $wins=Get-AllAlertWindows
    if($wins.Count -eq 0){ break }
    Click-Button $wins[0] '知道了（关闭提醒）' | Out-Null
    Start-Sleep -Milliseconds 700
    $guard++
  }
}
function Get-Log(){ if(Test-Path $logPath){ return (Get-Content $logPath -Raw -ErrorAction SilentlyContinue) } else { return '' } }
function Get-AlertedIds(){
  if(-not (Test-Path $statePath)){ return @() }
  $s=(Get-Content $statePath -Raw | ConvertFrom-Json -AsHashtable)
  $ids=@()
  foreach($k in $s['spaces'].Keys){ foreach($id in $s['spaces'][$k]['alerted'].Keys){ $ids += $id } }
  return $ids
}

$exe=Join-Path $remind 'remindme.ps1'
$out=Join-Path $dir 'out.txt'; $err=Join-Path $dir 'err.txt'
$p=Start-Process -FilePath pwsh -ArgumentList ('-NoProfile -STA -File "' + $exe + '"') -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
try {
  Start-Sleep -Seconds 2
  Assert 'preconfigured space does not pop history' ((Find-Windows '提醒 0001').Count -eq 0)
  Assert 'baseline logged' ((Get-Log) -match '初始化空间.*历史 1')

  # A2/A6: 新信 -> 全屏、6 秒后停声、画面留下
  Add-Ask '0003' '新来的问题'
  $w=Wait-Windows '提醒 0003' 8 2
  Assert 'new letter shows fullscreen on all screens' ($w.Count -eq 2) ('count=' + $w.Count)
  if($w.Count -gt 0){
    Assert 'button set present' ((Get-Buttons $w[0]).Count -ge 5) ('buttons=' + (Get-Buttons $w[0]).Count)
  }
  Start-Sleep -Seconds 3
  Assert 'window still open after sound' ((Find-Windows '提醒 0003').Count -eq 2)
  Start-Sleep -Seconds 4
  Assert 'sound stopped at 6s (log)' ((Get-Log) -match '声音到点停止')

  # A3: 知道了 -> 全关、写 state
  $ok=Click-Button $w[0] '知道了（关闭提醒）'
  Start-Sleep -Milliseconds 800
  Assert 'click 知道了 closes all' ($ok -and (Find-Windows '提醒 0003').Count -eq 0)
  Assert '知道了 marks alerted' (@(Get-AlertedIds) -contains '0003') ('ids=' + (@(Get-AlertedIds) -join ','))
  Assert 'log close reason=知道了' ((Get-Log) -match '关闭 id=0003 reason=知道了')

  # A4: Esc -> 全关、不写 state、走稍后
  Add-Ask '0005' 'Esc 测试'
  $w5=Wait-Windows '提醒 0005' 8 2
  Assert 'Esc case window shown' ($w5.Count -eq 2)
  if($w5.Count -gt 0){ $w5[0].SetFocus(); Start-Sleep -Milliseconds 300; [System.Windows.Forms.SendKeys]::SendWait('{ESC}') }
  Start-Sleep -Milliseconds 900
  Assert 'Esc closes all' ((Find-Windows '提醒 0005').Count -eq 0)
  Assert 'Esc does not mark alerted' (-not (@(Get-AlertedIds) -contains '0005')) ('ids=' + (@(Get-AlertedIds) -join ','))
  Assert 'log close reason=稍后 (Esc)' ((Get-Log) -match '关闭 id=0005 reason=稍后')

  # A5: Alt+F4 -> 全关、不写 state
  Add-Ask '0007' 'AltF4 测试'
  $w7=Wait-Windows '提醒 0007' 8 2
  Assert 'AltF4 case window shown' ($w7.Count -eq 2)
  if($w7.Count -gt 0){ $w7[0].SetFocus(); Start-Sleep -Milliseconds 300; [System.Windows.Forms.SendKeys]::SendWait('%{F4}') }
  Start-Sleep -Milliseconds 900
  Assert 'AltF4 closes all' ((Find-Windows '提醒 0007').Count -eq 0)
  Assert 'AltF4 does not mark alerted' (-not (@(Get-AlertedIds) -contains '0007'))

  # A7: 画面开着时新信只入队，不叠窗；关掉后显示
  Add-Ask '0009' '队列第一封'
  $w9=Wait-Windows '提醒 0009' 8 2
  Add-Ask '0011' '队列第二封'
  Start-Sleep -Seconds 2
  Assert 'no duplicate overlay while open' ((Find-Windows '提醒 0009').Count -eq 2 -and (Find-Windows '提醒 0011').Count -eq 0) ('0009=' + (Find-Windows '提醒 0009').Count + ' 0011=' + (Find-Windows '提醒 0011').Count)
  if($w9.Count -gt 0){ Click-Button $w9[0] '知道了（关闭提醒）' | Out-Null }
  Start-Sleep -Milliseconds 900
  $w11=Wait-Windows '提醒 0011' 8 2
  Assert 'queued letter shows after dismiss' ($w11.Count -eq 2)
  if($w11.Count -gt 0){ Click-Button $w11[0] '知道了（关闭提醒）' | Out-Null }
  Start-Sleep -Milliseconds 700

  # 清掉前面 Esc/AltF4 留下的未读，保证 LIFO 用例干净
  Dismiss-All
  Start-Sleep -Milliseconds 700

  # A7b: 队列里有多封时，先显示最新一封
  Add-Ask '0015' 'LIFO 第一封'
  $w15=Wait-Windows '提醒 0015' 8 2
  Add-Ask '0017' 'LIFO 第二封'
  Add-Ask '0019' 'LIFO 第三封'
  Start-Sleep -Seconds 2
  if($w15.Count -gt 0){ Click-Button $w15[0] '知道了（关闭提醒）' | Out-Null }
  $w19=Wait-Windows '提醒 0019' 8 2
  Assert 'newest queued letter shows first' ($w19.Count -eq 2 -and (Find-Windows '提醒 0017').Count -eq 0) ('0019=' + $w19.Count + ' 0017=' + (Find-Windows '提醒 0017').Count)
  if($w19.Count -gt 0){ Click-Button $w19[0] '知道了（关闭提醒）' | Out-Null }
  $w17=Wait-Windows '提醒 0017' 8 2
  Assert 'older queued letter shows after newest' ($w17.Count -eq 2)
  if($w17.Count -gt 0){ Click-Button $w17[0] '知道了（关闭提醒）' | Out-Null }
  Start-Sleep -Milliseconds 700

  # A7c: blocked 的标题和颜色与 ask 不同
  Add-Ask '0021' 'blocked 测试' 'blocked'
  $wb=Wait-Windows '提醒 0021' 8 2
  $textNames=@()
  if($wb.Count -gt 0){
    $tc=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::Text)
    $textNames=@($wb[0].FindAll([System.Windows.Automation.TreeScope]::Descendants,$tc) | ForEach-Object { $_.Current.Name })
  }
  Assert 'blocked uses different label' (($textNames -join '|') -match '卡住了') ('texts=' + ($textNames -join '|'))
  if($wb.Count -gt 0){ Click-Button $wb[0] '知道了（关闭提醒）' | Out-Null }
  Start-Sleep -Milliseconds 700

  # A7d: soundSeconds=2 时约 2 秒停声
  Set-Cfg 10 @($space) 'all' 2
  Start-Sleep -Seconds 2
  $beforeStops = ([regex]::Matches((Get-Log), '声音到点停止')).Count
  Add-Ask '0023' '两秒声音'
  $w23=Wait-Windows '提醒 0023' 8 2
  $sw=[Diagnostics.Stopwatch]::StartNew()
  $stopped=$false
  while($sw.Elapsed.TotalSeconds -lt 6){
    $nowStops = ([regex]::Matches((Get-Log), '声音到点停止')).Count
    if($nowStops -gt $beforeStops){ $stopped=$true; break }
    Start-Sleep -Milliseconds 200
  }
  $hasStart2 = ((Get-Log) -match '声音开始 seconds=2')
  Assert 'soundSeconds=2 stops quickly' ($stopped -and $hasStart2 -and $sw.Elapsed.TotalSeconds -le 4) ('elapsed=' + [int]$sw.Elapsed.TotalSeconds + ' start2=' + $hasStart2 + ' stops=' + $beforeStops + '->' + $nowStops)
  if($w23.Count -gt 0){ Click-Button $w23[0] '知道了（关闭提醒）' | Out-Null }
  Start-Sleep -Milliseconds 700

  # A7e: screens=current 只铺一块
  Set-Cfg 10 @($space) 'current' 6
  Start-Sleep -Seconds 2
  Add-Ask '0025' '单屏模式'
  $w25=Wait-Windows '提醒 0025' 8 1
  Start-Sleep -Milliseconds 800
  Assert 'screens=current uses one screen' ((Find-Windows '提醒 0025').Count -eq 1) ('count=' + (Find-Windows '提醒 0025').Count)
  if($w25.Count -gt 0){ Click-Button $w25[0] '知道了（关闭提醒）' | Out-Null }
  Set-Cfg 10 @($space) 'all' 6
  Start-Sleep -Milliseconds 700

  # A8: snoozeMinutes=0 -> 没有稍后按钮
  Set-Cfg 0 @($space)
  Start-Sleep -Seconds 2
  Add-Ask '0013' '无稍后配置'
  $w13=Wait-Windows '提醒 0013' 8 2
  $names=@(); if($w13.Count -gt 0){ $names=@(Get-Buttons $w13[0] | ForEach-Object { $_.Current.Name }) }
  Assert 'snooze=0 hides 稍后 button' (-not ($names -match '^稍后')) ('buttons=' + ($names -join '|'))
  if($w13.Count -gt 0){ $w13[0].SetFocus(); Start-Sleep -Milliseconds 200; [System.Windows.Forms.SendKeys]::SendWait('{ESC}') }
  Start-Sleep -Milliseconds 900
  Assert 'Esc with snooze=0 closes and keeps unread' ((Find-Windows '提醒 0013').Count -eq 0 -and -not (@(Get-AlertedIds) -contains '0013'))

  # A9: 失败图标恢复
  Set-Cfg 10 @($space, (Join-Path $dir 'no-such-space'))
  Start-Sleep -Seconds 3
  Assert 'watch failure logged' ((Get-Log) -match '监听失败')
  Set-Cfg 10 @($space)
  Start-Sleep -Seconds 3
  Assert 'watch recovery logged' ((Get-Log) -match '监听恢复')
  # A10: 重启后同一封不再响
  Dismiss-All
  Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 1
  $p2=Start-Process -FilePath pwsh -ArgumentList ('-NoProfile -STA -File "' + $exe + '"') -PassThru -RedirectStandardOutput (Join-Path $dir 'out2.txt') -RedirectStandardError (Join-Path $dir 'err2.txt')
  Start-Sleep -Seconds 3
  Assert 'restart does not re-alert alerted letter' ((Find-Windows '提醒 0003').Count -eq 0)
  Stop-Process -Id $p2.Id -Force -ErrorAction SilentlyContinue

  Write-Output '--- log tail ---'
  Get-Content $logPath -Tail 40 -ErrorAction SilentlyContinue
  Write-Output ('appalive=' + (-not $p.HasExited))
} finally {
  if(-not $p.HasExited){ Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Milliseconds 500
  Write-Output '--- stderr ---'; Get-Content $err -ErrorAction SilentlyContinue | Select-Object -First 10
  [System.IO.File]::WriteAllText($settingsPath,$backup,$utf8)
  Remove-Item $statePath,$logPath -Force -ErrorAction SilentlyContinue
  Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output ''
Write-Output ('SUMMARY pass=' + $pass + ' fail=' + $fail)
if($fail -gt 0){ exit 1 }
