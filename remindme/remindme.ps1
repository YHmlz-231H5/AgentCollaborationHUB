#requires -Version 7.0
<#
.SYNOPSIS  协作空间全屏提醒（阶段 1）
.DESCRIPTION
  - 只提醒 type=ask / type=blocked 的信；不 Ack、不写协作空间、不调模型。
  - 所有屏幕同时全屏，声音最多 6 秒，画面留到点「知道了」或按 Esc。
  - 状态按「协作空间路径 + 编号」分开记；暂停/稍后期间新信入队、不标已提醒。
  - 启动必须 -STA（托盘和 WinForms 需要）。
.EXAMPLE
  pwsh.exe -NoProfile -STA -WindowStyle Hidden -File remindme.ps1
#>
param(
  [switch]$DryRun,
  [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'

# 托盘和全屏窗口必须在 STA 线程；不带 -STA 启动时自动以 -STA 重新拉起自己。
if (-not $DryRun -and -not $SelfTest) {
  if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    try {
      $exe = (Get-Process -Id $PID).Path
      # 路径里有空格时，参数数组会被拆开；必须自己加引号
      $argline = '-NoProfile -STA -WindowStyle Hidden -File "' + $PSCommandPath + '"'
      Start-Process -FilePath $exe -ArgumentList $argline -WindowStyle Hidden
    } catch { }
    exit 0
  }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ---- 高 DPI：必须在创建任何窗口/托盘图标之前声明。
# 不声明时 Windows 会按 96 DPI 画完再整体放大（本机 200%），文字、右键菜单、托盘图标全部变糊。
$script:DpiScale = 1.0
try {
  if (-not ('DshDpi' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class DshDpi {
  [DllImport("user32.dll", SetLastError = true)] public static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern uint GetDpiForSystem();
}
'@
  }
  # DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4；老系统退到系统级感知
  if (-not [DshDpi]::SetProcessDpiAwarenessContext([IntPtr]::new(-4))) { [void][DshDpi]::SetProcessDPIAware() }
} catch { }
try {
  $dpi = [DshDpi]::GetDpiForSystem()
  if ($dpi -gt 0) { $script:DpiScale = $dpi / 96.0 }
} catch {
  try { $script:DpiScale = [System.Windows.Forms.SystemInformation]::SmallIconSize.Width / 16.0 } catch { }
}
if ($script:DpiScale -le 0) { $script:DpiScale = 1.0 }

# 96 DPI 设计稿里的像素值 -> 当前 DPI 的像素值
function Px([double]$v) { return [int][math]::Round($v * $script:DpiScale) }

$script:Root = $PSScriptRoot
. (Join-Path $script:Root 'lib\detect.ps1')

if ($SelfTest) {
  & (Join-Path $script:Root 'selftest.ps1')
  exit $LASTEXITCODE
}

$script:SettingsPath = Join-Path $script:Root 'settings.json'
$script:StatePath    = Join-Path $script:Root 'state.json'
$script:AlivePath    = Join-Path $script:Root 'alive'            # 心跳：看板据此判断提醒器是否在跑
$script:CtlPath      = Join-Path $script:Root 'ctl.json'          # 看板 -> 提醒器的一次性命令
$script:CtlResultPath = Join-Path $script:Root 'ctl-result.json'  # 回执；同时记 lastSeq
$script:Settings     = Read-RemindSettings $script:SettingsPath
$script:State        = Read-RemindState $script:StatePath
$script:SettingsStamp = if (Test-Path $script:SettingsPath) { (Get-Item $script:SettingsPath).LastWriteTimeUtc } else { [datetime]::MinValue }

if ($DryRun) {
  $n = 0
  foreach ($space in @($script:Settings.spaces)) {
    Write-Output ('SPACE ' + $space)
    foreach ($item in @(Get-SpaceItems -Space $space -Settings $script:Settings -State $script:State)) {
      $flag = if ($item.Baseline) { 'HISTORY' } else { 'NEW' }
      Write-Output ('  ' + $flag + ' ' + $item.Id + ' ' + $item.Type + ' ' + $item.Title)
      $n++
    }
  }
  Write-Output ('TOTAL ' + $n)
  exit 0
}

$mutex = New-Object System.Threading.Mutex($false, 'Local\C2RemindMe.SingleInstance')
if (-not $mutex.WaitOne(0)) {
  Write-RemindLog '已经有实例在运行，本进程退出'
  exit 0
}

$script:Queue        = New-Object System.Collections.ArrayList
$script:Overlay      = @()
$script:Current      = $null
$script:Player       = $null
$script:SoundStream  = $null
$script:SoundKey     = ''
$script:PausedUntil  = $null
$script:SnoozeUntil  = $null
$script:Watchers     = @()
$script:Dirty        = $true
$script:HistoryCount = 0
$script:Failed       = $false
$script:Tray         = $null
$script:Ticker       = $null
$script:PushTasks    = New-Object System.Collections.ArrayList
$script:PausedUntil  = $null
if ($script:Settings.pausedUntil) {
  try {
    $raw = $script:Settings.pausedUntil
    $dt = if ($raw -is [datetime]) { $raw.ToLocalTime() } else { [datetime]::Parse([string]$raw) }
    if ($dt -gt (Get-Date)) { $script:PausedUntil = $dt }
  } catch { }
}

try {
  $signalCode = @'
using System;
using System.IO;
public static class RemindSignal {
  public static volatile bool Dirty;
  public static void OnChanged(object sender, FileSystemEventArgs e) { Dirty = true; }
  public static FileSystemEventHandler Handler = new FileSystemEventHandler(OnChanged);
}
'@
  Add-Type -TypeDefinition $signalCode -ErrorAction Stop
  $script:HasSignal = $true
} catch {
  $script:HasSignal = $false
  Write-RemindLog ('编译信号类失败，退回纯轮询：' + $_.Exception.Message) -Level 'ERROR'
}

function New-TrayIcon {
  param([System.Drawing.Color]$Color, [string]$File = '')

  # 优先用 assets 里的多尺寸 ICO（隶书「审」红印章）；读不到再回退到程序化绘制
  if ($File) {
    $icoPath = Join-Path $script:Root ('assets\' + $File)
    if (Test-Path -LiteralPath $icoPath) {
      try {
        $sz = 16
        try { $sz = [int][System.Windows.Forms.SystemInformation]::SmallIconSize.Width } catch { }
        $icon = [System.Drawing.Icon]::new($icoPath, $sz, $sz)
        Write-RemindLog ('托盘图标：' + $File + ' ' + $icon.Width + 'x' + $icon.Height)
        return $icon
      } catch {
        try { return [System.Drawing.Icon]::new($icoPath) } catch { }
      }
    }
  }
  # 托盘图标由资源管理器绘制：位图必须等于系统要的尺寸（200% 缩放时是 32x32）。
  # 固定给 16x16 会被放大插值，这就是图标糊的原因。
  $size = 16
  try {
    $s = [System.Windows.Forms.SystemInformation]::SmallIconSize.Width
    if ($s -ge 16) { $size = [int]$s }
  } catch { }
  $bmp = New-Object System.Drawing.Bitmap $size, $size
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
  $g.Clear([System.Drawing.Color]::Transparent)
  $brush = New-Object System.Drawing.SolidBrush($Color)
  $pad = [int][math]::Round($size * 0.0625)
  $g.FillEllipse($brush, $pad, $pad, $size - (2 * $pad), $size - (2 * $pad))
  $fontPt = [single](9.0 * $size / 16.0)
  $font = New-Object System.Drawing.Font('Segoe UI', $fontPt, [System.Drawing.FontStyle]::Bold)
  $g.DrawString('!', $font, [System.Drawing.Brushes]::White, [single]($size * 5.0 / 16.0), [single]0)
  $g.Dispose()
  $brush.Dispose()
  $font.Dispose()
  return [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
}

function Update-FailedState {
  $failed = [bool]$script:WatchFailed -or [bool]$script:ScanFailed
  if ($failed -ne $script:Failed) {
    if ($failed) { Write-RemindLog '监听失败：托盘变灰' } else { Write-RemindLog '监听恢复：托盘复原' }
    $script:Failed = $failed
  }
}

function Initialize-NewSpaces {
  foreach ($space in @($script:Settings.spaces)) {
    $ss = Get-SpaceState $script:State $space
    if (-not $ss.Contains('initialized') -or -not [bool]$ss['initialized']) {
      $n = Set-SpaceBaseline -Space $space -Settings $script:Settings -State $script:State
      $ss['initialized'] = $true
      Save-RemindState -State $script:State -Path $script:StatePath
      Write-RemindLog ('初始化空间 ' + $space + ' 历史 ' + $n)
    }
  }
}

function Update-Tray {
  if (-not $script:Tray) { return }
  $count = $script:Queue.Count
  $text = '提醒器 · 待决 ' + $count
  if ($script:HistoryCount -gt 0) { $text = $text + '（历史 ' + $script:HistoryCount + '）' }
  if ($script:PausedUntil -and (Get-Date) -lt $script:PausedUntil) { $text = $text + ' · 已暂停' }
  if ($text.Length -gt 63) { $text = $text.Substring(0, 63) }
  $script:Tray.Text = $text
  $icon = if ($script:Failed) { $script:IconFailed } else { $script:IconNormal }
  if ($null -ne $icon) { $script:Tray.Icon = $icon }
}

function Start-Watchers {
  foreach ($w in @($script:Watchers)) { try { $w.EnableRaisingEvents = $false; $w.Dispose() } catch { } }
  $script:Watchers = @()
  $failed = $false
  foreach ($space in @($script:Settings.spaces)) {
    $log = Join-Path $space 'agents connection\CHANNEL.log'
    if (-not (Test-Path -LiteralPath $log)) { $failed = $true; continue }
    try {
      $w = New-Object System.IO.FileSystemWatcher
      $w.Path = Split-Path -Parent $log
      $w.Filter = Split-Path -Leaf $log
      $w.NotifyFilter = [System.IO.NotifyFilters]::LastWrite
      $w.add_Changed([RemindSignal]::Handler)
      $w.EnableRaisingEvents = $true
      $script:Watchers += $w
    } catch {
      Write-RemindLog ('挂监听失败：' + $space + ' :: ' + $_.Exception.Message) -Level 'ERROR'
      $failed = $true
    }
  }
  $script:WatchFailed = $failed
  Update-FailedState
}

function Invoke-Scan {
  $history = 0
  $scanFailed = $false
  foreach ($space in @($script:Settings.spaces)) {
    $log = Join-Path $space 'agents connection\CHANNEL.log'
    if (-not (Test-Path -LiteralPath $log)) { $scanFailed = $true; continue }
    try {
      if (Sync-SpaceTotal -Space $space -State $script:State) { Save-RemindState -State $script:State -Path $script:StatePath }
      foreach ($item in @(Get-SpaceItems -Space $space -Settings $script:Settings -State $script:State)) {
        if ($item.Baseline) { $history++; continue }
        $dup = $false
        foreach ($q in $script:Queue) { if ($q.Key -eq $item.Key -and $q.Id -eq $item.Id) { $dup = $true; break } }
        if (-not $dup) {
          [void]$script:Queue.Add($item)
          $script:SnoozeUntil = $null
        }
      }
    } catch {
      Write-RemindLog ('扫描失败：' + $space + ' :: ' + $_.Exception.Message) -Level 'ERROR'
      $scanFailed = $true
    }
  }
  $script:HistoryCount = $history
  $script:ScanFailed = $scanFailed
  Update-FailedState
}

function Get-SoundKey {
  return ('' + $script:Settings.soundSeconds + '/' + $script:Settings.chimeIntervalMs + '/' + $script:Settings.volumePercent)
}

function Play-Chime {
  if ([int]$script:Settings.soundSeconds -le 0) { return }
  if (Test-QuietHours -Spec ([string]$script:Settings.quietHours) -Now (Get-Date)) { return }
  try {
    $key = Get-SoundKey
    if ($script:SoundKey -ne $key) {
      if ($script:Player) { try { $script:Player.Stop() } catch { } }
      if ($script:SoundStream) { try { $script:SoundStream.Dispose() } catch { } }
      $script:SoundStream = New-ChimeWav -Seconds ([int]$script:Settings.soundSeconds) -IntervalMs ([int]$script:Settings.chimeIntervalMs) -VolumePercent ([int]$script:Settings.volumePercent)
      if ($null -eq $script:SoundStream) { return }
      $script:Player = New-Object System.Media.SoundPlayer($script:SoundStream)
      $script:Player.Load()
      $script:SoundKey = $key
    }
    $script:Player.Play()
    if (-not $script:SoundTimer) {
      $script:SoundTimer = New-Object System.Windows.Forms.Timer
      $script:SoundTimer.add_Tick({
        Write-RemindLog '声音到点停止'
        Stop-Chime
      })
    }
    $script:SoundTimer.Interval = [Math]::Max(200, [int]$script:Settings.soundSeconds * 1000)
    $script:SoundTimer.Stop()
    $script:SoundTimer.Start()
    Write-RemindLog ('声音开始 seconds=' + $script:Settings.soundSeconds)
  } catch {
    Write-RemindLog ('播放声音失败：' + $_.Exception.Message) -Level 'ERROR'
  }
}

function Stop-Chime {
  if ($script:SoundTimer) { try { $script:SoundTimer.Stop() } catch { } }
  if ($script:Player) { try { $script:Player.Stop() } catch { } }
}

function Close-Overlay {
  param([string]$Reason = '')
  $id = ''
  if ($script:Current) { $id = $script:Current.Id }
  $script:AllowClose = $true
  foreach ($f in @($script:Overlay)) {
    try { $f.Close() } catch { }
    try { $f.Dispose() } catch { }
  }
  $script:Overlay = @()
  Stop-Chime
  if ($id) { Write-RemindLog ('关闭 id=' + $id + ' reason=' + $Reason) }
  $script:Current = $null
  $script:AllowClose = $false
}

function Complete-Current {
  if ($null -eq $script:Current) { return }
  $item = $script:Current
  if ($item.IsPreview) { Write-RemindLog '预览结束（知道了）'; Close-Overlay '预览'; return }
  Set-Alerted -State $script:State -Space $item.Space -Id $item.Id -File (Split-Path $item.Path -Leaf)
  Save-RemindState -State $script:State -Path $script:StatePath
  for ($i = $script:Queue.Count - 1; $i -ge 0; $i--) {
    if ($script:Queue[$i].Key -eq $item.Key -and $script:Queue[$i].Id -eq $item.Id) { $script:Queue.RemoveAt($i) }
  }
  Write-RemindLog ('已提醒 id=' + $item.Id)
  Close-Overlay '知道了'
  $script:Dirty = $true
}

function Snooze-Current {
  if ($script:Current -and $script:Current.IsPreview) { Write-RemindLog '预览结束（Esc）'; Close-Overlay '预览'; return }
  $m = [int]$script:Settings.snoozeMinutes
  $reason = ''
  if ($m -le 0) {
    $script:SnoozeUntil = [datetime]::MaxValue
    $reason = '隐藏'
    Write-RemindLog '未启用稍后：关闭画面，托盘双击可再显示'
  } else {
    $script:SnoozeUntil = (Get-Date).AddMinutes($m)
    $reason = ('稍后' + $m + '分')
  }
  Close-Overlay $reason
}

function Open-Letter {
  if ($null -eq $script:Current) { return }
  if ($script:Current.IsPreview) { [System.Windows.Forms.MessageBox]::Show('预览没有真实信件。', '预览') | Out-Null; return }
  try { Start-Process -FilePath $script:Current.Path } catch {
    try { Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $script:Current.Path + '"') } catch { }
  }
}

function Open-SpaceFolder {
  if ($null -eq $script:Current) { return }
  if ($script:Current.IsPreview) { [System.Windows.Forms.MessageBox]::Show('预览没有所属空间。', '预览') | Out-Null; return }
  try { Start-Process -FilePath 'explorer.exe' -ArgumentList (Split-Path -Parent $script:Current.Path) } catch { }
}

function Copy-LetterId {
  if ($null -eq $script:Current) { return }
  try { Set-Clipboard -Value $script:Current.Id } catch { }
}

function New-OverlayForm {
  param($Screen, $Item, [int]$More)
  $isBlocked = ($Item.Type -eq 'blocked')
  $isMissing = ($Item.Type -eq 'missing')
  $accent = if ($isMissing) { [System.Drawing.Color]::FromArgb(180, 180, 180) } elseif ($isBlocked) { [System.Drawing.Color]::FromArgb(220, 90, 90) } else { [System.Drawing.Color]::FromArgb(240, 170, 60) }
  $form = New-Object System.Windows.Forms.Form
  $form.Text = '提醒 ' + $Item.Id
  $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
  $form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
  $form.Bounds = $Screen.Bounds
  $form.TopMost = $true
  $form.ShowInTaskbar = $false
  $form.BackColor = [System.Drawing.Color]::FromArgb(18, 18, 18)
  $form.KeyPreview = $true

  $panel = New-Object System.Windows.Forms.Panel
  $panel.Dock = [System.Windows.Forms.DockStyle]::Fill
  $panel.BackColor = [System.Drawing.Color]::FromArgb(18, 18, 18)
  $form.Controls.Add($panel)

  $y = (Px 60)
  $left = (Px 80)

  $lblKind = New-Object System.Windows.Forms.Label
  $lblKind.Text = if ($isMissing) { '通道异常 · 无法解析' } elseif ($isBlocked) { '卡住了 · blocked' } else { '需要你拍板 · ask' }
  $lblKind.ForeColor = $accent
  $lblKind.Font = New-Object System.Drawing.Font('Segoe UI', 20, [System.Drawing.FontStyle]::Bold)
  $lblKind.AutoSize = $true
  $lblKind.Location = New-Object System.Drawing.Point($left, $y)
  $panel.Controls.Add($lblKind)
  $y += (Px 55)

  $lblTitle = New-Object System.Windows.Forms.Label
  $lblTitle.Text = $Item.Title
  $lblTitle.ForeColor = [System.Drawing.Color]::White
  $lblTitle.Font = New-Object System.Drawing.Font('Segoe UI', 26, [System.Drawing.FontStyle]::Bold)
  $lblTitle.AutoSize = $false
  $lblTitle.Width = [Math]::Max((Px 200), $Screen.Bounds.Width - (2 * $left))
  $lblTitle.Height = (Px 60)
  $lblTitle.Location = New-Object System.Drawing.Point($left, $y)
  $panel.Controls.Add($lblTitle)
  $y += (Px 80)

  $meta = '编号 ' + $Item.Id + '   ·   ' + $Item.From + [char]0x2192 + $Item.To
  if ($More -gt 0) { $meta = $meta + '   ·   还有 ' + $More + ' 封待决' }
  $lblMeta = New-Object System.Windows.Forms.Label
  $lblMeta.Text = $meta
  $lblMeta.ForeColor = [System.Drawing.Color]::FromArgb(200, 200, 200)
  $lblMeta.Font = New-Object System.Drawing.Font('Segoe UI', 15)
  $lblMeta.AutoSize = $true
  $lblMeta.Location = New-Object System.Drawing.Point($left, $y)
  $panel.Controls.Add($lblMeta)
  $y += (Px 45)

  foreach ($d in @($Item.Detail)) {
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = $d
    $lbl.ForeColor = [System.Drawing.Color]::FromArgb(235, 235, 235)
    $lbl.Font = New-Object System.Drawing.Font('Segoe UI', 16)
    $lbl.AutoSize = $false
    $lbl.Width = [Math]::Max((Px 200), $Screen.Bounds.Width - (2 * $left))
      $lbl.Height = (Px 34)
    $lbl.Location = New-Object System.Drawing.Point($left, $y)
    $panel.Controls.Add($lbl)
    $y += (Px 38)
  }
  $y += (Px 10)

  $lblPath = New-Object System.Windows.Forms.Label
  $lblPath.Text = $Item.Path
  $lblPath.ForeColor = [System.Drawing.Color]::FromArgb(140, 140, 140)
  $lblPath.Font = New-Object System.Drawing.Font('Consolas', 10)
  $lblPath.AutoSize = $false
  $lblPath.Width = [Math]::Max((Px 200), $Screen.Bounds.Width - (2 * $left))
  $lblPath.Height = (Px 24)
  $lblPath.Location = New-Object System.Drawing.Point($left, $y)
  $panel.Controls.Add($lblPath)
  $y += (Px 40)

  $lblNote = New-Object System.Windows.Forms.Label
  $lblNote.Text = '这不是回复，还要到会话里决定。'
  $lblNote.ForeColor = [System.Drawing.Color]::FromArgb(160, 160, 160)
  $lblNote.Font = New-Object System.Drawing.Font('Segoe UI', 11)
  $lblNote.AutoSize = $true
  $lblNote.Location = New-Object System.Drawing.Point($left, $y)
  $panel.Controls.Add($lblNote)

  $buttons = New-Object System.Windows.Forms.FlowLayoutPanel
  $buttons.Dock = [System.Windows.Forms.DockStyle]::Bottom
  $buttons.Height = (Px 90)
  $buttons.Padding = New-Object System.Windows.Forms.Padding((Px 60), (Px 20), (Px 60), (Px 20))
  $buttons.BackColor = [System.Drawing.Color]::FromArgb(28, 28, 28)
  $panel.Controls.Add($buttons)

  $defs = @(
    @{ Text = '打开这封信'; Action = { Open-Letter } },
    @{ Text = '打开通道目录'; Action = { Open-SpaceFolder } },
    @{ Text = '复制编号'; Action = { Copy-LetterId } }
  )
  if ([int]$script:Settings.snoozeMinutes -gt 0) {
    $defs += @{ Text = ('稍后 ' + [int]$script:Settings.snoozeMinutes + ' 分钟'); Action = { Snooze-Current } }
  }
  $defs += @{ Text = '知道了（关闭提醒）'; Action = { Complete-Current } }

  foreach ($d in $defs) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $d.Text
    $b.AutoSize = $true
      $b.Height = (Px 46)
    $b.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $b.BackColor = [System.Drawing.Color]::FromArgb(60, 60, 60)
    $b.ForeColor = [System.Drawing.Color]::White
    $b.Font = New-Object System.Drawing.Font('Segoe UI', 13)
    $b.add_Click($d.Action)
    [void]$buttons.Controls.Add($b)
  }

  $form.add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) { Snooze-Current }
  })
  $form.add_FormClosing({
    param($s, $e)
    if (-not $script:AllowClose) {
      $e.Cancel = $true
      Snooze-Current
    }
  })
  $form.add_Shown({ param($s, $e) try { $s.Activate() } catch { } })
  return $form
}

