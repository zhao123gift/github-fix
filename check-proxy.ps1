<#
  check-proxy.ps1 —— 判断「代理是否真的接管了 GitHub 全链路」，而不是只看客户端亮没亮
  用法（不需要管理员）：
    powershell -ExecutionPolicy Bypass -File .\check-proxy.ps1
  判定逻辑：四个漏点逐个查 —— 系统代理 / TUN 网卡 / DNS 是否还被本地 UDP53 接走 / 程序自身是否认代理
#>
$ErrorActionPreference = 'SilentlyContinue'

function Line($n, $s) { Write-Host ("[{0}] {1}" -f $n, $s) }
function Ok($s)   { Write-Host "  [OK]   $s" -ForegroundColor Green }
function Bad($s)  { Write-Host "  [缺]   $s" -ForegroundColor Red }
function Warn($s) { Write-Host "  [注意] $s" -ForegroundColor Yellow }

Write-Host "===== 1. 系统代理（只覆盖认 WinINET 的程序）=====" -ForegroundColor Cyan
$ie = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
if ($ie.ProxyEnable -eq 1) { Ok "系统代理已开: $($ie.ProxyServer)" } else { Bad "系统代理未开（ProxyEnable=0）" }
if ($env:HTTPS_PROXY) { Ok "环境变量 HTTPS_PROXY=$env:HTTPS_PROXY" } else { Warn "HTTPS_PROXY 未设置（cmd / 部分 CLI 只认环境变量）" }

Write-Host "`n===== 2. TUN 网卡（唯一能接管 UDP 和所有程序的方式）=====" -ForegroundColor Cyan
$tun = Get-NetAdapter | Where-Object {
    $_.Status -eq 'Up' -and ($_.InterfaceDescription -match 'Wintun|TAP|WireGuard|sing-tun|Clash|utun' -or $_.Name -match 'Mihomo|Clash|TUN|singbox')
}
if ($tun) {
    foreach ($t in $tun) { Ok "发现 TUN 网卡: $($t.Name)  ($($t.InterfaceDescription))  ifIndex=$($t.ifIndex)" }
} else { Bad "没有 TUN 网卡 —— 说明只开了系统代理，UDP/53 与不认代理的程序仍在裸奔" }

Write-Host "`n===== 3. DNS 泄漏（污染从这条缝钻进来）=====" -ForegroundColor Cyan
$viaLocal = (Resolve-DnsName 'github.global.ssl.fastly.net' -Type A -ErrorAction SilentlyContinue | Where-Object IPAddress).IPAddress
if ($viaLocal) {
    if ($viaLocal -match '^(31\.13\.|243\.|0\.0\.0\.0)') { Bad "本地解析仍在被投毒: $($viaLocal -join ',')" }
    elseif ($viaLocal -match '^(198\.18\.|198\.19\.)') { Ok "本地解析返回 fake-ip: $($viaLocal -join ',')（DNS 已被代理接管）" }
    else { Warn "本地解析: $($viaLocal -join ',')（看着正常，需确认是否来自远程 DoH）" }
} else { Warn "github.global.ssl.fastly.net 无解析" }
Line '查询用哪个 DNS' ((Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object {$_.ServerAddresses} | ForEach-Object { "$($_.InterfaceAlias)=$($_.ServerAddresses -join '/')" }) -join '  ')
Line '53 端口监听' ((Get-NetTCPConnection -LocalPort 53 -State Listen -ErrorAction SilentlyContinue | ForEach-Object { $_.OwningProcess } | Select-Object -Unique) -join ',')

Write-Host "`n===== 4. 真实连通性（这是最终判据）=====" -ForegroundColor Cyan
$targets = 'github.com','raw.githubusercontent.com','github.githubassets.com','gist.github.com','objects.githubusercontent.com','codeload.github.com'
foreach ($h in $targets) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $r = Invoke-WebRequest "https://$h" -UseBasicParsing -TimeoutSec 10 -MaximumRedirection 2
        $sw.Stop(); Ok ("{0,-34} HTTP {1}  {2}ms" -f $h, $r.StatusCode, $sw.ElapsedMilliseconds)
    } catch {
        $sw.Stop()
        $code = $_.Exception.Response.StatusCode.value__
        if ($code) { Ok ("{0,-34} HTTP {1}  {2}ms" -f $h, $code, $sw.ElapsedMilliseconds) }
        else { Bad ("{0,-34} 失败  {1}ms  {2}" -f $h, $sw.ElapsedMilliseconds, $_.Exception.Message.Split([char]10)[0]) }
    }
}

Write-Host "`n===== 5. git / ssh 是否也走了代理 =====" -ForegroundColor Cyan
if (Get-Command git -ErrorAction SilentlyContinue) {
    Line 'git 版本' (git --version)
    $gp = git config --global --get http.proxy
    if ($gp) { Ok "git http.proxy=$gp" } else { Warn "git 未配 http.proxy（HTTPS 协议会绕过代理）" }
    $sp = git config --global --get core.sshCommand
    if ($sp) { Ok "git core.sshCommand=$sp" } else { Warn "git ssh 未配 ProxyCommand（SSH 协议不走 WinINET）" }
    Write-Host "`n  --- git ls-remote 实测（3 秒超时）---"
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $out = git -c core.askPass= ls-remote --heads https://github.com/octocat/Hello-World 2>&1 | Select-Object -First 2
    $sw.Stop()
    if ($LASTEXITCODE -eq 0) { Ok "ls-remote 成功 $($sw.ElapsedMilliseconds)ms" } else { Bad "ls-remote 失败 $($sw.ElapsedMilliseconds)ms : $out" }
} else { Bad "git 未安装 —— 无法验证 clone/push 链路" }

Write-Host "`n===== 6. 出口 IP（确认流量真的出去了）=====" -ForegroundColor Cyan
try {
    $ip = (Invoke-RestMethod 'https://api.ipify.org?format=json' -TimeoutSec 8).ip
    Ok "出口 IP: $ip"
} catch { Warn "取出口 IP 失败（可能是代理拦了，也可能是没网）" }
try {
    $g = Invoke-RestMethod 'https://ipinfo.io/json' -TimeoutSec 8
    Ok "出口归属: $($g.city) / $($g.country) / $($g.org)"
} catch { Warn "ipinfo 查询失败" }

Write-Host "`n===== 结论怎么看 =====" -ForegroundColor Cyan
Write-Host "  1 有 TUN + 3 fake-ip + 4 六个域名全 OK + 5 ls-remote OK  => 才算「彻底」"
Write-Host "  只有系统代理、没有 TUN      => 只覆盖了一半程序，UDP/53 仍在漏"
Write-Host "  4 里 raw 仍失败             => 代理规则漏了 githubusercontent，补 DOMAIN-SUFFIX 规则"