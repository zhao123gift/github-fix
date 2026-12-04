<#
  set-doh.ps1 —— 开启 Windows 11 原生 DoH（DNS over HTTPS），根治 UDP 53 投毒
  用法：
    powershell -ExecutionPolicy Bypass -File .\set-doh.ps1              # 以太网 + WLAN 切到 1.1.1.1/8.8.8.8 并开 DoH
    powershell -ExecutionPolicy Bypass -File .\set-doh.ps1 -Revert      # 还原为自动获取
    powershell -ExecutionPolicy Bypass -File .\set-doh.ps1 -InterfaceAlias 'WLAN'
#>
param(
    [switch]$Revert,
    [string]$InterfaceAlias = ''
)

$ErrorActionPreference = 'Stop'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    $parts = @('-NoProfile','-ExecutionPolicy','Bypass','-File',"`"$PSCommandPath`"")
    if ($Revert) { $parts += '-Revert' }
    if ($InterfaceAlias) { $parts += @('-InterfaceAlias', $InterfaceAlias) }
    Start-Process powershell -Verb RunAs -ArgumentList $parts | Out-Null
    Write-Host '已请求管理员权限，请在弹出的窗口里确认。' -ForegroundColor Yellow
    return
}

# 目标网卡：默认挑已连接、有网关的
$targets = if ($InterfaceAlias) {
    @(Get-NetAdapter -Name $InterfaceAlias)
} else {
    Get-NetAdapter | Where-Object { $_.Status -eq 'Up' -and $_.InterfaceDescription -notmatch 'Hyper-V|Loopback|虚拟' }
}

if ($Revert) {
    foreach ($t in $targets) {
        Set-DnsClientServerAddress -InterfaceIndex $t.ifIndex -ResetServerAddresses
        Write-Host "已把 $($t.Name) 的 DNS 还原为自动获取" -ForegroundColor Green
    }
    Clear-DnsClientCache
    return
}

# 1.1.1.1 / 8.8.8.8 的 DoH 模板 Win11 自带，先确保 AllowFallbackToUdp 关掉（禁止回落明文）
$templates = @{
    '1.1.1.1' = 'https://cloudflare-dns.com/dns-query'
    '8.8.8.8' = 'https://dns.google/dns-query'
    '9.9.9.9' = 'https://dns.quad9.net/dns-query'
}
foreach ($ip in $templates.Keys) {
    try {
        Set-DnsClientDohServerAddress -ServerAddress $ip -DohTemplate $templates[$ip] `
            -AllowFallbackToUdp $false -AutoUpgrade $true -ErrorAction Stop
        Write-Host "DoH 模板已就绪: $ip -> $($templates[$ip])" -ForegroundColor DarkGray
    } catch {
        Write-Host "DoH 模板写入失败($ip): $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

foreach ($t in $targets) {
    Set-DnsClientServerAddress -InterfaceIndex $t.ifIndex -ServerAddresses @('1.1.1.1','8.8.8.8')
    Write-Host "已把 $($t.Name) 的 DNS 设为 1.1.1.1 / 8.8.8.8（DoH）" -ForegroundColor Green
}

Clear-DnsClientCache
Write-Host ''
Write-Host '验证是否真的走了 DoH：' -ForegroundColor Cyan
Write-Host '  Get-DnsClientDohStatus' -ForegroundColor DarkGray
Write-Host '  Resolve-DnsName github.global.ssl.fastly.net' -ForegroundColor DarkGray
Write-Host '若结果不再是 31.13.x.x（Facebook 段），说明污染已消除。' -ForegroundColor DarkGray
Start-Sleep -Seconds 3