<#
  setup-path.ps1 —— 把工作区里装的命令行工具加进用户 PATH（不用管理员）
  用法：
    powershell -ExecutionPolicy Bypass -File .\setup-path.ps1
    powershell -ExecutionPolicy Bypass -File .\setup-path.ps1 -Remove
#>
param([switch]$Remove)

$ErrorActionPreference = 'Stop'
$ws = Split-Path $PSScriptRoot -Parent

$bins = @(
    (Join-Path $ws 'tools\bin'),
    (Join-Path $ws 'tools\uvpkg\bin'),
    (Join-Path $ws 'tools\uv-tools'),
    (Join-Path $ws 'tools\gh\bin'),
    (Join-Path $ws 'tools\fd\fd-v10.5.2-x86_64-pc-windows-msvc'),
    (Join-Path $ws 'tools\pandoc\pandoc-3.14'),
    (Join-Path $ws 'tools\ffmpeg\ffmpeg-n9.1-latest-win64-gpl-shared-9.1\bin')
) | Where-Object { Test-Path $_ }

$cur = [Environment]::GetEnvironmentVariable('Path', 'User')
if (-not $cur) { $cur = '' }
$parts = $cur -split ';' | Where-Object { $_ -and $_.Trim() }

if ($Remove) {
    $kept = $parts | Where-Object { $bins -notcontains $_ }
    [Environment]::SetEnvironmentVariable('Path', ($kept -join ';'), 'User')
    Write-Host "已移除 $($bins.Count) 个目录。" -ForegroundColor Green
} else {
    $added = @()
    foreach ($b in $bins) {
        if ($parts -notcontains $b) { $parts += $b; $added += $b }
    }
    [Environment]::SetEnvironmentVariable('Path', ($parts -join ';'), 'User')
    if ($added.Count -eq 0) {
        Write-Host 'PATH 里已经有了，无需改动。' -ForegroundColor DarkGray
    } else {
        Write-Host "已加入 $($added.Count) 个目录：" -ForegroundColor Green
        $added | ForEach-Object { Write-Host "  $_" }
    }
}

Write-Host '提示：新开的终端才会生效；当前窗口可先执行：' -ForegroundColor DarkGray
$bins | ForEach-Object { Write-Host "  `$env:Path = `"$_;`$env:Path`"" }