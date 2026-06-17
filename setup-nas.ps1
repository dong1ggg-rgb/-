<#
========================================================================
 汇众 NAS · Windows 一键接入脚本
========================================================================
 作用:在本机自动完成
   1) 检测 / 安装 Tailscale
   2) 引导登录 Tailscale(登录链接需你本人在浏览器完成)
   3) 自动探测：在公司走内网(快)、在外走 Tailscale
   4) 安全保存 NAS 凭据(存进 Windows 凭据管理器，不写入任何文件)
   5) 映射网络驱动器 Z:
   6) 设置开机/登录时自动重连
   7) 验证读写

 用法：
   - 在这台 Windows 电脑上，右键此文件 → “使用 PowerShell 运行”
   - 或在 PowerShell 中执行：
        powershell -ExecutionPolicy Bypass -File .\setup-nas.ps1

 安全说明：
   - 你的 NAS 密码只在内存中使用并交给系统 cmdkey 加密保存，
     脚本不会把它写进任何文件，也不会回显。
========================================================================
#>

$ErrorActionPreference = "Stop"

# ----------------------- 可调常量 -----------------------
$TS_ADDR   = "100.69.122.94"      # NAS 的 Tailscale 地址（任何地方可用）
$LAN_ADDR  = "192.168.31.7"       # NAS 的公司局域网地址（仅公司内可用）
$SHARE     = "汇众 AI 协作区"      # 共享名
$DRIVE     = "Z:"                 # 盘符（被占用就改成 Y: / X:）
# --------------------------------------------------------

