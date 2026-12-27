#!/system/bin/sh
# ============================================================
#  X300s 充电管家 —— 开机启动（KernelSU late_start service）
#  只启动看门狗 + 守护，不做任何分区操作
# ============================================================
case "$0" in
    */*) MODDIR=$(cd "${0%/*}" 2>/dev/null && pwd) ;;
    *)   MODDIR=$(pwd) ;;
esac
[ -f "$MODDIR/core.sh" ] || MODDIR=/data/adb/modules/x300s_charge
MBASE="${X3_BASE:-/data/adb}"

# 等 sysfs 就绪（最多 20 秒）
_i=0
while [ ! -r /sys/class/power_supply/battery/capacity ] && \
      [ ! -r /sys/class/power_supply/bms/capacity ] && \
      [ ! -r /sys/class/power_supply/batt/capacity ] && [ "$_i" -lt 20 ]; do
    sleep 1
    _i=$(( _i + 1 ))
done

# 开机自启意味着用户希望守护运行：清掉上次手动停止的标记
rm -f "$MBASE/x300s_charge.stopped" 2>/dev/null

# 先拉起看门狗（脱离当前会话，避免占用开机服务等待）
sh "$MODDIR/ctl.sh" watch >/dev/null 2>&1

sh "$MODDIR/ctl.sh" start >/dev/null 2>&1

# 把启动结果记一行日志，方便排查
if [ -f "$MODDIR/core.sh" ]; then
    . "$MODDIR/core.sh"
    if daemon_alive; then
        log "service.sh：开机自启成功 (pid $(cat "$PIDF" 2>/dev/null))"
    else
        log "service.sh：开机自启未成功（看上面日志）"
    fi
fi
exit 0