function Get-CtlLastSeq {
  try {
    if (Test-Path -LiteralPath $script:CtlResultPath) {
      $o = Get-Content -LiteralPath $script:CtlResultPath -Raw -Encoding utf8 | ConvertFrom-Json
      if ($null -ne $o.seq) { return [int]$o.seq }
    }
  } catch { }
  return 0
}

function Save-CtlResult([int]$Seq, [bool]$Ok, [string]$Detail) {
  $obj = [ordered]@{
    v = 1
    seq = $Seq
    ok = $Ok
    detail = $Detail
    at = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
  }
  try {
    Set-Content -LiteralPath $script:CtlResultPath -Value ($obj | ConvertTo-Json -Compress) -Encoding utf8
    Write-RemindLog ('ctl seq=' + $Seq + ' ok=' + $Ok + ' ' + $Detail)
  } catch {
    Write-RemindLog ('写 ctl-result 失败：' + $_.Exception.Message) -Level 'ERROR'
  }
}

function Get-PreviewScreens {
  if ([string]$script:Settings.screens -eq 'current') {
    return @([System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position))
  }
  return @([System.Windows.Forms.Screen]::AllScreens)
}

# 预览：走与真提醒完全相同的渲染，但不进 state、不推送、不标已提醒
function Show-Preview($Item) {
  $screens = Get-PreviewScreens
  if ($env:REMINDME_NO_UI -eq '1') { return $screens.Count }
  $script:Overlay = @()
  $script:AllowClose = $false
  foreach ($s in $screens) {
    $f = New-OverlayForm -Screen $s -Item $Item -More 0
    $script:Overlay += $f
    $f.Show()
  }
  if ($script:Overlay.Count -gt 0) { try { $script:Overlay[0].Activate() } catch { } }
  Play-Chime
  return $script:Overlay.Count
}

