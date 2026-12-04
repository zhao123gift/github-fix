# GitHub 访问受限 —— 本机实测诊断与处置

> 实测时间：2026-12-03 22:0x 复测（上一版 2026-12-02 22:0x），本机 Windows 11 26200
> 结论先行：**12-02 主站还能开，12-03 晚上主站也掐了** —— `github.com:443` TCP 能连、TLS 握手 3 秒超时（SNI 阻断从 raw 扩散到了主站）。现在 `git clone` 直连一律卡 21s 失败，必须走镜像取 zip。`.\gh.ps1 clone` 已按这个现实改写：**TLS 预探 3s → 直连最多 3 次 → 镜像 zip 快照（19s 出结果，不再是 94s 报错）**。

## 一、实测证据

| 域名 | 解析结果 | TCP 443 | HTTPS | 判定 |
|---|---|---|---|---|
| github.com | 20.6.7.17 / 20.247.166.64 / 20.205.243.166（每次不同） | ✅ | 200，460ms，5/5 稳定 | 可用，但解析在飘 |
| api.github.com | 20.205.243.168 | ✅ | 200，366ms | 可用 |
| codeload.github.com | 20.247.166.65 | ✅ | 200，1548ms | 可用，偏慢 |
| raw.githubusercontent.com | 185.199.10x.133 | ✅ | **TLS 握手超时 8s** | **SNI 阻断** |
| objects.githubusercontent.com | 185.199.11x.133 | ✅ | ERR 1037ms | 不稳定 |
| avatars.githubusercontent.com | 185.199.10x.133 | ✅ | 200，1850ms | 能用，慢 |
| github.githubassets.com | 185.199.10x.215 | ✅ | **ERR 1119ms** | 样式/JS 加载失败 → 页面卡 |
| gist.github.com | 46.82.174.68 / 78.16.49.15 / 243.185.187.39 | ❌ | - | **DNS 投毒** |
| github.global.ssl.fastly.net | 31.13.95.48（Facebook 段）/ 199.96.58.157 / 空 | ❌ | - | **DNS 投毒** |

**两条独立的故障，别混为一谈：**

1. **DNS 投毒**（UDP 53 明文被抢答）：同一个域名每次查询返回不同的假 IP，还会返回 `31.13.x.x`（Facebook）、`243.185.x.x`（保留段）这种一眼假的地址。→ 用 **DoH** 或 **hosts 固定** 解决。
2. **SNI 阻断**（TCP 通了但 TLS 握不上）：`raw.githubusercontent.com`、`github.githubassets.com` 就是这种，TCP 443 显示 True 却拿不到证书。→ **改 DNS 没用**，必须走**镜像**或**代理**。

## 二、三条路，按「立刻能用 → 根治」排

### 路线 1：镜像加速（零安装，30 秒起效，实测可用）

镜像实测（目标：`raw.githubusercontent.com/octocat/Hello-World/master/README`）：

| 镜像 | 结果 |
|---|---|
| `ghproxy.net` | ✅ 1578ms |
| `gh-proxy.com` | ✅ 3624ms |
| `ghfast.top` | ❌ 超时 |
| `gh.llkk.cc` | ❌ 超时 |
| `raw.gitmirror.com` | ❌ 证书错误 |
| `cdn.jsdelivr.net` | ❌ 超时 |

**用法**：在原始 GitHub URL 前面拼镜像前缀。

```powershell
# raw 文件
https://ghproxy.net/https://raw.githubusercontent.com/OWNER/REPO/main/FILE

# release 资产 / archive
https://ghproxy.net/https://github.com/OWNER/REPO/releases/download/v1.0/x.zip

# 整包快照（clone 的替代品，2026-12-03 起 clone 实际就走这条）
https://ghproxy.net/https://github.com/OWNER/REPO/archive/refs/heads/main.zip
```

> **`git clone 镜像地址` 已经不能用了**：2026-12-03 实测 `https://ghproxy.net/https://github.com/octocat/Hello-World.git` 直接回 **HTTP 500**。这类镜像只代理 codeload 的 `archive/zip` 和 raw 文件，**不代理 git smart-http**（不存在 `info/refs?service=git-upload-pack`）。想要带提交历史的真 clone，只有装代理（路线 3）一条路；不装代理就只能拿 zip 快照。

