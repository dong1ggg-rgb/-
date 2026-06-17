# 汇众 NAS 自动挂载脚本（内网优先，否则 Tailscale）
# 由 setup-nas.ps1 自动放到 %USERPROFILE% 并注册为登录任务；
# 也可单独手动运行来重新挂载 Z: 盘。

$share = "汇众 AI 协作区"
$drive = "Z:"
$LAN_ADDR = "192.168.31.7"
$TS_ADDR  = "100.69.122.94"

$lan = Test-NetConnection $LAN_ADDR -Port 445 -InformationLevel Quiet -WarningAction SilentlyContinue
$nhost = if ($lan) { $LAN_ADDR } else { $TS_ADDR }

cmd /c "net use $drive /delete /y" 2>$null
cmd /c "net use $drive \\$nhost\$share /persistent:yes"