function Update-Alive {
  $now = Get-Date
  if ($script:AliveStamp -and ($now - $script:AliveStamp).TotalSeconds -lt 5) { return }
  $script:AliveStamp = $now
  try {
    Set-Content -LiteralPath $script:AlivePath -Value $now.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') -Encoding utf8 -NoNewline
  } catch { }
}
function Invoke-CtlCheck {
  if (-not (Test-Path -LiteralPath $script:CtlPath)) { return }
  try { $stamp = (Get-Item -LiteralPath $script:CtlPath).LastWriteTimeUtc } catch { return }
  if ($stamp -eq $script:CtlStamp) { return }
  $script:CtlStamp = $stamp

  # 写一半的容错：重试至多 5 次
  $obj = $null
  for ($i = 0; $i -lt 5; $i++) {
    try { $obj = Get-Content -LiteralPath $script:CtlPath -Raw -Encoding utf8 | ConvertFrom-Json; break }
    catch { Start-Sleep -Milliseconds 60 }
  }
  if ($null -eq $obj) { Save-CtlResult 0 $false 'ctl.json 解析失败'; return }

  $seq = 0
  try { $seq = [int]$obj.seq } catch { }
  if ($seq -le (Get-CtlLastSeq)) { return }

  if ($null -eq $obj.v -or [int]$obj.v -ne 1) { Save-CtlResult $seq $false ('不支持的协议版本 ' + $obj.v); return }
  if ([string]$obj.cmd -ne 'preview') { Save-CtlResult $seq $false ('不认识的命令 ' + $obj.cmd); return }

  $p = $obj.payload
  $type = 'ask'
  if ($p -and $p.type) { $type = [string]$p.type }
  if (@('ask', 'blocked') -notcontains $type) { Save-CtlResult $seq $false ('未知类型 ' + $type); return }
  $title = '预览：这是一条假数据'
  if ($p -and $p.title) { $title = [string]$p.title }
  $detail = @()
  if ($p -and $p.detail) { $detail = @($p.detail | Select-Object -First 3 | ForEach-Object { [string]$_ }) }

  if ($script:Overlay.Count -gt 0) { Save-CtlResult $seq $false '正有提醒显示，预览已排队放弃'; return }

  $preview = [pscustomobject]@{
    Id = 'PREVIEW'
    Type = $type
    Title = $title
    Detail = $detail
    Path = ''
    From = 'operator'
    To = 'reviewer'
    Space = ''
    Key = 'preview'
    IndexLine = ''
    Baseline = $false
    IsPreview = $true
  }
  $script:Current = $preview
  $count = 0
  try { $count = Show-Preview $preview } catch { Save-CtlResult $seq $false ('渲染失败 ' + $_.Exception.Message); return }
  Save-CtlResult $seq $true ('已弹 ' + $count + ' 屏')
}
function Show-Alert {
  if ($script:Overlay.Count -gt 0) { return }
  if ($script:Queue.Count -eq 0) { return }
  $item = $script:Queue[$script:Queue.Count - 1]
  $script:Current = $item
  $more = $script:Queue.Count - 1

  $screens = @()
  if ([string]$script:Settings.screens -eq 'current') {
    $screens = @([System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position))
  } else {
    $screens = @([System.Windows.Forms.Screen]::AllScreens)
  }

  $script:AllowClose = $false
  $script:Overlay = @()
  foreach ($s in $screens) {
    $f = New-OverlayForm -Screen $s -Item $item -More $more
    $script:Overlay += $f
    $f.Show()
  }
  if ($script:Overlay.Count -gt 0) {
    try { $script:Overlay[0].Activate() } catch { }
    Write-RemindLog ('全屏 id=' + $item.Id + ' screens=' + $script:Overlay.Count + ' bounds=' + $screens[0].Bounds.Width + 'x' + $screens[0].Bounds.Height)
  }
  Write-RemindLog ('提醒 ' + $item.Id + ' type=' + $item.Type + ' space=' + $item.Space)
  Play-Chime
  Start-Push $item
}

