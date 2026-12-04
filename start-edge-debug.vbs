' 登录时自动启动调试版 Edge（含守护），供 Playwright MCP 通过 CDP 接管。
' -Watch 让脚本常驻：每 30 秒检查一次端口，Edge 挂了自动补起来。
' 放 Startup 文件夹，0 = 不显示窗口。
Dim sh
Set sh = CreateObject("WScript.Shell")
sh.Run "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File ""C:\Users\zhao\Documents\deepseek-harness\default-workspace\github-fix\start-edge-debug.ps1"" -Headless -Watch", 0, False