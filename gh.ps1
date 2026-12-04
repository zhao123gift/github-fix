<#
  gh.ps1 —— GitHub 访问助手：直连优先，失败自动落镜像
  用法（不需要管理员）：
    powershell -ExecutionPolicy Bypass -File .\gh.ps1 test
    powershell -ExecutionPolicy Bypass -File .\gh.ps1 mirrors
    powershell -ExecutionPolicy Bypass -File .\gh.ps1 raw    octocat/Hello-World/master/README [输出文件]
    powershell -ExecutionPolicy Bypass -File .\gh.ps1 clone  octocat/Hello-World [目录]
    powershell -ExecutionPolicy Bypass -File .\gh.ps1 dl     OWNER/REPO TAG FILE [输出目录]
    powershell -ExecutionPolicy Bypass -File .\gh.ps1 curl   <任意 github URL>
    powershell -ExecutionPolicy Bypass -File .\gh.ps1 setup-git [-All]
    powershell -ExecutionPolicy Bypass -File .\gh.ps1 unsetup-git

  策略依据（2026-12-02 实测）：
    直连 git clone 3.4MB/2.3s ≈ 1506 KB/s；镜像 clone 同仓库 76s ≈ 46 KB/s（慢 33 倍）
    → clone 默认先直连，失败才落镜像
    直连 raw.githubusercontent.com 间歇性 TLS 阻断 → raw/静态资源默认走镜像
#>
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('test','raw','clone','dl','curl','setup-git','unsetup-git','mirrors')]
    [string]$Cmd,

    [Parameter(Position = 1)][string]$Arg1,
    [Parameter(Position = 2)][string]$Arg2,
    [Parameter(Position = 3)][string]$Arg3,
    [Parameter(Position = 4)][string]$Arg4,

    # setup-git 时连主站 github.com 一起改写（默认只改写 raw/gist）
    [switch]$All
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# ---------- 镜像池 ----------
# 2026-12-03 晚实测：只有前两个活；ghfast / gh.llkk / ghproxy.cc 全超时或 404，留在池里只会白等 6s×3
$MirrorPool = [ordered]@{
    'ghproxy.net'  = 'https://ghproxy.net/'
    'gh-proxy.com' = 'https://gh-proxy.com/'
}
$MirrorPoolDead = [ordered]@{
    'ghfast.top'   = 'https://ghfast.top/'
    'gh.llkk.cc'   = 'https://gh.llkk.cc/'
    'ghproxy.cc'   = 'https://ghproxy.cc/'
}

$CacheFile = Join-Path $PSScriptRoot '.mirror-cache.txt'
$CacheTTL  = [TimeSpan]::FromMinutes(30)
$Probe     = 'https://raw.githubusercontent.com/octocat/Hello-World/master/README'

# ---------- git 自举 ----------
# 本机实测：C:\Users\<user> 根部不可写（git 建不了 .gitconfig → "could not lock config file"），
# 所以把全局配置指到工作区，并自举 PortableGit 路径。
function Initialize-Git {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        $cands = @(
            (Join-Path $PSScriptRoot '..\tools\PortableGit\cmd'),
            (Join-Path $PSScriptRoot '..\..\tools\PortableGit\cmd'),
            'C:\Program Files\Git\cmd'
        )
        foreach ($c in $cands) {
            $p = [IO.Path]::GetFullPath($c)
            if (Test-Path (Join-Path $p 'git.exe')) { $env:Path = "$p;" + $env:Path; break }
        }
    }
    if (-not $env:GIT_CONFIG_GLOBAL) {
        $g = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\tools\gitconfig\global.gitconfig'))
        $dir = Split-Path $g -Parent
        if (Test-Path $dir) { $env:GIT_CONFIG_GLOBAL = $g }
    }
}

function Assert-Git { Initialize-Git; if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw 'git 不可用：见 README「git 安装」一节' } }

