#!/system/bin/sh
# ============================================================
#  X300s 充电管家 —— 开机启动（KernelSU late_start service）
#  只启动守护，不做任何分区操作
# ============================================================
case "$0" in
    */*) MODDIR=$(cd "${0%/*}" 2>/dev/null && pwd) ;;
    *)   MODDIR=$(pwd) ;;
esac
[ -f "$MODDIR/core.sh" ] || MODDIR=/data/adb/modules/x300s_charge

# 等 sysfs 就绪（最多 20 秒）
_i=0
while [ ! -r /sys/class/power_supply/battery/capacity ] && \
      [ ! -r /sys/class/power_supply/bms/capacity ] && \
      [ ! -r /sys/class/power_supply/batt/capacity ] && [ "$_i" -lt 20 ]; do
    sleep 1
    _i=$(( _i + 1 ))
done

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
