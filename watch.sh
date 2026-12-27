#!/system/bin/sh
# ============================================================
#  X300s 充电管家 —— 看门狗（参考 ChargeBoost watchdog）
#  每 20 秒确认一次守护进程还在；不在就重新拉起。
#  用户在 WebUI/ctl 里手动「停止并还原」会写 stopped 标记，看门狗随之退出。
# ============================================================
case "$0" in
    */*) MODDIR=$(cd "${0%/*}" 2>/dev/null && pwd) ;;
    *)   MODDIR=$(pwd) ;;
esac
[ -f "$MODDIR/core.sh" ] || MODDIR=/data/adb/modules/x300s_charge
. "$MODDIR/core.sh"

STOPF="$MBASE/x300s_charge.stopped"
WD_PIDF="$MBASE/x300s_charge.watch.pid"
WS=${X3_WD_SLEEP:-20}
isint "$WS" || WS=20

# 防重复启动
if [ -f "$WD_PIDF" ]; then
    _w_p=$(cat "$WD_PIDF" 2>/dev/null)
    if isint "$_w_p" && [ "$_w_p" != "$$" ] && kill -0 "$_w_p" 2>/dev/null; then
        exit 0
    fi
fi
echo $$ > "$WD_PIDF" 2>/dev/null

while :; do
    [ -f "$STOPF" ] && break
    [ -f "$MODDIR/disable" ] && break
    [ -f "$MODDIR/remove" ] && break
    if ! daemon_alive; then
        sh "$MODDIR/ctl.sh" start >/dev/null 2>&1
    fi
    sleep "$WS"
done
rm -f "$WD_PIDF" 2>/dev/null
exit 0