# 真做一次 TLS 握手判断直连可用性。TCP 通不代表能用：这台机器上 github.com 长期是
# 「443 连得上、TLS 握手被 SNI 掐断」，只测端口会误判成可用，然后白等 3×21 秒。
function Test-Tls443($hostname, $timeoutMs = 3000) {
    $tcp = $null
    try {
        $tcp = New-Object Net.Sockets.TcpClient
        $ar = $tcp.BeginConnect($hostname, 443, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne($timeoutMs)) { return $false }
        $tcp.EndConnect($ar)
        $cb = [Net.Security.RemoteCertificateValidationCallback] { param($s, $c, $ch, $e) $true }
        $ssl = New-Object Net.Security.SslStream($tcp.GetStream(), $false, $cb)
        $iar = $ssl.BeginAuthenticateAsClient($hostname, $null, [Security.Authentication.SslProtocols]::Tls12, $false, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($timeoutMs)) { return $false }
        $ssl.EndAuthenticateAsClient($iar)
        return $true
    } catch {
        return $false
    } finally {
        if ($tcp) { try { $tcp.Close() } catch {} }
    }
}

# ---------- 镜像选择 ----------
function Get-CachedMirror {
    if (Test-Path $CacheFile) {
        try { $o = Get-Content $CacheFile -Raw | ConvertFrom-Json } catch { return $null }
        if ($o.name -and $o.time -and (([datetime]$o.time) -gt (Get-Date).Add(-$CacheTTL))) {
            return [pscustomobject]@{ Name = $o.name; Base = $MirrorPool[$o.name] }
        }
    }
    return $null
}

function Set-CachedMirror($name) {
    @{ name = $name; time = (Get-Date).ToString('o') } | ConvertTo-Json -Compress | Set-Content $CacheFile -Encoding UTF8
}

function Resolve-Mirror {
    param([switch]$Force)
    if (-not $Force) {
        $c = Get-CachedMirror
        if ($c) { Write-Host "  镜像(缓存): $($c.Name)" -ForegroundColor DarkGray; return $c }
    }
    Write-Host '  正在探测镜像...' -ForegroundColor DarkGray
    foreach ($name in $MirrorPool.Keys) {
        $u = $MirrorPool[$name] + $Probe
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $r = Invoke-WebRequest $u -UseBasicParsing -TimeoutSec 6
            $sw.Stop()
            if ($r.StatusCode -eq 200 -and $r.Content -match 'Hello World') {
                Write-Host ("  [用] {0,-14} {1}ms" -f $name, $sw.ElapsedMilliseconds) -ForegroundColor Green
                Set-CachedMirror $name
                return [pscustomobject]@{ Name = $name; Base = $MirrorPool[$name] }
            }
            Write-Host ("  [废] {0,-14} 内容不对" -f $name) -ForegroundColor DarkGray
        } catch {
            $sw.Stop()
            Write-Host ("  [废] {0,-14} {1}ms" -f $name, $sw.ElapsedMilliseconds) -ForegroundColor DarkGray
        }
    }
    throw '所有镜像都不可用。改 DNS、或改用代理。'
}

function Show-Mirrors {
    Write-Host "`n=== 镜像池实测（13 字节探针，只证明能连）===" -ForegroundColor Cyan
    foreach ($name in $MirrorPool.Keys) {
        $u = $MirrorPool[$name] + $Probe
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $r = Invoke-WebRequest $u -UseBasicParsing -TimeoutSec 6
            $sw.Stop()
            $mark = if ($r.Content -match 'Hello World') { 'OK  ' } else { 'BAD ' }
            Write-Host ("  {0} {1,-14} {2,6}ms" -f $mark, $name, $sw.ElapsedMilliseconds)
        } catch {
            $sw.Stop()
            Write-Host ("  FAIL {0,-14} {1,6}ms" -f $name, $sw.ElapsedMilliseconds) -ForegroundColor DarkGray
        }
    }
    Write-Host "`n  提醒：小探针通过 ≠ 大文件快。大文件要单独测速（见 README 速度榜）。`n" -ForegroundColor DarkGray
}

function Invoke-Download($url, $outFile) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    Invoke-WebRequest $url -UseBasicParsing -OutFile $outFile -TimeoutSec 300
    $sw.Stop()
    $size = (Get-Item $outFile).Length
    $kbps = if ($sw.ElapsedMilliseconds -gt 0) { [math]::Round($size / 1KB / ($sw.ElapsedMilliseconds / 1000), 1) } else { 0 }
    Write-Host ("  完成: {0}  {1} KB  {2}ms  {3} KB/s" -f $outFile, [math]::Round($size / 1KB, 1), $sw.ElapsedMilliseconds, $kbps) -ForegroundColor Green
}

