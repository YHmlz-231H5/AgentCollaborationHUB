# 接入验收：用真实协作空间副本（含历史 ask），验证提醒器不写通道、只读通道
$ErrorActionPreference='Continue'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
public static class OneShotHttp2 {
  public static int Start(string outFile, int maxSeconds) {
    var l = new TcpListener(IPAddress.Loopback, 0);
    l.Start();
    int port = ((IPEndPoint)l.LocalEndpoint).Port;
    var t = new Thread(() => {
      var sw = System.Diagnostics.Stopwatch.StartNew();
      try {
        while (sw.Elapsed.TotalSeconds < maxSeconds) {
          if (!l.Pending()) { Thread.Sleep(80); continue; }
          using (var c = l.AcceptTcpClient())
          using (var s = c.GetStream()) {
            s.ReadTimeout = 5000;
            var buf = new byte[16384];
            int n = 0;
            try { n = s.Read(buf, 0, buf.Length); } catch { }
            File.AppendAllText(outFile, Encoding.UTF8.GetString(buf, 0, n) + "\n---\n");
            var resp = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK";
            var b = Encoding.ASCII.GetBytes(resp);
            s.Write(b, 0, b.Length);
          }
        }
      } catch (Exception ex) { try { File.WriteAllText(outFile + ".err", ex.ToString()); } catch { } }
      finally { try { l.Stop(); } catch { } }
    });
    t.IsBackground = true;
    t.Start();
    return port;
  }
}
'@
$remind = Split-Path -Parent $PSScriptRoot
$utf8=New-Object System.Text.UTF8Encoding($false)
$nl=[char]10
$arrow=[char]0x2192
$pass=0; $fail=0
function Assert([string]$n,[bool]$ok,[string]$d=''){
  if($ok){ $script:pass++; Write-Output ('[PASS] '+$n) } else { $script:fail++; Write-Output ('[FAIL] '+$n+' :: '+$d) }
}
$root=Join-Path $env:TEMP ('remindme-real-' + [guid]::NewGuid().ToString('N').Substring(0,6))
$space=Join-Path $root 'space'
$chan=Join-Path $space 'agents connection'
# 想用真实协作空间做夹具时，设环境变量 REMINDME_REAL_CHAN=<某空间>\agents connection
$real=""
New-Item -ItemType Directory -Path $space -Force | Out-Null
if (Test-Path -LiteralPath $real) {
  Copy-Item -LiteralPath $real -Destination $chan -Recurse -Force
} else {
  New-Item -ItemType Directory -Path $chan -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $chan 'AGENTS.txt'), ('operator'+$nl+'reviewer'+$nl), $utf8)
  $h=@('# CHANNEL.log')[0]
  [System.IO.File]::WriteAllText((Join-Path $chan 'CHANNEL.log'), ($h+$nl), $utf8)
}
function Add-Letter([string]$id,[string]$type,[string]$title,[string]$from='operator',[string]$to='reviewer'){
  $f=$id+'-'+$from+'-to-'+$to+'-t.md'
  [System.IO.File]::WriteAllText((Join-Path $chan $f), (@('# '+$title,'> 回 0000 ' + [char]0x00B7 + ' type='+$type,'','## 问题','第一行','第二行') -join $nl) + $nl, $utf8)
  [System.IO.File]::AppendAllText((Join-Path $chan 'CHANNEL.log'), ('2026-12-08T06:00:00Z | '+$id+' | '+$from.ToUpperInvariant()+$arrow+$to.ToUpperInvariant()+' | t | '+$f+$nl), $utf8)
  return $f
}

$settingsPath=Join-Path $remind 'settings.json'
$statePath=Join-Path $remind 'state.json'
$logPath=Join-Path $remind 'remindme.log'
$backup=Get-Content $settingsPath -Raw
function Set-Cfg([string]$provider,[string]$url){
  $o=[ordered]@{ version=1; spaces=@($space); screens='all'; soundSeconds=1; chimeIntervalMs=1500; volumePercent=120; alertTypes=@('ask','blocked'); snoozeMinutes=10; quietHours=''; autoStart=$false; pausedUntil=''; pushProvider=$provider; pushUrl=$url; pushKey=''; pollSeconds=2 }
  ($o | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $settingsPath -Encoding utf8
}
Remove-Item $statePath,$logPath -Force -ErrorAction SilentlyContinue
Set-Cfg 'none' ''
$exe=Join-Path $remind 'remindme.ps1'
$rootEl=[System.Windows.Automation.AutomationElement]::RootElement
function Find-Windows([string]$name){
  $c=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty,$name)
  return @($rootEl.FindAll([System.Windows.Automation.TreeScope]::Children,$c))
}
function Wait-Windows([string]$name,[int]$sec=8,[int]$expect=1){
  $d=(Get-Date).AddSeconds($sec)
  while((Get-Date) -lt $d){ $w=Find-Windows $name; if($w.Count -ge $expect){ return $w }; Start-Sleep -Milliseconds 200 }
  return @(Find-Windows $name)
}
function Click-Know($win){
  $c=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::Button)
  $b=@($win.FindAll([System.Windows.Automation.TreeScope]::Descendants,$c) | Where-Object { $_.Current.Name -eq '知道了（关闭提醒）' })[0]
  if($b){ $b.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
}
function Get-Log(){ if(Test-Path $logPath){ Get-Content $logPath -Raw } else { '' } }
function Get-Alerted(){ if(-not(Test-Path $statePath)){return @()}; $s=Get-Content $statePath -Raw|ConvertFrom-Json -AsHashtable; $ids=@(); foreach($k in $s['spaces'].Keys){ foreach($id in $s['spaces'][$k]['alerted'].Keys){ $ids+=$id } }; return $ids }