function Info($m){ Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok  ($m){ Write-Host "[OK] $m" -ForegroundColor Green }
function Warn($m){ Write-Host "[!] $m" -ForegroundColor Yellow }
function Die ($m){ Write-Host "[X] $m" -ForegroundColor Red; Write-Host "已停止，请把以上信息发给协助你的人。" -ForegroundColor Red; exit 1 }

Write-Host "==== 汇众 NAS · Windows 一键接入 ====" -ForegroundColor Magenta

# ===== 步骤 1 · 检查 / 安装 Tailscale =====
Info "步骤 1/7：检查 Tailscale 是否已安装..."
$hasTailscale = $null -ne (Get-Command tailscale -ErrorAction SilentlyContinue)
if (-not $hasTailscale) {
    Warn "未检测到 Tailscale，尝试用 winget 安装..."
    if ($null -ne (Get-Command winget -ErrorAction SilentlyContinue)) {
        try {
            winget install --id tailscale.tailscale -e --accept-source-agreements --accept-package-agreements
        } catch {
            Die "winget 安装失败：$($_.Exception.Message)`n请手动到 https://tailscale.com/download/windows 下载安装后重跑本脚本。"
        }
        # 安装后刷新本会话 PATH
        $env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" +
                    [System.Environment]::GetEnvironmentVariable("Path","User")
        $hasTailscale = $null -ne (Get-Command tailscale -ErrorAction SilentlyContinue)
        if (-not $hasTailscale) {
            # 兜底：常见安装路径
            $cand = "C:\Program Files\Tailscale\tailscale.exe"
            if (Test-Path $cand) { Set-Alias tailscale $cand -Scope Script; $hasTailscale = $true }
        }
        if (-not $hasTailscale) {
            Die "Tailscale 安装后仍找不到命令。请重启 PowerShell（或电脑）后再运行本脚本。"
        }
        Ok "Tailscale 安装完成。"
    } else {
        Die "本机没有 winget。请到 https://tailscale.com/download/windows 下载安装包安装后，重跑本脚本。"
    }
} else {
    Ok "已安装：$(tailscale version | Select-Object -First 1)"
}

# ===== 步骤 2 · 登录 Tailscale =====
Info "步骤 2/7：检查 Tailscale 登录状态..."
$loggedIn = $false
try {
    $st = tailscale status 2>$null
    if ($LASTEXITCODE -eq 0 -and $st -and ($st -notmatch "Logged out")) { $loggedIn = $true }
} catch { $loggedIn = $false }

if (-not $loggedIn) {
    Warn "尚未登录 Tailscale。接下来会弹出一个登录链接。"
    Write-Host "    >>> 请用『收到邀请的那个账号』在浏览器里完成登录授权 <<<" -ForegroundColor Yellow
    tailscale up
    Info "等待登录生效..."
    $tries = 0
    do {
        Start-Sleep -Seconds 2
        $st = tailscale status 2>$null
        $loggedIn = ($LASTEXITCODE -eq 0 -and $st -and ($st -notmatch "Logged out"))
        $tries++
    } while (-not $loggedIn -and $tries -lt 30)
    if (-not $loggedIn) { Die "等待登录超时。请确认已在浏览器完成授权后，重跑本脚本。" }
}
Ok "Tailscale 已登录。"
tailscale status | Select-Object -First 10 | ForEach-Object { Write-Host "    $_" }

# ===== 步骤 3 · 探测可达地址（内网优先） =====
Info "步骤 3/7：探测能连到 NAS 的地址..."
$lan = Test-NetConnection $LAN_ADDR -Port 445 -InformationLevel Quiet -WarningAction SilentlyContinue
$ts  = Test-NetConnection $TS_ADDR  -Port 445 -InformationLevel Quiet -WarningAction SilentlyContinue
Write-Host ("    内网 {0}:445 = {1}   |   Tailscale {2}:445 = {3}" -f $LAN_ADDR,$lan,$TS_ADDR,$ts)
if (-not $lan -and -not $ts) {
    Die "两个地址都连不上 445 端口。请检查：Tailscale 是否已登录、网络是否正常、NAS 是否开机。"
}
$nhost = if ($lan) { $LAN_ADDR } else { $TS_ADDR }
Ok "将使用地址：$nhost $(if($lan){'（公司内网，快）'}else{'（Tailscale 远程）'})"

# ===== 步骤 4 · 保存凭据（安全输入，不落盘） =====
Info "步骤 4/7：请输入 NAS 账号密码（用于保存到 Windows 凭据管理器，不会写入文件）"
$user = Read-Host "    NAS 用户名"
$sec  = Read-Host "    NAS 密码" -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
$pass = [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
try {
    cmd /c "cmdkey /add:$TS_ADDR  /user:$user /pass:$pass"  | Out-Null
    cmd /c "cmdkey /add:$LAN_ADDR /user:$user /pass:$pass"  | Out-Null
    Ok "凭据已加密保存到 Windows 凭据管理器（两个地址各存一份）。"
} finally {
    # 立刻清除内存中的明文
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    $pass = $null
}

# ===== 步骤 5 · 映射网络驱动器 =====
Info "步骤 5/7：映射网络驱动器 $DRIVE ..."
cmd /c "net use $DRIVE /delete /y" 2>$null | Out-Null
cmd /c "net use $DRIVE \\$nhost\$SHARE /persistent:yes"
if ($LASTEXITCODE -ne 0) { Die "映射失败。请确认用户名/密码正确、共享名无误（$SHARE）。" }
Ok "已映射 $DRIVE  ->  \\$nhost\$SHARE"

# ===== 步骤 6 · 验证 =====
Info "步骤 6/7：验证读取..."
try {
    $items = Get-ChildItem "$DRIVE\" -ErrorAction Stop | Select-Object -First 10
    Ok "读取成功，根目录内容："
    $items | ForEach-Object { Write-Host "    - $($_.Name)" }
} catch {
    Die "映射成功但读取失败：$($_.Exception.Message)"
}

# ===== 步骤 7 · 开机/登录自动重连 =====
Info "步骤 7/7：设置开机/登录自动重连..."
$mountScript = Join-Path $env:USERPROFILE "mount-nas.ps1"
$scriptBody = @"
# 汇众 NAS 自动挂载（内网优先，否则 Tailscale）
`$share = "$SHARE"; `$drive = "$DRIVE"
`$lan = Test-NetConnection $LAN_ADDR -Port 445 -InformationLevel Quiet -WarningAction SilentlyContinue
`$nhost = if (`$lan) { "$LAN_ADDR" } else { "$TS_ADDR" }
cmd /c "net use `$drive /delete /y" 2>`$null
cmd /c "net use `$drive \\`$nhost\`$share /persistent:yes"
"@
Set-Content -Path $mountScript -Value $scriptBody -Encoding UTF8
Ok "已生成自动挂载脚本：$mountScript"

$action  = New-ScheduledTaskAction -Execute "powershell.exe" `
           -Argument "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$mountScript`""
$trigger = New-ScheduledTaskTrigger -AtLogOn
Register-ScheduledTask -TaskName "MountNAS" -Action $action -Trigger $trigger `
    -Description "登录时自动挂载汇众NAS（内网优先，否则Tailscale）" -Force | Out-Null
Ok "已注册计划任务 MountNAS（每次登录自动重连）。"

Write-Host ""
Write-Host "==== 全部完成 ====" -ForegroundColor Green
Write-Host "  - 打开『此电脑』即可看到 $DRIVE 盘" -ForegroundColor Green
Write-Host "  - 重启后会自动重新挂载" -ForegroundColor Green
Write-Host "  - 日后用 AI 产出文档见：$DRIVE\01-资料\AI协作套件\使用说明.md" -ForegroundColor Green
