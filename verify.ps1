<#
  verify.ps1 —— 复测 GitHub 各域名可达性与耗时（不需要管理员）
  用法：powershell -ExecutionPolicy Bypass -File .\verify.ps1
#>
$ErrorActionPreference = 'SilentlyContinue'

function Test-Host2($h) {
    $ips = (Resolve-DnsName $h -Type A -ErrorAction SilentlyContinue | Where-Object IPAddress).IPAddress | Select-Object -Unique
    $ipStr = if ($ips) { ($ips -join ',') } else { '(无解析)' }
    $tcp = Test-NetConnection $h -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue
    $code = '-'
    if ($tcp) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try { $r = Invoke-WebRequest "https://$h" -UseBasicParsing -TimeoutSec 8 -MaximumRedirection 2; $code = "$($r.StatusCode)" }
        catch { $code = 'ERR' }
        $sw.Stop()
        $code = "$code $($sw.ElapsedMilliseconds)ms"
    }
    [pscustomobject]@{ Host = $h; IP = $ipStr; TCP443 = $tcp; HTTP = $code }
}

'=== DNS / 连通性 ==='
$hosts = 'github.com','api.github.com','codeload.github.com','raw.githubusercontent.com',
         'objects.githubusercontent.com','avatars.githubusercontent.com','gist.github.com',
         'github.githubassets.com','github.global.ssl.fastly.net'
$hosts | ForEach-Object { Test-Host2 $_ } | Format-Table -AutoSize

'=== 污染判定 ==='
$fastly = (Resolve-DnsName 'github.global.ssl.fastly.net' -Type A -ErrorAction SilentlyContinue | Where-Object IPAddress).IPAddress
if ($fastly -match '^31\.13\.') {
    "  [污染] github.global.ssl.fastly.net -> $fastly 属于 Facebook 段，被投毒"
} elseif ($fastly) {
    "  [正常] github.global.ssl.fastly.net -> $fastly"
} else {
    "  [异常] github.global.ssl.fastly.net 无解析"
}
$gist = (Resolve-DnsName 'gist.github.com' -Type A -ErrorAction SilentlyContinue | Where-Object IPAddress).IPAddress
if ($gist -match '^(46\.82\.|78\.16\.|59\.24\.)') {
    "  [污染] gist.github.com -> $gist 为投毒地址"
} else {
    "  [正常] gist.github.com -> $gist"
}

'=== 加速镜像（下载走这里最稳）==='
$target = 'https://raw.githubusercontent.com/octocat/Hello-World/master/README'
foreach ($m in @(
    @{n='gh-proxy.com'; u="https://gh-proxy.com/$target"},
    @{n='ghproxy.net';  u="https://ghproxy.net/$target"},
    @{n='ghfast.top';   u="https://ghfast.top/$target"},
    @{n='gh.llkk.cc';   u="https://gh.llkk.cc/$target"}
)) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try { $r = Invoke-WebRequest $m.u -UseBasicParsing -TimeoutSec 8; $sw.Stop(); "  OK   $($m.n)  $($r.RawContentLength)B  $($sw.ElapsedMilliseconds)ms" }
    catch { $sw.Stop(); "  FAIL $($m.n)  $($sw.ElapsedMilliseconds)ms" }
}

'=== 工具链 ==='
"  git : " + $(if (Get-Command git -ErrorAction SilentlyContinue) { (git --version) } else { '未安装（winget install --id Git.Git -e）' })
"  代理: " + $(if ($env:HTTPS_PROXY) { $env:HTTPS_PROXY } else { '未设置' })