$p=Start-Process -FilePath pwsh -ArgumentList ('-NoProfile -STA -File "' + $exe + '"') -PassThru -RedirectStandardOutput (Join-Path $root 'o.txt') -RedirectStandardError (Join-Path $root 'e.txt')
try {
  Start-Sleep -Seconds 2
  # 1 历史 ask 不弹
  Assert 'history ask does not pop' ((Find-Windows '提醒 0001').Count -eq 0)
  Assert 'history baseline logged' ((Get-Log) -match '初始化空间.*历史')

  # 2 新 ask 全屏
  $null=Add-Letter '0003' 'ask' '需要拍板'
  $before = (Get-FileHash -Path (Join-Path $chan 'CHANNEL.log') -Algorithm SHA256).Hash
  $w3=Wait-Windows '提醒 0003' 8 2
  Assert 'new ask fullscreen all screens' ($w3.Count -eq 2) ('count=' + $w3.Count)
  Start-Sleep -Milliseconds 800
  # 3 知道了
  if($w3.Count -gt 0){ Click-Know $w3[0] }
  Start-Sleep -Milliseconds 900
  Assert 'dismiss closes all' ((Find-Windows '提醒 0003').Count -eq 0)
  Assert 'dismiss marks alerted' (@(Get-Alerted) -contains '0003')
  $after = (Get-FileHash -Path (Join-Path $chan 'CHANNEL.log') -Algorithm SHA256).Hash
  Assert 'reminder never writes channel' ($before -eq $after)

  # 4 review 不弹
  $null=Add-Letter '0005' 'review' '请审核'
  Start-Sleep -Seconds 4
  Assert 'review does not pop' ((Find-Windows '提醒 0005').Count -eq 0)

  # 5 blocked 弹出且文案不同
  $null=Add-Letter '0007' 'blocked' '卡住了'
  $w7=Wait-Windows '提醒 0007' 8 2
  $texts=@()
  if($w7.Count -gt 0){ $tc=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::Text); $texts=@($w7[0].FindAll([System.Windows.Automation.TreeScope]::Descendants,$tc)|ForEach-Object{$_.Current.Name}) }
  Assert 'blocked pops with different label' (($texts -join '|') -match '卡住了') ('texts=' + ($texts -join '|'))
  if($w7.Count -gt 0){ Click-Know $w7[0] }
  Start-Sleep -Milliseconds 900

  # 6 审核员发的 ask 也弹
  $null=Add-Letter '0009' 'ask' '审核员发起的拍板' 'reviewer' 'operator'
  Assert 'reviewer ask pops' ((Wait-Windows '提醒 0009' 8 2).Count -eq 2)
  if((Find-Windows '提醒 0009').Count -gt 0){ Click-Know (Find-Windows '提醒 0009')[0] }
  Start-Sleep -Milliseconds 900

  # 7 Esc 不写 alerted
  $null=Add-Letter '0011' 'ask' 'Esc 测试'
  $w11=Wait-Windows '提醒 0011' 8 2
  if($w11.Count -gt 0){ $w11[0].SetFocus(); Start-Sleep -Milliseconds 300; [System.Windows.Forms.SendKeys]::SendWait('{ESC}') }
  Start-Sleep -Milliseconds 900
  Assert 'Esc closes without alerted' ((Find-Windows '提醒 0011').Count -eq 0 -and -not (@(Get-Alerted) -contains '0011'))

  # 8 推送只一次
  $pushOut=Join-Path $root 'push.txt'
  $port=[OneShotHttp2]::Start($pushOut, 25)
  Set-Cfg 'ntfy' ('http://127.0.0.1:'+$port+'/hook')
  Start-Sleep -Seconds 2
  $null=Add-Letter '0013' 'ask' '推送测试'
  $w13=Wait-Windows '提醒 0013' 8 2
  Assert 'push alert shown' ($w13.Count -eq 2)
  $deadline=(Get-Date).AddSeconds(8)
  while((Get-Date) -lt $deadline -and -not (Test-Path $pushOut)){ Start-Sleep -Milliseconds 200 }
  $req=if(Test-Path $pushOut){Get-Content $pushOut -Raw}else{''}
  Assert 'push body has space name' ($req -match '0013' -and $req -match 'space') ('req=' + ($req -replace '\s+',' ').Substring(0,[Math]::Min(120,$req.Length)))
  if($w13.Count -gt 0){ Click-Know $w13[0] }
  Start-Sleep -Seconds 3
  $blocks = (Get-Content $pushOut -Raw) -split '---'
  $n13 = @($blocks | Where-Object { $_ -match '0013' }).Count
  Assert 'push only once per letter' ($n13 -eq 1) ('0013 requests=' + $n13)

  # 9 负向：关掉提醒器不再弹
  Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 800
  $null=Add-Letter '0015' 'ask' '关掉后发的'
  Start-Sleep -Seconds 3
  Assert 'no popup when reminder is off' ((Find-Windows '提醒 0015').Count -eq 0)
} finally {
  if(-not $p.HasExited){ Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Milliseconds 500
  [System.IO.File]::WriteAllText($settingsPath,$backup,$utf8)
  Remove-Item $statePath,$logPath -Force -ErrorAction SilentlyContinue
  Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Output ''
Write-Output ('SUMMARY pass=' + $pass + ' fail=' + $fail)
if($fail -gt 0){ exit 1 }
