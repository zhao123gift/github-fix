<#
  apply-hosts.ps1 —— 固定 GitHub CDN 域名解析，绕开 DNS 污染
  用法（需要管理员，脚本会自提升）：
    powershell -ExecutionPolicy Bypass -File .\apply-hosts.ps1
    powershell -ExecutionPolicy Bypass -File .\apply-hosts.ps1 -Revert
#>
param([switch]$Revert)

$ErrorActionPreference = 'Stop'

# 自提升
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    # 注意：$arg 为空字符串时放进 -ArgumentList 会报 "argument is null or empty"，
    # 所以只把真正需要的参数拼进去，且别用 $args（自动变量）。
    $argList = @('-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$PSCommandPath`"")
    if ($Revert) { $argList += '-Revert' }
    Start-Process powershell -Verb RunAs -ArgumentList $argList | Out-Null
    Write-Host '已请求管理员权限，请在弹出的窗口里确认。' -ForegroundColor Yellow
    return
}

$hostsPath = "$env:WINDIR\System32\drivers\etc\hosts"
$begin = '# >>> github-fix begin >>>'
$end   = '# <<< github-fix end <<<'

# 备份（只备份一次，保留原始）
$bak = "$hostsPath.bak-githubfix"
if (-not (Test-Path $bak)) { Copy-Item $hostsPath $bak -Force; Write-Host "已备份 hosts -> $bak" -ForegroundColor DarkGray }

$lines = Get-Content $hostsPath -Encoding UTF8

# 先剥离旧块
$out = New-Object System.Collections.Generic.List[string]
$skip = $false
foreach ($l in $lines) {
    if ($l.Trim() -eq $begin) { $skip = $true;  continue }
    if ($l.Trim() -eq $end)   { $skip = $false; continue }
    if (-not $skip) { $out.Add($l) }
}

if (-not $Revert) {
    # 2026-12-04 13:1x 实测（curl --resolve 逐 IP 打 github.com 首页）：
    #   github.com           20.200.245.247  → 200 / 742ms   ← 唯一能过的入口
    #   github.com           20.205.243.166  → 超时 12s（DNS 默认给的就是它，所以要固定）
    #   140.82.112.3 / .113.3 / 4.237.22.38  → TLS 能握手，HTTP 一律超时
    # 一旦上面那条失效，重跑 _tmp\tls-probe.ps1 换 IP，再改这一行。
    $block = @(
        $begin
        '# 由 github-fix 生成，删掉本块即可还原',
        '20.200.245.247   github.com',
        '20.200.245.247   www.github.com',
        '20.200.245.247   gist.github.com',
        '20.205.243.168   api.github.com',
        '20.205.243.165   codeload.github.com',
        '185.199.108.133  raw.githubusercontent.com',
        '185.199.109.133  raw.githubusercontent.com',
        '185.199.110.133  raw.githubusercontent.com',
        '185.199.111.133  raw.githubusercontent.com',
        '185.199.108.133  objects.githubusercontent.com',
        '185.199.108.133  avatars.githubusercontent.com',
        '185.199.108.133  camo.githubusercontent.com',
        '185.199.108.133  gist.githubusercontent.com',
        '185.199.108.133  user-images.githubusercontent.com',
        '185.199.108.133  media.githubusercontent.com',
        '185.199.108.133  private-user-images.githubusercontent.com',
        '185.199.109.215  github.githubassets.com',
        '185.199.108.215  github.githubassets.com',
        $end
    )
    $out.Add('')
    $block | ForEach-Object { $out.Add($_) }
    Write-Host '已写入 GitHub 解析块。' -ForegroundColor Green
} else {
    Write-Host '已移除 GitHub 解析块（其余 hosts 内容保持不变）。' -ForegroundColor Green
}

Set-Content -Path $hostsPath -Value $out -Encoding UTF8

ipconfig /flushdns | Out-Null
Write-Host 'DNS 缓存已刷新。' -ForegroundColor Green
Write-Host '下一步：关闭浏览器重开，或运行 .\verify.ps1 复测。' -ForegroundColor Cyan
Start-Sleep -Seconds 3