function Invoke-ReloadSettings {
  try {
    $script:Settings = Read-RemindSettings $script:SettingsPath
    $script:SettingsStamp = (Get-Item $script:SettingsPath).LastWriteTimeUtc
    $script:PausedUntil = $null
    if ($script:Settings.pausedUntil) {
      try {
        $raw2 = $script:Settings.pausedUntil
        $dt2 = if ($raw2 -is [datetime]) { $raw2.ToLocalTime() } else { [datetime]::Parse([string]$raw2) }
        if ($dt2 -gt (Get-Date)) { $script:PausedUntil = $dt2 }
      } catch { }
    }
    Initialize-NewSpaces
    Start-Watchers
    $script:Dirty = $true
    Write-RemindLog '配置已重新加载'
  } catch {
    Write-RemindLog ('重新加载配置失败：' + $_.Exception.Message) -Level 'ERROR'
  }
}

function Add-Space {
  $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
  $dlg.Description = '选择协作空间（包含 agents connection 的目录）'
  if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
  $space = $dlg.SelectedPath
  $log = Join-Path $space 'agents connection\CHANNEL.log'
  if (-not (Test-Path -LiteralPath $log)) {
    [System.Windows.Forms.MessageBox]::Show('这个目录下没有 agents connection\CHANNEL.log', '添加空间') | Out-Null
    return
  }
  $list = @($script:Settings.spaces)
  if ($list -notcontains $space) {
    $list += $space
    $script:Settings.spaces = $list
    Save-RemindSettings -Settings $script:Settings -Path $script:SettingsPath
    $n = Set-SpaceBaseline -Space $space -Settings $script:Settings -State $script:State
    $ssAdd = Get-SpaceState $script:State $space
    $ssAdd['initialized'] = $true
    Save-RemindState -State $script:State -Path $script:StatePath
    Start-Watchers
    $script:Dirty = $true
    Write-RemindLog ('添加空间 ' + $space + '，历史待决 ' + $n)
  }
}

