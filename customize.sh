#!/system/bin/sh
# ============================================================
#  X300s 充电管家 —— KernelSU 安装脚本（仅打印提示与设权限）
# ============================================================
ui_print "- X300s 充电管家 v2.0.0（仅适用 vivo X300s / V2548A）"
ui_print "- 运行时自动探测 sysfs 节点；只写 /data/adb 与探测到的节点"
ui_print "- 不碰任何分区，不做温度伪装，不停系统温控"
ui_print ""
ui_print "- 两种主模式（模块页自带 WebUI 可一键切换）："
ui_print "    5 无散热器：40W，原厂温度墙 38/40/42℃ 阶梯 + 45℃ 硬停"
ui_print "    7 散热器满血：90W（26A 封顶），阶梯 41/43/44℃ + 45℃ 硬停"
ui_print ""
ui_print "- v2.0.0：WebUI 桥接自动探测（KernelSU/WebUI X/MMRL/APatch 等）+ 看门狗自愈"
ui_print "- 进阶策略：可选插线软启动、SOC 尾段阶梯、预测温控、充电 IC 温度护栏、60s 心跳日志"
ui_print "- 若装了旧版 iQOO 充电模块，请先停用/卸载，避免两个守护抢节点"
ui_print "- 安装后重启(建议 soft-reboot)自动启动，或立即执行："
ui_print "    su -c 'sh /data/adb/modules/x300s_charge/ctl.sh start'"
ui_print "- 命令行："
ui_print "    su -c 'sh /data/adb/modules/x300s_charge/ctl.sh status'"
ui_print "    su -c 'sh /data/adb/modules/x300s_charge/ctl.sh nodes'"
ui_print "- 回退：ctl.sh mode 4（原厂不干预），或卸载本模块（自动还原节点）"

for _f in core.sh daemon.sh ctl.sh service.sh uninstall.sh watch.sh; do
    [ -f "$MODPATH/$_f" ] && set_perm "$MODPATH/$_f" 0 0 0755
done
[ -f "$MODPATH/module.prop" ] && set_perm "$MODPATH/module.prop" 0 0 0644
[ -f "$MODPATH/webroot/index.html" ] && set_perm "$MODPATH/webroot/index.html" 0 0 0644
