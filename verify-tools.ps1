<#
  verify-tools.ps1 —— 在一个新终端里验证工作区装的所有命令行工具
  注意：从别的进程 Start-Process 出来的窗口会继承旧环境，
        所以这里先从注册表重新拼一次 PATH，保证看到的是用户级配置的真实效果。
#>

$machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
$user = [Environment]::GetEnvironmentVariable('Path', 'User')
$env:Path = "$machine;$user"

Write-Host ''
Write-Host '=== 新终端重新加载 PATH 后的结果 ===' -ForegroundColor Cyan
Write-Host ''

$tools = @(
    @{ Name = 'git';        Args = '--version' },
    @{ Name = 'gh';         Args = '--version' },
    @{ Name = 'uv';         Args = '--version' },
    @{ Name = 'uvx';        Args = '--version' },
    @{ Name = 'markitdown'; Args = '--version' },
    @{ Name = 'ffmpeg';     Args = '-version' },
    @{ Name = 'ffprobe';    Args = '-version' },
    @{ Name = 'pandoc';     Args = '--version' },
    @{ Name = 'jq';         Args = '--version' },
    @{ Name = 'fd';         Args = '--version' }
)

$ok = 0; $bad = 0
foreach ($t in $tools) {
    $cmd = Get-Command $t.Name -ErrorAction SilentlyContinue
    if (-not $cmd) {
        Write-Host ("  [缺] {0,-11} 找不到" -f $t.Name) -ForegroundColor Red
        $bad++
        continue
    }
    $ver = & $t.Name $t.Args 2>&1 | Select-Object -First 1
    if ($t.Name -eq 'ffmpeg' -or $t.Name -eq 'ffprobe') {
        $ver = ($ver -split ' ')[2]
    }
    Write-Host ("  [OK] {0,-11} {1}" -f $t.Name, $ver) -ForegroundColor Green
    Write-Host ("       {0}" -f $cmd.Source) -ForegroundColor DarkGray
    $ok++
}

Write-Host ''
Write-Host ("可用 {0} 个，缺失 {1} 个" -f $ok, $bad) -ForegroundColor Cyan
Write-Host ''
Write-Host '这个窗口可以关掉了。' -ForegroundColor DarkGray
Write-Host ''
Read-Host '按回车关闭'