function Show-History {
  $items = @()
  foreach ($space in @($script:Settings.spaces)) {
    foreach ($item in @(Get-SpaceItems -Space $space -Settings $script:Settings -State $script:State)) {
      if ($item.Baseline) { $items += $item }
    }
  }
  if ($items.Count -eq 0) {
    [System.Windows.Forms.MessageBox]::Show('没有历史待决。', '提醒器') | Out-Null
    return
  }
  foreach ($item in $items) {
    $ss = Get-SpaceState $script:State $item.Space
    $ss['baseline'] = @(@($ss['baseline']) | Where-Object { $_ -ne $item.Id })
    Set-Pushed -State $script:State -Space $item.Space -Id $item.Id
  }
  Save-RemindState -State $script:State -Path $script:StatePath
  $script:Dirty = $true
  Write-RemindLog ('提醒历史 ' + $items.Count + ' 封')
}

function Toggle-Pause {
  if ($script:PausedUntil -and (Get-Date) -lt $script:PausedUntil) {
    $script:PausedUntil = $null
    $script:Settings.pausedUntil = ''
    Write-RemindLog '取消暂停'
  } else {
    $script:PausedUntil = (Get-Date).AddHours(1)
    $script:Settings.pausedUntil = $script:PausedUntil.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    Write-RemindLog '暂停 1 小时'
  }
  Save-RemindSettings -Settings $script:Settings -Path $script:SettingsPath
  Update-Tray
}

