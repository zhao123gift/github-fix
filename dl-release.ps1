param(
    [Parameter(Mandatory=$true)][string]$Repo,
    [Parameter(Mandatory=$true)][string]$Tag,
    [Parameter(Mandatory=$true)][string]$Name,
    [Parameter(Mandatory=$true)][string]$OutDir,
    [int]$MaxTries = 4
)

# GitHub release 资产下载器：API 取真实大小与 sha256，多镜像重试，下完必须校验通过才算成功。
# 2026-12-04 实测：镜像会把 zip 下断（8.6MB 的 uv 拿到半截），不校验的话解压才报
# "找不到中央目录结尾记录"，根本看不出是下载问题。

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$out = Join-Path $OutDir $Name

Write-Host "[查询] $Repo@$Tag"
$json = & curl.exe -sL --max-time 30 "https://api.github.com/repos/$Repo/releases/tags/$Tag" 2>$null
$rel = $json | ConvertFrom-Json
if (-not $rel.assets) {
    $json = & curl.exe -sL --max-time 30 "https://api.github.com/repos/$Repo/releases/latest" 2>$null
    $rel = $json | ConvertFrom-Json
}
$asset = $rel.assets | Where-Object { $_.name -eq $Name } | Select-Object -First 1
if (-not $asset) {
    Write-Host "[资产清单] 可选："
    $rel.assets.name | Where-Object { $_ -match 'win|exe|zip' } | ForEach-Object { "   $_" }
    throw "找不到资产 $Name"
}
$wantSize = [int64]$asset.size
$digest = $asset.digest
Write-Host ("[资产] {0}  {1:N1} MB  {2}" -f $asset.name, ($wantSize/1MB), $digest)

# 源顺序按 2026-12-04 实测排：直连最快且支持 Range；gh-proxy.com 能过但会断；
# ghproxy.net 对 release 资产直接 500（它只代理 raw / archive），放最后兜底。
$mirrors = @('', 'https://gh-proxy.com/', 'https://ghproxy.net/')
$ok = $false
for ($i = 1; $i -le $MaxTries -and -not $ok; $i++) {
    $base = $mirrors[($i - 1) % $mirrors.Count]
    $tagName = if ($base -eq '') { '直连' } else { $base.TrimEnd('/') }
    $url = if ($base -eq '') { $asset.browser_download_url } else { $base + $asset.browser_download_url }
    Write-Host "[第 $i 次] $tagName"
    if (Test-Path $out) { Remove-Item $out -Force }

    # 续传循环：镜像经常中途断（curl 18 bytes missing），断了就 -C - 接着下，直到没进展为止
    for ($seg = 1; $seg -le 6; $seg++) {
        $before = if (Test-Path $out) { (Get-Item $out).Length } else { 0 }
        & curl.exe -sS -L -C - --fail --connect-timeout 20 --max-time 900 `
            --speed-limit 30720 --speed-time 45 -o $out $url 2>&1 | Out-Null
        $after = if (Test-Path $out) { (Get-Item $out).Length } else { 0 }
        if ($after -ge $wantSize) { break }
        if ($after -le $before) { break }   # 没有进展，换源
        Write-Host ("   续传：{0:N1}/{1:N1} MB" -f ($after/1MB), ($wantSize/1MB))
    }

    if (-not (Test-Path $out)) { Write-Host '   没下到文件'; continue }
    $got = (Get-Item $out).Length
    if ($got -ne $wantSize) {
        Write-Host ("   大小不符：{0:N0} / {1:N0} 字节，换源重试" -f $got, $wantSize)
        continue
    }
    if ($digest -and $digest.StartsWith('sha256:')) {
        $h = (Get-FileHash $out -Algorithm SHA256).Hash.ToLower()
        if ($h -ne $digest.Substring(7)) {
            Write-Host "   sha256 不符，重试"
            continue
        }
        Write-Host "   sha256 校验通过"
    }
    $ok = $true
}

if (-not $ok) { throw "下载失败：$Name（试了 $MaxTries 次）" }
Write-Host "[完成] $out  $([math]::Round((Get-Item $out).Length/1MB,2)) MB"