# ---------- 主逻辑 ----------
switch ($Cmd) {

    'mirrors' { Show-Mirrors }

    'test' {
        $m = Resolve-Mirror -Force
        Write-Host "`n  选中镜像: $($m.Name)  ->  $($m.Base)" -ForegroundColor Cyan
        Write-Host '  常用:' -ForegroundColor Cyan
        Write-Host '    .\gh.ps1 raw   octocat/Hello-World/master/README'
        Write-Host '    .\gh.ps1 clone octocat/Hello-World .\hello'
        Write-Host '    .\gh.ps1 setup-git'
    }

    'raw' {
        if (-not $Arg1) { throw '需要 OWNER/REPO/BRANCH/PATH' }
        $m = Resolve-Mirror
        $url = $m.Base + 'https://raw.githubusercontent.com/' + $Arg1.TrimStart('/')
        if ($Arg2) { Invoke-Download $url $Arg2 }
        else { (Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 60).Content }
    }

    'clone' {
        if (-not $Arg1) { throw '需要 OWNER/REPO' }
        Assert-Git
        $repo = $Arg1.TrimEnd('/')
        if ($repo -notmatch '\.git$') { $repo += '.git' }
        $slug = $repo -replace '\.git$',''
        $dest = $Arg2
        $official = "https://github.com/$repo"

        # 预探测：github.com 是「TCP 通、TLS 握手被掐」的 SNI 阻断，只测 443 端口没用。
        # 这里真做一次 TLS 握手（3s 超时），不通就直接走镜像——省下硬等三轮直连的 90 秒。
        $directAlive = Test-Tls443 'github.com' 3000
        if (-not $directAlive) { Write-Host '  [预探] github.com TLS 3s 握手失败 → 跳过直连，直接走镜像' -ForegroundColor Yellow }

        # 直连重试 3 次：实测 github.com 会「整段掐断几十秒再放行」（8s 超时连否三次，几分钟后同一条命令秒过），
        # 单次失败就判死会让整轮白跑。每次失败立刻换一条新连接重试。
        $tries = if ($directAlive) { 3 } else { 0 }
        for ($i = 1; $i -le $tries; $i++) {
            Write-Host "  [直连 $i/3] git clone $official" -ForegroundColor DarkGray
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            # 2>&1 先接住 stderr：5.1 会把原生命令的 stderr 直接渲染成红色 NativeCommandError，
            # 看着像脚本崩了，其实只是 git 在说「连不上」。这里自己降级成灰字。
            if ($dest) { $out = & git clone --quiet $official $dest 2>&1 } else { $out = & git clone --quiet $official 2>&1 }
            $code = $LASTEXITCODE
            $sw.Stop()
            if ($code -eq 0) {
                Write-Host "  clone 完成（直连）$($sw.ElapsedMilliseconds)ms" -ForegroundColor Green
                return
            }
            Write-Host "  直连失败（$($sw.ElapsedMilliseconds)ms）" -ForegroundColor Yellow
            if ($out) { $out | Select-Object -First 3 | ForEach-Object { Write-Host ("    git: " + $_) -ForegroundColor DarkGray } }
            if ($dest -and (Test-Path $dest)) { Remove-Item $dest -Recurse -Force -ErrorAction SilentlyContinue }
            if ($i -lt $tries) { Start-Sleep -Seconds 2 }
        }

        # 兜底不能再用「git clone 镜像地址」：实测 ghproxy.net 对 git smart-http 直接回 500，
        # 只有 codeload 的 archive/zip 能过。所以兜底 = 镜像下 zip 快照 + 解包 + 补一个 git 仓库壳。
        Write-Host '  直连不通/全失败 → 落镜像取 zip 快照（无提交历史）' -ForegroundColor Yellow
        $m = Resolve-Mirror
        $target = if ($dest) { $dest } else { Split-Path $slug -Leaf }
        $branch = 'master'
        # 临时文件放脚本旁 _cache：%TEMP% 下 git 建 work tree 会被拒（本机实测 Permission denied）
        $cacheDir = Join-Path $PSScriptRoot '_cache'
        New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
        $tmpZip = Join-Path $cacheDir ("gh-" + [guid]::NewGuid().ToString('N').Substring(0,8) + ".zip")
        $got = $false
        $bases = @($m.Base) + @($MirrorPool.Values | Where-Object { $_ -ne $m.Base }) + @('https://gh-proxy.com/')
        foreach ($br in @('master','main')) {
            # 每个镜像试两轮：镜像本身也在抖，同一地址第二次常常就过
            foreach ($round in 1..2) {
                foreach ($base in $bases) {
                    $u = $base + "https://github.com/$slug/archive/refs/heads/$br.zip"
                    try {
                        Write-Host "  [镜像] $br  <- $base" -ForegroundColor DarkGray
                        Invoke-WebRequest $u -UseBasicParsing -OutFile $tmpZip -TimeoutSec 180
                        if ((Get-Item $tmpZip).Length -gt 0) { $branch = $br; $got = $true; break }
                    } catch {
                        Write-Host "  [废] $base $br" -ForegroundColor DarkGray
                    }
                }
                if ($got) { break }
            }
            if ($got) { break }
        }
        if (-not $got) { throw 'clone 失败：直连三次 + 两个镜像的 zip 都不通。跑 .\check-proxy.ps1 看链路。' }

        $tmpDir = Join-Path $cacheDir ("x-" + [guid]::NewGuid().ToString('N').Substring(0,8))
        Expand-Archive -Path $tmpZip -DestinationPath $tmpDir -Force
        $inner = Get-ChildItem $tmpDir -Directory | Select-Object -First 1
        if (-not $inner) { throw 'zip 解出来是空的，镜像给了个坏包' }
        if (Test-Path $target) { Remove-Item $target -Recurse -Force -ErrorAction SilentlyContinue }
        Move-Item $inner.FullName $target
        Remove-Item $tmpDir, $tmpZip -Recurse -Force -ErrorAction SilentlyContinue

        Push-Location $target
        git init --quiet
        git remote add origin $official
        # core.autocrlf=false：快照要跟上游一字不差，不许在这台机器上把 LF 改成 CRLF
        git -c core.autocrlf=false add -A
        git -c core.autocrlf=false -c user.name=github-fix -c user.email=github-fix@local commit --quiet -m "snapshot via mirror ($branch)" | Out-Null
        Pop-Location
        Write-Host "  zip 快照完成：$target（$branch 分支，无历史；push 需代理）" -ForegroundColor Green
    }

    'dl' {
        if (-not $Arg1 -or -not $Arg2 -or -not $Arg3) { throw '需要 OWNER/REPO TAG FILE [输出目录]' }
        $m = Resolve-Mirror
        $url = $m.Base + "https://github.com/$($Arg1.TrimEnd('/'))/releases/download/$Arg2/$Arg3"
        $dir = if ($Arg4) { $Arg4 } else { '.' }
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        Invoke-Download $url (Join-Path $dir $Arg3)
    }

    'curl' {
        if (-not $Arg1) { throw '需要完整 github URL' }
        $m = Resolve-Mirror
        (Invoke-WebRequest ($m.Base + $Arg1) -UseBasicParsing -TimeoutSec 60).Content
    }

    'setup-git' {
        Assert-Git
        $m = Resolve-Mirror
        $b = $m.Base
        $allSources = @('https://github.com/', 'https://raw.githubusercontent.com/', 'https://gist.githubusercontent.com/', 'https://codeload.github.com/')
        foreach ($src in $allSources) { git config --global --unset "url.$b$src.insteadOf" 2>$null }

        # 默认只改写 raw/gist：直连 clone 实测快 30 倍，改写主站会毁掉 clone 速度
        $sources = @('https://raw.githubusercontent.com/', 'https://gist.githubusercontent.com/')
        if ($All) { $sources += @('https://github.com/', 'https://codeload.github.com/') }
        foreach ($src in $sources) { git config --global ("url.$b$src.insteadOf") $src }

        Write-Host "`n  已配置 git 改写（前缀 $b）:" -ForegroundColor Green
        git config --global --get-regexp '^url\.' | ForEach-Object { Write-Host "    $_" }
        if (-not $All) { Write-Host '  注意：github.com 主站未改写，clone 走直连。要全走镜像加 -All' -ForegroundColor DarkGray }
        Write-Host "`n  撤销: .\gh.ps1 unsetup-git" -ForegroundColor DarkGray
    }

    'unsetup-git' {
        Assert-Git
        $keys = git config --global --get-regexp '^url\..*\.insteadof$' 2>$null
        foreach ($k in $keys) {
            $name = ($k -split '\s+', 2)[0]
            if ($name -match 'ghproxy|gh-proxy|ghfast|gh\.llkk') { git config --global --unset $name }
        }
        $left = git config --global --get-regexp '^url\.' 2>$null
        if (-not $left) { Write-Host '  已全部撤销，git 恢复直连' -ForegroundColor Green }
        else { Write-Host "  仍保留:`n$left" -ForegroundColor Yellow }
    }
}