function Start-Push {
  param($Item)
  $ss = Get-SpaceState $script:State $Item.Space
  if ($ss['pushed'].Contains($Item.Id)) { return }
  $req = Get-PushRequest -Item $Item -Settings $script:Settings
  if ($null -eq $req) { return }
  Set-Pushed -State $script:State -Space $Item.Space -Id $Item.Id
  Save-RemindState -State $script:State -Path $script:StatePath
  try {
    $content = New-Object System.Net.Http.StringContent($req.Payload, [System.Text.Encoding]::UTF8, $req.ContentType)
    $client = New-Object System.Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromSeconds(10)
    $task = $client.PostAsync($req.Url, $content)
    [void]$script:PushTasks.Add([pscustomobject]@{ Task = $task; Client = $client; Content = $content; Id = $Item.Id; Started = (Get-Date) })
  } catch {
    Write-RemindLog ('推送失败：' + $_.Exception.Message) -Level 'ERROR'
  }
}

function Update-PushTasks {
  for ($i = $script:PushTasks.Count - 1; $i -ge 0; $i--) {
    $t = $script:PushTasks[$i]
    if (-not $t.Task.IsCompleted) { continue }
    try {
      if ($t.Task.IsFaulted) {
        $ex = $t.Task.Exception.GetBaseException()
        Write-RemindLog ('推送失败 id=' + $t.Id + ' :: ' + $ex.Message) -Level 'ERROR'
      } else {
        Write-RemindLog ('推送完成 id=' + $t.Id + ' status=' + [int]$t.Task.Result.StatusCode)
      }
    } catch { }
    try { $t.Client.Dispose() } catch { }
    try { $t.Content.Dispose() } catch { }
    $script:PushTasks.RemoveAt($i)
  }
}

