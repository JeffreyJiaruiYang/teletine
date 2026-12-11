# 等 XIAO 进入刷机模式（出现带 INFO_UF2.TXT 的 U 盘），然后把 uf2 拷进去
$uf2 = Join-Path $PSScriptRoot 'omi_devkit1_softoff.uf2'
Write-Host "等待刷机模式：请快速按两下 RST ..."
for ($i = 0; $i -lt 600; $i++) {
  $d = Get-Volume | Where-Object { $_.DriveLetter -and (Test-Path "$($_.DriveLetter):\INFO_UF2.TXT") } | Select-Object -First 1
  if ($d) {
    $root = "$($d.DriveLetter):\"
    Get-Content "$root\INFO_UF2.TXT" | Select-Object -First 3
    Copy-Item $uf2 $root
    Write-Host "已拷贝到 $root，板子会自动重启"
    exit 0
  }
  Start-Sleep -Seconds 1
}
Write-Host "10 分钟内没等到刷机模式"
exit 1
