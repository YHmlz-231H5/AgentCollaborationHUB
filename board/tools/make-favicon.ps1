#requires -Version 7.0
# 生成协作看板的网站图标（红底 + 隶书「协」）：16/32/48 PNG + 多尺寸 ICO
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$OutDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'web\public'
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

function New-Rounded([System.Drawing.RectangleF]$r, [single]$rad) {
  $p = New-Object System.Drawing.Drawing2D.GraphicsPath
  $d = $rad * 2
  $p.AddArc($r.X, $r.Y, $d, $d, 180, 90)
  $p.AddArc($r.Right - $d, $r.Y, $d, $d, 270, 90)
  $p.AddArc($r.Right - $d, $r.Bottom - $d, $d, $d, 0, 90)
  $p.AddArc($r.X, $r.Bottom - $d, $d, $d, 90, 90)
  $p.CloseFigure()
  return $p
}

function New-Badge([int]$size) {
  $bmp = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
  $g.Clear([System.Drawing.Color]::Transparent)

  $pad = [single]([math]::Max(0.5, $size * 0.02))
  $rect = New-Object System.Drawing.RectangleF($pad, $pad, ($size - 2 * $pad), ($size - 2 * $pad))
  $path = New-Rounded $rect ([single][math]::Max(2, $size * 0.22))
  $c1 = [System.Drawing.Color]::FromArgb(255, 214, 62, 52)
  $c2 = [System.Drawing.Color]::FromArgb(255, 173, 33, 27)
  $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, $c1, $c2, [single]90)
  $g.FillPath($brush, $path)

  # 小于 24 用雅黑 Bold 保证可读，24+ 用隶书
  if ($size -le 20) { $family = 'Microsoft YaHei'; $style = [System.Drawing.FontStyle]::Bold; $ratio = 0.80 }
  else { $family = '隶书'; $style = [System.Drawing.FontStyle]::Regular; $ratio = 0.82 }

  $big = [int]($size * 4)
  $tmp = New-Object System.Drawing.Bitmap($big, $big, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $gt = [System.Drawing.Graphics]::FromImage($tmp)
  $gt.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
  $gt.Clear([System.Drawing.Color]::Transparent)
  $fTmp = New-Object System.Drawing.Font($family, [single]($big * 0.9), $style, [System.Drawing.GraphicsUnit]::Pixel)
  $sf = New-Object System.Drawing.StringFormat
  $sf.Alignment = [System.Drawing.StringAlignment]::Center
  $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
  $sf.FormatFlags = [System.Drawing.StringFormatFlags]::NoClip
  $gt.DrawString([string][char]0x534F, $fTmp, [System.Drawing.Brushes]::White, (New-Object System.Drawing.RectangleF(0, 0, $big, $big)), $sf)
  $gt.Dispose(); $fTmp.Dispose(); $sf.Dispose()

  $minX = $big; $minY = $big; $maxX = -1; $maxY = -1
  for ($y = 0; $y -lt $big; $y++) {
    for ($x = 0; $x -lt $big; $x++) {
      if ($tmp.GetPixel($x, $y).A -gt 24) {
        if ($x -lt $minX) { $minX = $x }; if ($x -gt $maxX) { $maxX = $x }
        if ($y -lt $minY) { $minY = $y }; if ($y -gt $maxY) { $maxY = $y }
      }
    }
  }
  if ($maxX -ge 0) {
    $sw = $maxX - $minX + 1; $sh = $maxY - $minY + 1
    $target = [single]($size * $ratio)
    $k = [single]([math]::Min($target / $sw, $target / $sh))
    $dw = [single]($sw * $k); $dh = [single]($sh * $k)
    $src = New-Object System.Drawing.Rectangle($minX, $minY, $sw, $sh)
    $dst = New-Object System.Drawing.RectangleF([single](($size - $dw) / 2), [single](($size - $dh) / 2), $dw, $dh)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.DrawImage($tmp, $dst, $src, [System.Drawing.GraphicsUnit]::Pixel)
  }
  $tmp.Dispose(); $brush.Dispose(); $path.Dispose(); $g.Dispose()
  return $bmp
}

function Save-Png([int]$size, [string]$name) {
  $b = New-Badge $size
  $b.Save((Join-Path $OutDir $name), [System.Drawing.Imaging.ImageFormat]::Png)
  $b.Dispose()
}

Save-Png 16 'favicon-16.png'
Save-Png 32 'favicon-32.png'
Save-Png 48 'favicon-48.png'
Save-Png 180 'favicon-180.png'

# 多尺寸 ICO（16/32/48，PNG 帧）
$frames = @()
foreach ($s in 16, 32, 48) {
  $b = New-Badge $s
  $ms = New-Object System.IO.MemoryStream
  $b.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
  $frames += [pscustomobject]@{ Size = $s; Data = $ms.ToArray() }
  $ms.Dispose(); $b.Dispose()
}
$fs = [System.IO.File]::Create((Join-Path $OutDir 'favicon.ico'))
$bw = New-Object System.IO.BinaryWriter($fs)
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$frames.Count)
$offset = 6 + 16 * $frames.Count
foreach ($f in $frames) {
  $bw.Write([byte]$f.Size); $bw.Write([byte]$f.Size); $bw.Write([byte]0); $bw.Write([byte]0)
  $bw.Write([uint16]1); $bw.Write([uint16]32)
  $bw.Write([uint32]$f.Data.Length); $bw.Write([uint32]$offset)
  $offset += $f.Data.Length
}
foreach ($f in $frames) { $bw.Write($f.Data) }
$bw.Flush(); $bw.Dispose(); $fs.Dispose()

Get-ChildItem $OutDir | ForEach-Object { '  ' + $_.Name + '  ' + $_.Length + 'B' }