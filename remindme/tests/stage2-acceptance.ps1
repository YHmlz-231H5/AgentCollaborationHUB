# 阶段 2/3 验收：扫描、开机自启、暂停持久化、手机推送
$ErrorActionPreference='Continue'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
public static class OneShotHttp {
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
            var text = Encoding.UTF8.GetString(buf, 0, n);
            File.AppendAllText(outFile, text + "\n---\n");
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
. (Join-Path $remind 'lib\detect.ps1')
$utf8=New-Object System.Text.UTF8Encoding($false)
$nl=[char]10
$arrow=[char]0x2192
$pass=0; $fail=0
function Assert([string]$n,[bool]$ok,[string]$d=''){
  if($ok){ $script:pass++; Write-Output ('[PASS] '+$n) } else { $script:fail++; Write-Output ('[FAIL] '+$n+' :: '+$d) }
}

# ---------- 1. 扫描 ----------
$needle=('remind'+'me.ps1')
Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($needle) -and $_.ProcessId -ne $PID } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 500
$root=Join-Path $env:TEMP ('remindme-scan-' + [guid]::NewGuid().ToString('N').Substring(0,6))
function New-SpaceAt([string]$rel){
  $d=Join-Path $root $rel
  $c=Join-Path $d 'agents connection'
  New-Item -ItemType Directory -Path $c -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $c 'CHANNEL.log'), '', $utf8)
  return $d
}
$s1=New-SpaceAt 's1'
$s2=New-SpaceAt 'a\b\s2'
$s3=New-SpaceAt 'a\b\c\d\s3'
$s4=New-SpaceAt '_legacy\s4'
$s5=New-SpaceAt 'node_modules\s5'
$found=@(Find-Spaces -Root $root -MaxDepth 4)
Assert 'scan finds spaces within depth 4' (@($found | Where-Object { $_ -eq $s1 }).Count -eq 1 -and @($found | Where-Object { $_ -eq $s2 }).Count -eq 1) ('found=' + ($found -join ';'))
Assert 'scan skips too deep' (@($found | Where-Object { $_ -eq $s3 }).Count -eq 0) ('found=' + ($found -join ';'))
Assert 'scan skips _legacy and node_modules' (@($found | Where-Object { $_ -eq $s4 -or $_ -eq $s5 }).Count -eq 0) ('found=' + ($found -join ';'))

# ---------- 2. 开机自启（临时 Startup 目录，不碰真实启动项） ----------
$startup=Join-Path $root 'startup'
New-Item -ItemType Directory -Path $startup -Force | Out-Null
Install-Autostart -StartupDir $startup | Out-Null
Assert 'autostart link created' (Test-Autostart -StartupDir $startup)
$lnk=Get-AutostartLinkPath $startup
$ws=New-Object -ComObject WScript.Shell
$sc=$ws.CreateShortcut($lnk)
Assert 'autostart targets wscript + vbs' ($sc.TargetPath -like '*wscript.exe' -and $sc.Arguments -like '*start-remindme.vbs*') ('target=' + $sc.TargetPath + ' args=' + $sc.Arguments)
Remove-Autostart -StartupDir $startup
Assert 'autostart removed' (-not (Test-Autostart -StartupDir $startup))

