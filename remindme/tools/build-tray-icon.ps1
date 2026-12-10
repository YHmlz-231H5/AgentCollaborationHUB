#requires -Version 7.0
# 生成 remindme 托盘图标（隶书「审」+ 红印章），输出多尺寸 ICO
param(
  [string]$OutDir = (Join-Path (Split-Path -Parent $PSScriptRoot) 'assets')
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$Sizes = @(16, 20, 24, 32, 40, 48, 64, 256)

function New-RoundedPath([System.Drawing.RectangleF]$r, [single]$rad) {
  $p = New-Object System.Drawing.Drawing2D.GraphicsPath
  $d = $rad * 2
  $p.AddArc($r.X, $r.Y, $d, $d, 180, 90)
  $p.AddArc($r.Right - $d, $r.Y, $d, $d, 270, 90)
  $p.AddArc($r.Right - $d, $r.Bottom - $d, $d, $d, 0, 90)
  $p.AddArc($r.X, $r.Bottom - $d, $d, $d, 90, 90)
  $p.CloseFigure()
  return $p
}

function Get-FontFamily {
  $installed = (New-Object System.Drawing.Text.InstalledFontCollection).Families | ForEach-Object { $_.Name }
  foreach ($n in @('隶书', '华文隶书', 'LiSu')) {
    if ($installed -contains $n) { return $n }
  }
  return 'Microsoft YaHei'
}

function New-SealBitmap([int]$size, [bool]$failed) {
  $bmp = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
  $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
  $g.Clear([System.Drawing.Color]::Transparent)

  $pad = [single]([math]::Max(0.5, $size * 0.02))
  $rect = New-Object System.Drawing.RectangleF($pad, $pad, ($size - 2 * $pad), ($size - 2 * $pad))
  $rad = [single][math]::Max(1.5, $size * 0.2)
  $path = New-RoundedPath $rect $rad

  if ($failed) {
    $c1 = [System.Drawing.Color]::FromArgb(255, 122, 122, 122)
    $c2 = [System.Drawing.Color]::FromArgb(255, 88, 88, 88)
  } else {
    $c1 = [System.Drawing.Color]::FromArgb(255, 214, 62, 52)
    $c2 = [System.Drawing.Color]::FromArgb(255, 173, 33, 27)
  }
  $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, $c1, $c2, [single]90)
  $g.FillPath($brush, $path)

  if ($size -ge 32) {
    $inset = [single]($size * 0.085)
    $r2 = New-Object System.Drawing.RectangleF($inset, $inset, ($size - 2 * $inset), ($size - 2 * $inset))
    $p2 = New-RoundedPath $r2 ([single]([math]::Max(1, $size * 0.15)))
    $penW = [single][math]::Max(0.8, $size * 0.018)
    $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(80, 255, 255, 255)), $penW
    $g.DrawPath($pen, $p2)
    $pen.Dispose(); $p2.Dispose()
  }

  # 小尺寸用黑体粗体（隶书的细横在 16/20px 会糊成一条），24+ 才用隶书
  if ($size -le 20) {
    $family = 'Microsoft YaHei'
    $style = [System.Drawing.FontStyle]::Bold
    $scale = 0.72
  } else {
    $family = Get-FontFamily
    $style = [System.Drawing.FontStyle]::Regular
    $scale = if ($size -le 24) { 0.76 } else { 0.70 }
  }
  $fontSize = [single]($size * $scale)
  $font = New-Object System.Drawing.Font($family, $fontSize, $style, [System.Drawing.GraphicsUnit]::Pixel)
  $fmt = New-Object System.Drawing.StringFormat
  $fmt.Alignment = [System.Drawing.StringAlignment]::Center
  $fmt.LineAlignment = [System.Drawing.StringAlignment]::Center
  $fmt.FormatFlags = [System.Drawing.StringFormatFlags]::NoClip
  $textRect = New-Object System.Drawing.RectangleF(0, ($size * 0.01), $size, $size)
  $g.DrawString([string][char]0x5BA1, $font, [System.Drawing.Brushes]::White, $textRect, $fmt)

  $font.Dispose(); $fmt.Dispose(); $brush.Dispose(); $path.Dispose(); $g.Dispose()
  return $bmp
}

function Get-DibBytes([System.Drawing.Bitmap]$bmp) {
  $w = $bmp.Width; $h = $bmp.Height
  $ms = New-Object System.IO.MemoryStream
  $bw = New-Object System.IO.BinaryWriter($ms)
  $bw.Write([uint32]40); $bw.Write([int32]$w); $bw.Write([int32]($h * 2))
  $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]0)
  $bw.Write([uint32]($w * $h * 4)); $bw.Write([int32]0); $bw.Write([int32]0)
  $bw.Write([uint32]0); $bw.Write([uint32]0)
  $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
  $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $buf = New-Object byte[] ($data.Stride * $h)
  [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $buf, 0, $buf.Length)
  $bmp.UnlockBits($data)
  for ($y = $h - 1; $y -ge 0; $y--) { $bw.Write($buf, ($y * $data.Stride), ($w * 4)) }
  $rowBytes = [int](([math]::Floor(([math]::Ceiling($w / 8.0) + 3) / 4)) * 4)
  $zeros = New-Object byte[] ($rowBytes * $h)
  $bw.Write($zeros, 0, $zeros.Length)
  $bw.Flush()
  # 一元逗号：阻止 PowerShell 把 byte[] 拆成对象流
  return ,$ms.ToArray()
}

function Write-Ico([string]$Path, [bool]$failed) {
  $frames = @()
  foreach ($s in $Sizes) {
    $bmp = New-SealBitmap $s $failed
    if ($s -ge 256) {
      $ms = New-Object System.IO.MemoryStream
      $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
      $bytes = $ms.ToArray()
      $ms.Dispose()
    } else {
      $bytes = [byte[]](Get-DibBytes $bmp)
    }
    $frames += [pscustomobject]@{ Size = $s; Data = $bytes }
    $bmp.Dispose()
  }
  $fs = [System.IO.File]::Create($Path)
  $bw = New-Object System.IO.BinaryWriter($fs)
  $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$frames.Count)
  $offset = 6 + 16 * $frames.Count
  foreach ($f in $frames) {
    $dim = if ($f.Size -ge 256) { 0 } else { $f.Size }
    $bw.Write([byte]$dim); $bw.Write([byte]$dim)
    $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32)
    $bw.Write([uint32]$f.Data.Length); $bw.Write([uint32]$offset)
    $offset += $f.Data.Length
  }
  foreach ($f in $frames) { $bw.Write($f.Data) }
  $bw.Flush(); $bw.Dispose(); $fs.Dispose()
  return $frames.Count
}

New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$n1 = Write-Ico (Join-Path $OutDir 'tray.ico') $false
$n2 = Write-Ico (Join-Path $OutDir 'tray-error.ico') $true
'font=' + (Get-FontFamily)
'tray.ico frames=' + $n1
'tray-error.ico frames=' + $n2
Get-ChildItem $OutDir | ForEach-Object { '  ' + $_.Name + '  ' + $_.Length + 'B' }