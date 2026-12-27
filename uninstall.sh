#!/system/bin/sh
# ============================================================
#  X300s 充电管家 —— 卸载脚本
#  卸载前停守护/看门狗并把模块改过的节点全部还原
# ============================================================
case "$0" in
    */*) MODDIR=$(cd "${0%/*}" 2>/dev/null && pwd) ;;
    *)   MODDIR=$(pwd) ;;
esac
[ -f "$MODDIR/core.sh" ] || MODDIR=/data/adb/modules/x300s_charge
if [ -f "$MODDIR/core.sh" ]; then
    . "$MODDIR/core.sh"
    for _uf in "$MBASE/x300s_charge.watch.pid" "$PIDF"; do
        [ -f "$_uf" ] || continue
        _u_p=$(cat "$_uf" 2>/dev/null)
        if isint "$_u_p" && kill -0 "$_u_p" 2>/dev/null; then
            kill "$_u_p" 2>/dev/null
            sleep 1
        fi
    done
    restore_prev
    rm -f "$PIDF" "$NODEF" "$SNAP" "$STATE" "$HIST" "$MBASE/x300s_charge.watch.pid" "$MBASE/x300s_charge.stopped" 2>/dev/null
fi
exit 0