**git 全局改写 —— 交给 `gh.ps1`，它会先探活再写，并且默认只改写 raw/gist：**

```powershell
cd C:\Users\zhao\Documents\deepseek-harness\default-workspace\github-fix
powershell -ExecutionPolicy Bypass -File .\gh.ps1 setup-git      # 只改 raw/gist（推荐）
powershell -ExecutionPolicy Bypass -File .\gh.ps1 setup-git -All # 连 github.com 主站也改（clone 会变慢 30 倍，别加）
powershell -ExecutionPolicy Bypass -File .\gh.ps1 unsetup-git    # 撤销
```

> **为什么不改主站**：实测直连 `git clone` 一个 3.4MB 仓库 **2.3 秒 / 1506 KB/s**，同仓库走 `ghproxy.net` 镜像 **76 秒 / 46 KB/s**——镜像慢 33 倍。改写了 `https://github.com/` 就等于把快的路堵了。

### gh.ps1 全部命令

| 命令 | 作用 |
|---|---|
| `.\gh.ps1 test` | 探测镜像池，选最快的一个，结果缓存 30 分钟 |
| `.\gh.ps1 mirrors` | 全量实测镜像池，打印耗时 |
| `.\gh.ps1 raw OWNER/REPO/BRANCH/PATH [输出文件]` | 取 raw 文件（走镜像），不给文件名就打到屏幕 |
| `.\gh.ps1 clone OWNER/REPO [目录]` | **TLS 预探 3s → 直连最多 3 次 → 失败落镜像 zip 快照**；直连通时是真 clone（完整历史），兜底时是快照（自动 `git init` + remote 指官方） |
| `.\gh.ps1 dl OWNER/REPO TAG FILE [输出目录]` | 下 release 资产（走镜像） |
| `.\gh.ps1 curl <任意 github URL>` | 原样过镜像取内容 |
| `.\gh.ps1 setup-git [-All]` / `unsetup-git` | 写/撤 git 全局 `insteadOf` 改写 |

### 2026-12-02 夜 实测速度榜（同一台机器，反复测）

| 通道 | 速度 | 结论 |
|---|---|---|
| **直连 `git clone`（httpie/cli 3.4MB）** | **2.3s / 1506 KB/s** | **最快，作为默认** |
| 镜像 `git clone`（同仓库） | 76s / 46 KB/s | 慢 33 倍，只作兜底 |
| 直连 github.com releases（Git 安装包 66MB） | 135 KB/s，尾部冲到 4.96 MB/s | 波动极大，但支持续传 |
| `gh-proxy.com` 下同一个包 | 228 KB/s，最差掉到 18 KB/s | 忽快忽慢 |
| `ghproxy.net` 续传 | 29 KB/s | **不支持 Range 续传**（`curl -C -` 报 exit 18） |
| 镜像探活（13 字节 README） | 2–4 秒 | 只证明"能连"，不代表大文件快 |

**三条教训：**
1. **小文件探活通过 ≠ 大文件能下。** 13 字节的探针 600ms 就回，66MB 的包可能只有 18 KB/s。
2. **镜像不一定比直连快。** 这一晚直连 clone 快 33 倍，直连 releases 也更快。谁快取决于当时链路，别预设。
3. **速度随时间变**，`gh.ps1 test` 每 30 分钟重探一次，缓存在 `.mirror-cache.txt`。

### 2026-12-03 22:0x 复测（策略已按这一轮整体改写）