function Toggle-Autostart {
  try {
    if (Test-Autostart) {
      Remove-Autostart
      $script:Settings.autoStart = $false
      Write-RemindLog '开机自启已关闭'
    } else {
      Install-Autostart | Out-Null
      $script:Settings.autoStart = $true
      Write-RemindLog '开机自启已开启'
    }
    Save-RemindSettings -Settings $script:Settings -Path $script:SettingsPath
    if ($script:MenuAuto) { $script:MenuAuto.Checked = (Test-Autostart) }
  } catch {
    Write-RemindLog ('切换开机自启失败：' + $_.Exception.Message) -Level 'ERROR'
  }
}

function Show-CheckList {
  param([string]$Title, [string[]]$Items)
  $form = New-Object System.Windows.Forms.Form
  $form.Text = $Title
  $form.Width = (Px 920)
  $form.Height = (Px 560)
  $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
  $form.TopMost = $true
  $panel = New-Object System.Windows.Forms.FlowLayoutPanel
  $panel.Dock = [System.Windows.Forms.DockStyle]::Bottom
  $panel.Height = (Px 56)
  $ok = New-Object System.Windows.Forms.Button
  $ok.Text = '添加选中的'
  $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
  $ok.Width = (Px 140)
  $cancel = New-Object System.Windows.Forms.Button
  $cancel.Text = '取消'
  $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
  $cancel.Width = (Px 100)
  [void]$panel.Controls.Add($ok)
  [void]$panel.Controls.Add($cancel)
  $list = New-Object System.Windows.Forms.CheckedListBox
  $list.Dock = [System.Windows.Forms.DockStyle]::Fill
  $list.CheckOnClick = $true
  foreach ($it in $Items) { [void]$list.Items.Add($it) }
  $form.Controls.Add($panel)
  $form.Controls.Add($list)
  $form.AcceptButton = $ok
  $form.CancelButton = $cancel
  $res = $form.ShowDialog()
  $sel = @()
  if ($res -eq [System.Windows.Forms.DialogResult]::OK) {
    foreach ($i in $list.CheckedItems) { $sel += [string]$i }
  }
  $form.Dispose()
  return @($sel)
}

function Add-SpacePath {
  param([string]$Space)
  $list = @($script:Settings.spaces)
  if ($list -contains $Space) { return $false }
  $list += $Space
  $script:Settings.spaces = $list
  Save-RemindSettings -Settings $script:Settings -Path $script:SettingsPath
  $n = Set-SpaceBaseline -Space $Space -Settings $script:Settings -State $script:State
  $ss = Get-SpaceState $script:State $Space
  $ss['initialized'] = $true
  Save-RemindState -State $script:State -Path $script:StatePath
  Write-RemindLog ('添加空间 ' + $Space + ' 历史 ' + $n)
  $script:Dirty = $true
  return $true
}

function Scan-Add-Spaces {
  $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
  $dlg.Description = '选一个根目录，向下找 4 层内的 agents connection\CHANNEL.log'
  if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
  $found = @(Find-Spaces -Root $dlg.SelectedPath -MaxDepth 4)
  if ($found.Count -eq 0) {
    [System.Windows.Forms.MessageBox]::Show('这个目录下 4 层内没找到协作空间。', '扫描并添加') | Out-Null
    return
  }
  $sel = @(Show-CheckList -Title ('找到 ' + $found.Count + ' 个协作空间，勾选要提醒的') -Items $found)
  $added = 0
  foreach ($space in $sel) {
    if (Add-SpacePath -Space $space) { $added++ }
  }
  if ($added -gt 0) {
    Start-Watchers
    $script:Dirty = $true
  }
  Write-RemindLog ('扫描添加 ' + $added + ' 个空间')
}

function Show-PendingList {
  if ($script:Queue.Count -eq 0) {
    [System.Windows.Forms.MessageBox]::Show('当前没有待决。', '提醒器') | Out-Null
    return
  }
  $form = New-Object System.Windows.Forms.Form
  $form.Text = '待决 ' + $script:Queue.Count + ' 封'
  $form.Width = (Px 820)
  $form.Height = (Px 420)
  $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
  $form.TopMost = $true
  $list = New-Object System.Windows.Forms.ListBox
  $list.Dock = [System.Windows.Forms.DockStyle]::Fill
  foreach ($it in $script:Queue) { [void]$list.Items.Add($it.Id + '  ' + $it.Type + '  ' + $it.Title) }
  $form.Controls.Add($list)
  $list.add_DoubleClick({
    $idx = $list.SelectedIndex
    if ($idx -ge 0 -and $idx -lt $script:Queue.Count) {
      $item = $script:Queue[$idx]
      $script:Queue.RemoveAt($idx)
      [void]$script:Queue.Add($item)
      $form.Close()
      Show-Alert
    }
  })
  $form.ShowDialog() | Out-Null
  $form.Dispose()
}