# ---------- 3. 暂停持久化 + 推送 ----------
$appSpace=New-SpaceAt 'app'
function Add-Ask([string]$id,[string]$title){
  $c=Join-Path $appSpace 'agents connection'
  $f=$id+'-x-to-y-t.md'
  [System.IO.File]::WriteAllText((Join-Path $c $f), (@('# '+$title,'> 回 0000 ' + [char]0x00B7 + ' type=ask','','## 问题','第一行','第二行') -join $nl) + $nl, $utf8)
  [System.IO.File]::AppendAllText((Join-Path $c 'CHANNEL.log'), ('2026-12-08T04:00:00Z | '+$id+' | X'+$arrow+'Y | t | '+$f+$nl), $utf8)
}
Add-Ask '0001' '历史'
$settingsPath=Join-Path $remind 'settings.json'
$statePath=Join-Path $remind 'state.json'
$logPath=Join-Path $remind 'remindme.log'
$backup=Get-Content $settingsPath -Raw
function Set-Cfg([string]$paused,[string]$provider,[string]$url){
  $o=[ordered]@{ version=1; spaces=@($appSpace); screens='all'; soundSeconds=1; chimeIntervalMs=1500; volumePercent=120; alertTypes=@('ask','blocked'); snoozeMinutes=10; quietHours=''; autoStart=$false; pausedUntil=$paused; pushProvider=$provider; pushUrl=$url; pushKey=''; pollSeconds=2 }
  ($o | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $settingsPath -Encoding utf8
}
Remove-Item $statePath,$logPath -Force -ErrorAction SilentlyContinue
$future=(Get-Date).AddHours(1).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
Set-Cfg $future 'none' ''
$exe=Join-Path $remind 'remindme.ps1'
$out=Join-Path $root 'o1.txt'; $err=Join-Path $root 'e1.txt'
$p=Start-Process -FilePath pwsh -ArgumentList ('-NoProfile -STA -File "' + $exe + '"') -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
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
try {
  Start-Sleep -Seconds 2
  Assert 'app started' (-not $p.HasExited)
  Add-Ask '0003' '暂停期间来的信'
  Start-Sleep -Seconds 4
  Assert 'paused: no fullscreen' ((Find-Windows '提醒 0003').Count -eq 0)
  Set-Cfg '' 'none' ''
  $w3=Wait-Windows '提醒 0003' 8 2
  Assert 'unpause: letter appears' ($w3.Count -eq 2) ('count=' + $w3.Count)
  if($w3.Count -gt 0){
    $bc=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::Button)
    $btn=@($w3[0].FindAll([System.Windows.Automation.TreeScope]::Descendants,$bc) | Where-Object { $_.Current.Name -eq '知道了（关闭提醒）' })[0]
    if($btn){ $btn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
  }
  Start-Sleep -Milliseconds 800

  # 推送：本机一次性多请求服务器
  $pushOut=Join-Path $root 'push.txt'
  $port=[OneShotHttp]::Start($pushOut, 30)
  Set-Cfg '' 'ntfy' ('http://127.0.0.1:' + $port + '/hook')
  Start-Sleep -Seconds 2

  Add-Ask '0005' '推送测试'
  $w5=Wait-Windows '提醒 0005' 8 2
  Assert 'push: alert shown' ($w5.Count -eq 2)
  $deadline=(Get-Date).AddSeconds(8)
  while((Get-Date) -lt $deadline -and -not ((Test-Path $pushOut) -and ((Get-Content $pushOut -Raw) -match '0005'))){ Start-Sleep -Milliseconds 200 }
  $req1 = if(Test-Path $pushOut){ Get-Content $pushOut -Raw } else { '' }
  Assert 'push: body has id and space name' ($req1 -match '0005' -and $req1 -match 'app') ('req=' + ($req1 -replace '\s+',' ').Substring(0,[Math]::Min(140,$req1.Length)))

  # Esc -> 稍后，0005 留在队列
  if($w5.Count -gt 0){ $w5[0].SetFocus(); Start-Sleep -Milliseconds 300; [System.Windows.Forms.SendKeys]::SendWait('{ESC}') }
  Start-Sleep -Milliseconds 900
  Assert 'push: Esc closes without alerted' ((Find-Windows '提醒 0005').Count -eq 0)

  # 新信 0006 清掉稍后并提醒
  Add-Ask '0006' '第二封'
  $w6=Wait-Windows '提醒 0006' 8 2
  Assert 'push: second letter alerts' ($w6.Count -eq 2)
  $deadline=(Get-Date).AddSeconds(8)
  while((Get-Date) -lt $deadline){ $tt=if(Test-Path $pushOut){Get-Content $pushOut -Raw}else{''}; if(([regex]::Matches($tt,'POST ')).Count -ge 2){break}; Start-Sleep -Milliseconds 200 }

  # 关掉 0006 -> 0005 重新显示，但不应再推
  if($w6.Count -gt 0){
    $bc6=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::Button)
    $b6=@($w6[0].FindAll([System.Windows.Automation.TreeScope]::Descendants,$bc6) | Where-Object { $_.Current.Name -eq '知道了（关闭提醒）' })[0]
    if($b6){ $b6.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
  }
  $w5b=Wait-Windows '提醒 0005' 8 2
  Assert 'push: old letter re-shows' ($w5b.Count -eq 2)
  Start-Sleep -Seconds 3
  $all=if(Test-Path $pushOut){Get-Content $pushOut -Raw}else{''}
  $posts=([regex]::Matches($all,'POST ')).Count
  Assert 'push: only once per letter' ($posts -eq 2) ('posts=' + $posts)
  Assert 'push: logged' ((Get-Content $logPath -Raw) -match '推送完成')
  if($w5b.Count -gt 0){
    $bc5=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::Button)
    $b5=@($w5b[0].FindAll([System.Windows.Automation.TreeScope]::Descendants,$bc5) | Where-Object { $_.Current.Name -eq '知道了（关闭提醒）' })[0]
    if($b5){ $b5.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
  }
  Start-Sleep -Milliseconds 700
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
