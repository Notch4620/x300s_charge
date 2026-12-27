#!/system/bin/sh
# ============================================================
#  X300s 充电管家 —— 卸载脚本
#  卸载前停守护并把模块改过的节点全部还原
# ============================================================
case "$0" in
    */*) MODDIR=$(cd "${0%/*}" 2>/dev/null && pwd) ;;
    *)   MODDIR=$(pwd) ;;
esac
[ -f "$MODDIR/core.sh" ] || MODDIR=/data/adb/modules/x300s_charge
if [ -f "$MODDIR/core.sh" ]; then
    . "$MODDIR/core.sh"
    PIDF_TMP=$(cat "$PIDF" 2>/dev/null)
    if isint "$PIDF_TMP" && kill -0 "$PIDF_TMP" 2>/dev/null; then
        kill "$PIDF_TMP" 2>/dev/null
        sleep 1
    fi
    restore_prev
    rm -f "$PIDF" "$NODEF" "$SNAP" "$STATE" "$HIST" 2>/dev/null
fi
exit 0
