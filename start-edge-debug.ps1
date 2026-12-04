<#
  start-edge-debug.ps1 —— 启动一个带调试端口的 Edge，供 Playwright MCP 用 CDP 接管

  为什么必须这样：本机上 Playwright MCP 自己 launch Edge 会卡死在等待 CDP 握手
  （浏览器起来了，但 MCP 永远等不到连接）；而 --cdp-endpoint 连一个已经跑着的
  Edge 完全正常。所以由这个脚本负责起浏览器，MCP 只负责连。

  用法：
    powershell -ExecutionPolicy Bypass -File .\start-edge-debug.ps1
    powershell -ExecutionPolicy Bypass -File .\start-edge-debug.ps1 -Headless
    powershell -ExecutionPolicy Bypass -File .\start-edge-debug.ps1 -Stop
#>
param(
    [int]$Port = 9333,
    [switch]$Headless,
    [switch]$Stop,
    [switch]$Watch,
    [int]$IntervalSeconds = 30
)

$ErrorActionPreference = 'Stop'
$ws = Split-Path $PSScriptRoot -Parent
$profileDir = Join-Path $ws 'tools\cdp-profile'
$edge = @(
    "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
    "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1

if (-not $edge) { throw '找不到 msedge.exe' }

if ($Stop) {
    Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" |
        Where-Object { $_.CommandLine -match "remote-debugging-port=$Port" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Write-Host "已停止调试端口 $Port 上的 Edge" -ForegroundColor Green
    return
}

function Test-DebugPort {
    param([int]$P)
    try {
        $v = & curl.exe -s --max-time 3 "http://127.0.0.1:$P/json/version" 2>$null
        return ($v -match 'webSocketDebuggerUrl')
    } catch { return $false }
}

# 守护模式：登录时由 Startup 里的 vbs 拉起，隐藏运行，只负责「端口没了就补一个」
if ($Watch) {
    $logFile = Join-Path $ws 'tools\pw-temp\edge-watch.log'
    New-Item -ItemType Directory -Force -Path (Split-Path $logFile -Parent) | Out-Null
    while ($true) {
        if (-not (Test-DebugPort -P $Port)) {
            $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
            Add-Content $logFile "$stamp edge down, restarting"
            $argList = @('-NoProfile','-WindowStyle','Hidden','-ExecutionPolicy','Bypass','-File',"`"$PSCommandPath`"",'-Port',$Port)
            if ($Headless) { $argList += '-Headless' }
            Start-Process powershell -ArgumentList $argList -WindowStyle Hidden | Out-Null
        }
        Start-Sleep -Seconds $IntervalSeconds
    }
}

# 已经在跑就直接复用
$alive = $false
try {
    $v = & curl.exe -s --max-time 3 "http://127.0.0.1:$Port/json/version" 2>$null
    if ($v -match 'webSocketDebuggerUrl') { $alive = $true }
} catch { }

if ($alive) {
    Write-Host "调试端口 $Port 已在监听，直接复用。" -ForegroundColor DarkGray
} else {
    New-Item -ItemType Directory -Force -Path $profileDir | Out-Null
    $args = @(
        "--remote-debugging-port=$Port",
        "--user-data-dir=$profileDir",
        '--no-first-run',
        '--no-default-browser-check'
    )
    if ($Headless) { $args = @('--headless=new') + $args }
    $args += 'about:blank'
    Start-Process $edge -ArgumentList $args | Out-Null
    Start-Sleep -Seconds 4
    Write-Host "已启动 Edge（端口 $Port）" -ForegroundColor Green
}

$info = & curl.exe -s --max-time 5 "http://127.0.0.1:$Port/json/version" 2>$null
if ($info -match 'webSocketDebuggerUrl') {
    $o = $info | ConvertFrom-Json
    Write-Host ("  {0}" -f $o.Browser) -ForegroundColor Cyan
    Write-Host ("  {0}" -f $o.webSocketDebuggerUrl) -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '现在 Playwright MCP 可以用：--cdp-endpoint http://127.0.0.1:' -NoNewline
    Write-Host $Port -ForegroundColor Yellow
} else {
    throw "端口 $Port 没有响应，Edge 没起来"
}