| 动作 | 结果 |
|---|---|
| `github.com` TLS 握手（3s 上限） | **失败 3.0s**（TCP 能连、握手被掐，比 12-02 恶化） |
| `codeload.github.com` TLS | 失败 0.3s |
| `raw.githubusercontent.com` TLS | 失败 3.1s |
| `git clone https://github.com/octocat/Hello-World.git` | 失败 21s（`RPC failed; curl 28` / `Connection reset`）/ 偶尔 57s |
| `git clone https://ghproxy.net/https://github.com/...` | **HTTP 500**（镜像不代理 smart-http） |
| 镜像 zip `.../archive/refs/heads/master.zip`（ghproxy.net） | 首次 OK 17.5s，随后抖动失败 → 换 `gh-proxy.com` OK |
| 镜像 raw 13B README | OK 0.5–0.9s |
| 改造后 `.\gh.ps1 clone` 端到端 | **19s 成功**（3s 预探 + zip + `git init`） |
| 改造前同一命令 | 94s 后报错退出 |

这一晚镜像池只剩两个活的：

| 镜像 | raw 探活 |
|---|---|
| `ghproxy.net` | 0.5–2.5s ✅ |
| `gh-proxy.com` | 4.5–5.6s ✅（慢，但常是唯一能过的） |
| `ghfast.top` / `gh.llkk.cc` / `ghproxy.cc` / `ghp.ci` / `gh.xxooo.cf` | 全超时或 404 ❌ |

对应的两处改动（`gh.ps1`）：
1. **直连先做 TLS 握手探测**（`Test-Tls443`，3s）。只测 `Test-NetConnection` 会骗人：这台机器 443 端口是通的，挂的是握手，实测硬等三轮直连要 90s。
2. **兜底改成 zip 快照**：`git init` + `git add` + 提交 + `remote origin` 指回官方。快照没有提交历史，但目录结构、文件内容与上游一致（`core.autocrlf=false`，不让人在这台机器上把 LF 改成 CRLF）。

### 路线 2：修 DNS（解决投毒，5 分钟）

Windows 11 26200 原生支持 DoH，脚本已备好，**会弹 UAC**：

```powershell
cd C:\Users\zhao\Documents\deepseek-harness\default-workspace\github-fix
powershell -ExecutionPolicy Bypass -File .\set-doh.ps1            # 开 DoH，DNS 切 1.1.1.1 / 8.8.8.8
powershell -ExecutionPolicy Bypass -File .\set-doh.ps1 -Revert    # 一键还原
```

> ⚠️ 你现在「以太网」的 DNS 是 `9.11.0.1`，看着像公司/VPN 下发的内网 DNS。**只改 WLAN 先试**：
> `.\set-doh.ps1 -InterfaceAlias 'WLAN'`。内网域名解析依赖 `9.11.0.1` 的话，全局改会断内网访问。

hosts 固定方案（配合 DoH 用，或单独用）：

```powershell
powershell -ExecutionPolicy Bypass -File .\apply-hosts.ps1           # 写入 github-fix 标记块 + 备份 hosts
powershell -ExecutionPolicy Bypass -File .\apply-hosts.ps1 -Revert   # 删除该块
```

脚本只增删 `# >>> github-fix begin >>>` 到 `# <<< github-fix end <<<` 之间的内容，其他行原样保留，首次运行备份为 `hosts.bak-githubfix`。

**注意**：hosts 只能治投毒，治不了 `raw.githubusercontent.com` 的 SNI 阻断 —— 这条路修完，raw 该失败还是失败，raw 请走路线 1 的镜像。

### 路线 3：代理客户端（唯一根治 SNI 阻断）

本机目前**没有任何代理客户端在跑**（7890/7891/7897/1080/10808/10809/8080/2080 全部未监听，系统代理 `ProxyEnable=0`，`HTTPS_PROXY` 为空）。

有订阅的话，随便装一个（Clash Verge / v2rayN / sing-box），开「规则模式」+ 系统代理，或 TUN 模式。装完给 git 配一次：

```powershell
git config --global http.https://github.com/.proxy http://127.0.0.1:7890
netsh winhttp set proxy 127.0.0.1:7890
$env:HTTPS_PROXY = "http://127.0.0.1:7890"   # 当前会话临时用
```

没有订阅的折中：**FastGithub / dev-sidecar** 这类「本地 DNS + IP 优选」小工具，能缓解 DNS 投毒和部分 CDN 域名，对 SNI 阻断同样无能为力。

## 三、git 已装好（PortableGit，无需管理员）

