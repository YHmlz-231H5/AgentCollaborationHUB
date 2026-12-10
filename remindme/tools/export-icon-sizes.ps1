$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$out = Join-Path (Get-Location) 'board\out\icon-check'
New-Item -ItemType Directory -Path $out -Force | Out-Null
$ico = Join-Path (Get-Location) 'remindme\assets\tray.ico'
$icoErr = Join-Path (Get-Location) 'remindme\assets\tray-error.ico'

function Export-Size([string]$path, [int]$size, [string]$name) {
  $icon = New-Object System.Drawing.Icon($path, $size, $size)
  $bmp = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.Clear([System.Drawing.Color]::Transparent)
  $g.DrawIcon($icon, 0, 0)
  $g.Dispose()
  $bmp.Save((Join-Path $out ($name + '-' + $size + '.png')), [System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose(); $icon.Dispose()
}

foreach ($s in 16, 20, 24, 32, 48) {
  Export-Size $ico $s 'tray'
  Export-Size $icoErr $s 'err'
}
'exported'
Get-ChildItem $out | ForEach-Object { '  ' + $_.Name + ' ' + $_.Length }