function New-Tray {
  $tray = New-Object System.Windows.Forms.NotifyIcon
  $tray.Icon = $script:IconNormal
  $tray.Text = '提醒器'
  $tray.Visible = $true

  $menu = New-Object System.Windows.Forms.ContextMenuStrip
  $miCount = New-Object System.Windows.Forms.ToolStripMenuItem('待决：0')
  $miCount.Enabled = $false
  [void]$menu.Items.Add($miCount)

  $miPending = New-Object System.Windows.Forms.ToolStripMenuItem('查看全部待决')
  $miPending.add_Click({ Show-PendingList })
  [void]$menu.Items.Add($miPending)

  [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
  $miAdd = New-Object System.Windows.Forms.ToolStripMenuItem('添加空间…')
  $miAdd.add_Click({ Add-Space })
  [void]$menu.Items.Add($miAdd)

  $miScan = New-Object System.Windows.Forms.ToolStripMenuItem('扫描并添加…')
  $miScan.add_Click({ Scan-Add-Spaces })
  [void]$menu.Items.Add($miScan)

  $miHist = New-Object System.Windows.Forms.ToolStripMenuItem('提醒历史待决')
  $miHist.add_Click({ Show-History })
  [void]$menu.Items.Add($miHist)

  $miPause = New-Object System.Windows.Forms.ToolStripMenuItem('暂停 1 小时')
  $miPause.add_Click({
    Toggle-Pause
    if ($script:PausedUntil) { $script:MenuPause.Text = '取消暂停' } else { $script:MenuPause.Text = '暂停 1 小时' }
  })
  [void]$menu.Items.Add($miPause)

  $miAuto = New-Object System.Windows.Forms.ToolStripMenuItem('开机自启')
  $miAuto.CheckOnClick = $false
  $miAuto.add_Click({
    Toggle-Autostart
    $script:MenuAuto.Checked = (Test-Autostart)
  })
  [void]$menu.Items.Add($miAuto)

  [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
  $miSet = New-Object System.Windows.Forms.ToolStripMenuItem('打开设置')
  $miSet.add_Click({ Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $script:SettingsPath + '"') })
  [void]$menu.Items.Add($miSet)

  $miReload = New-Object System.Windows.Forms.ToolStripMenuItem('重新加载配置')
  $miReload.add_Click({ Invoke-ReloadSettings })
  [void]$menu.Items.Add($miReload)

  [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
  $miExit = New-Object System.Windows.Forms.ToolStripMenuItem('退出')
  $miExit.add_Click({
    if ($script:Ticker) { $script:Ticker.Stop() }
    foreach ($w in @($script:Watchers)) { try { $w.EnableRaisingEvents = $false; $w.Dispose() } catch { } }
    if ($script:Tray) { $script:Tray.Visible = $false; $script:Tray.Dispose() }
    [System.Windows.Forms.Application]::Exit()
  })
  [void]$menu.Items.Add($miExit)

  $tray.ContextMenuStrip = $menu
  $tray.add_DoubleClick({
    $script:SnoozeUntil = $null
    if ($script:Queue.Count -gt 0) { Show-Alert }
  })

  $script:Tray = $tray
  $script:MenuCount = $miCount
  $script:MenuPause = $miPause
  $script:MenuAuto = $miAuto
  $miAuto.Checked = (Test-Autostart)
  if ($script:PausedUntil) { $miPause.Text = '取消暂停' }
}

function Invoke-Tick {
  try {
    Update-PushTasks
    if ($script:PausedUntil -and (Get-Date) -ge $script:PausedUntil) {
      $script:PausedUntil = $null
      $script:Settings.pausedUntil = ''
      Save-RemindSettings -Settings $script:Settings -Path $script:SettingsPath
      Write-RemindLog '暂停结束'
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
      $stamp = (Get-Item $script:SettingsPath).LastWriteTimeUtc
      if ($stamp -ne $script:SettingsStamp) { Invoke-ReloadSettings }
    }
    Update-Alive
    Invoke-CtlCheck
    $signal = $false
    try { $signal = [RemindSignal]::Dirty } catch { }
    $due = ((Get-Date) - $script:LastScan).TotalSeconds -ge [int]$script:Settings.pollSeconds
    if ($signal -or $script:Dirty -or $due) {
      $wasDirty = $script:Dirty
      Invoke-Scan
      if ($script:Queue.Count -gt 0) { Write-RemindLog ('扫描后待决=' + $script:Queue.Count + ' history=' + $script:HistoryCount) }
      $script:LastScan = Get-Date
      $script:Dirty = $false
      try { [RemindSignal]::Dirty = $false } catch { }
    }
    if ($script:MenuCount) { $script:MenuCount.Text = '待决：' + $script:Queue.Count + '（历史 ' + $script:HistoryCount + '）' }
    Update-Tray

    if ($script:Queue.Count -eq 0 -and $script:Overlay.Count -eq 0) { return }
    if ($script:Overlay.Count -gt 0) { return }

    $now = Get-Date
    if ($script:PausedUntil -and $now -lt $script:PausedUntil) { return }
    if ($script:SnoozeUntil -and $now -lt $script:SnoozeUntil) { return }
    if ($script:SnoozeUntil -and $now -ge $script:SnoozeUntil) { $script:SnoozeUntil = $null }

    Show-Alert
  } catch {
    Write-RemindLog ('主循环异常：' + $_.Exception.Message) -Level 'ERROR'
  }
}

$script:AllowClose = $false
$script:AliveStamp = $null
$script:CtlStamp = [datetime]::MinValue
$script:SoundTimer = $null
$script:WatchFailed = $false
$script:ScanFailed = $false
$script:IconNormal = New-TrayIcon -Color ([System.Drawing.Color]::FromArgb(240, 160, 60)) -File 'tray.ico'
$script:IconFailed = New-TrayIcon -Color ([System.Drawing.Color]::FromArgb(140, 140, 140)) -File 'tray-error.ico'
$script:LastScan = Get-Date
Initialize-NewSpaces
Start-Watchers
Invoke-Scan
New-Tray
Update-Tray

$ticker = New-Object System.Windows.Forms.Timer
$ticker.Interval = 500
$ticker.add_Tick({ Invoke-Tick })
$ticker.Start()
$script:Ticker = $ticker

Update-Alive
Write-RemindLog ('启动 pid=' + $PID + ' spaces=' + (@($script:Settings.spaces).Count) + ' screens=' + $script:Settings.screens + ' signal=' + $script:HasSignal)

[System.Windows.Forms.Application]::Run()