```
C:\Users\zhao\Documents\deepseek-harness\default-workspace\tools\PortableGit\
git version 2.56.1.windows.1
```

已加入用户 PATH（`...\PortableGit\cmd` 和 `...\PortableGit\bin` 在最前），新开终端直接 `git --version` 就有。

### 怎么装的（winget 走不通，别照抄官方写法）

`winget install --id Git.Git` **会卡死**：winget 拿到清单后，安装器是从
`https://github.com/git-for-windows/git/releases/download/...` 直连下载的，
这一步正好撞在被墙的 github releases 上，8 分钟零进度。log 里能看到它停在
`DeliveryOptimization downloading from url: https://github.com/...`。

实际走通的路径：

```powershell
# 1) 走镜像下 PortableGit（自解压 7z，不需要管理员）
curl.exe -L -o PortableGit.7z.exe "https://gh-proxy.com/https://github.com/git-for-windows/git/releases/download/v2.56.1.windows.1/PortableGit-2.56.1-64-bit.7z.exe"
# 2) 解压到工作区
.\PortableGit.7z.exe -y -o"..\tools\PortableGit"
# 3) 加进用户 PATH
```

普通安装包 `Git-2.56.1-64-bit.exe` 静默安装（`/VERYSILENT`）在本机返回 **exit 1**——它要管理员权限，没提权就是静默失败。PortableGit 没这个门槛。

### 第二个坑：`C:\Users\zhao` 根部不可写

```
git : error: could not lock config file C:/Users/zhao/.gitconfig: Permission denied
```

PowerShell 能往 `C:\Users\zhao` 写文件，但 **git 建不了 `.gitconfig` 的锁文件**，所以 `git config --global` 全线失败（连 `--list` 都报文件不存在）。把全局配置改指到工作区后恢复正常：

```powershell
[Environment]::SetEnvironmentVariable('GIT_CONFIG_GLOBAL',
  "C:\Users\zhao\Documents\deepseek-harness\default-workspace\tools\gitconfig\global.gitconfig", 'User')
```

`gh.ps1` 已内置这条兜底：检测不到 `GIT_CONFIG_GLOBAL` 就自动指过去，不用每次手配。
验证：`git config --global --list` 有输出、能 `--set` 就是好的。

## 四、验证

```powershell
cd C:\Users\zhao\Documents\deepseek-harness\default-workspace\github-fix
powershell -ExecutionPolicy Bypass -File .\verify.ps1        # 域名解析 + TCP + HTTPS + 镜像
powershell -ExecutionPolicy Bypass -File .\check-proxy.ps1   # 代理四层覆盖检查（装了代理再跑）
```

实测通过的端到端链路（2026-12-02 23:0x）：

| 动作 | 结果 |
|---|---|
| `gh.ps1 clone httpie/cli` | 直连成功，**2847ms / 3.4MB ≈ 1.2 MB/s** |
| `gh.ps1 raw octocat/Hello-World/master/README` | 镜像成功，返回 `Hello World!` |
| `git ls-remote https://github.com/octocat/Hello-World` | 成功（走 insteadOf，53s，慢） |

## 五、文件清单

| 文件 | 作用 | 需要管理员 |
|---|---|---|
| `gh.ps1` | **主入口**：直连优先 + 失败落镜像；raw/clone/dl/curl/setup-git | 否 |
| `verify.ps1` | 复测全部域名 + 镜像 + 工具链 | 否 |
| `check-proxy.ps1` | 判断代理是否真接管了全链路（TUN/DNS/出口 IP） | 否 |
| `apply-hosts.ps1` | 写入/移除 GitHub 解析块，自动备份 hosts | 是（自提升） |
| `set-doh.ps1` | 开/关 Windows 11 原生 DoH，改/还原网卡 DNS | 是（自提升） |

所有脚本都是 **UTF-8 with BOM** 存盘 —— 无 BOM 会被 Windows PowerShell 5.1 按 GBK 解码，中文注释里的引号会把脚本解析炸掉（本次已踩，写进 `LESSONS.md` L-032）。**用 `edit` 工具改过这些 `.ps1` 之后必须补回 BOM**，否则中文变乱码、整份脚本语法报错。