#!/system/bin/sh
# ============================================================
#  X300s 充电管家 —— 守护进程（每 3 秒一拍）
#  流程：读配置/读数 → 判断插电/温度/上限 → 写限流或停充 → 写状态快照
#  任何异常：还原节点，交回原厂
# ============================================================
case "$0" in
    */*) MODDIR=$(cd "${0%/*}" 2>/dev/null && pwd) ;;
    *)   MODDIR=$(pwd) ;;
esac
[ -f "$MODDIR/core.sh" ] || MODDIR=/data/adb/modules/x300s_charge
. "$MODDIR/core.sh"

ensure_conf
log "daemon.sh 启动 (pid $$，MODDIR=$MODDIR)"

# 与旧版 iQOO 充电模块互斥，避免两个守护抢同一批节点
if old_gt_running; then
    _og_pid=$(cat "$OLD_PIDF" 2>/dev/null)
    _og_cmd=$(tr '\0' ' ' < "/proc/$_og_pid/cmdline" 2>/dev/null)
    log "检测到旧版 iQOO 充电模块守护仍在运行(pid ${_og_pid:-?} cmd=${_og_cmd:-?})，本模块退出；请先停用/卸载旧模块"
    exit 1
fi
if daemon_alive && [ "$(cat "$PIDF" 2>/dev/null)" != "$$" ]; then
    exit 0
fi
echo $$ > "$PIDF" 2>/dev/null

# 启动自愈：把上一次（被强杀/软重启）可能残留的改动还原，再重新探测
restore_prev
if ! detect_nodes; then
    log "找不到电池节点（$SYS/class/power_supply），本模块退出"
    rm -f "$PIDF" 2>/dev/null
    exit 1
fi
save_nodes
log "启动：电池=$N_BAT 限流=$N_LIM_KIND($N_LIM_UNIT):$N_LIM_PATH 停充=$N_STOP_KIND:$N_STOP_PATH 温度=$N_TEMP_SRC"

ST_DIRECT=0; ST_HARD=0; ST_BY=""; APPLIED=""
S_MSG=""; S_SOC=""; S_TEMP=""; S_IC_TEMP=""; S_VM=""; S_UON=""; S_PWR=0; S_PCT=0; S_TIER=0; S_TGT=0
S_TAIL=0; S_PRED=0; S_SOFT=0; S_IC_OK=0
PLUG_T0=""; TEMP_PREV=""; _HB_T=$(date +%s)
# 充电记录（单位 0.1W）：本次会话的实时/峰值/均值
H_ACTIVE=0; H_N=0; H_SUM10=0; H_PEAK10=0; H_AVG10=0
S_NOW10=0; S_PEAK10=0; S_AVG10=0
_CLEANED=0

# 续接上次充电会话（守护重启/WebUI 重开时不丢峰值和均值）
hist_resume() {
    H_ACTIVE=0; H_N=0; H_SUM10=0; H_PEAK10=0; H_AVG10=0
    S_NOW10=0; S_PEAK10=0; S_AVG10=0
    [ -s "$HIST" ] || return 0
    _hr_last=$(tail -n 1 "$HIST" 2>/dev/null)
    [ -n "$_hr_last" ] || return 0
    IFS='|' read -r _hr_ep _hr_p _hr_pk _hr_av _hr_tp _hr_soc _hr_sum _hr_n <<EOF
$_hr_last
EOF
    isint "$_hr_ep" || return 0
    isint "$_hr_sum" || return 0
    isint "$_hr_n" || return 0
    isint "$_hr_pk" || _hr_pk=0
    [ "$_hr_n" -gt 0 ] || return 0
    _hr_now=$(date +%s)
    _hr_gap=$(( _hr_now - _hr_ep ))
    # 距最后一条 120 秒以内视为同一段充电，否则下次插电另起新会话
    if [ "$_hr_gap" -ge -60 ] && [ "$_hr_gap" -le 120 ]; then
        H_ACTIVE=1; H_N=$_hr_n; H_SUM10=$_hr_sum; H_PEAK10=$_hr_pk
        H_AVG10=$(( H_SUM10 / H_N ))
        S_PEAK10=$H_PEAK10; S_AVG10=$H_AVG10
        log "续接充电记录：已有 $_hr_n 个样本，峰值 $(( H_PEAK10 / 10 )).$(( H_PEAK10 % 10 ))W"
    fi
    return 0
}

# 每拍结束时调用：记录实时功率=实发电流(mA)*电池电压(mV)/1e5 -> 0.1W
record_sample() {
    # 未插电 / 原厂档 / 读数无效：结束当前会话（文件保留供查看，下次插电清零）
    if [ "$S_UON" != "1" ] || [ "$M_MODE" = "4" ] || [ -z "$S_SOC" ] || [ -z "$S_TEMP" ]; then
        if [ "$H_ACTIVE" = "1" ]; then
            H_ACTIVE=0
            log "充电记录结束：样本 $H_N 个，峰值 $(( H_PEAK10 / 10 )).$(( H_PEAK10 % 10 ))W，均值 $(( H_AVG10 / 10 )).$(( H_AVG10 % 10 ))W"
        fi
        S_NOW10=0
        return 0
    fi
    if [ "$H_ACTIVE" != "1" ]; then
        H_ACTIVE=1; H_N=0; H_SUM10=0; H_PEAK10=0; H_AVG10=0
        : > "$HIST" 2>/dev/null
        chmod 600 "$HIST" 2>/dev/null
    fi
    if [ "$ST_DIRECT" = "1" ] && [ "$ST_HARD" = "1" ]; then
        _rs_p10=0
    else
        _rs_ma=${APPLIED:-0}; isint "$_rs_ma" || _rs_ma=0
        _rs_vm=${S_VM:-4200}; isint "$_rs_vm" || _rs_vm=4200
        _rs_p10=$(( _rs_ma * _rs_vm / 100000 ))
    fi
    S_NOW10=$_rs_p10
    H_N=$(( H_N + 1 ))
    H_SUM10=$(( H_SUM10 + _rs_p10 ))
    [ "$_rs_p10" -gt "$H_PEAK10" ] && H_PEAK10=$_rs_p10
    H_AVG10=$(( H_SUM10 / H_N ))
    S_PEAK10=$H_PEAK10; S_AVG10=$H_AVG10
    printf '%s|%s|%s|%s|%s|%s|%s|%s\n' "$(date +%s)" "$_rs_p10" "$H_PEAK10" "$H_AVG10" "$S_TEMP" "$S_SOC" "$H_SUM10" "$H_N" >> "$HIST" 2>/dev/null
    _rs_l=$(wc -l < "$HIST" 2>/dev/null)
    if [ "${_rs_l:-0}" -gt 2400 ]; then
        tail -n 2000 "$HIST" > "$HIST.tmp" 2>/dev/null && mv -f "$HIST.tmp" "$HIST" 2>/dev/null
    fi
    return 0
}

cleanup() {
    [ "$_CLEANED" = "1" ] && return 0
    _CLEANED=1
    trap - TERM INT HUP EXIT
    if [ "${X3_NO_CLEANUP:-0}" = "1" ]; then
        rm -f "$PIDF" 2>/dev/null
        return 0
    fi
    release_control
    rm -f "$PIDF" 2>/dev/null
    log "守护退出，已还原节点"
}

snap_write() {
    _sw_tmp="$SNAP.tmp.$$"
    {
        printf 'TIME=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
        printf 'PLUGGED=%s\n' "${S_UON:-}"
        printf 'MODE=%s\n' "${M_MODE:-}"
        printf 'SOC=%s\n' "${S_SOC:-}"
        printf 'TEMP=%s\n' "${S_TEMP:-}"
        printf 'IC_TEMP=%s\n' "${S_IC_TEMP:-}"
        printf 'IC_SRC=%s\n' "${N_IC_SRC:-}"
        printf 'IC_GUARD=%s\n' "${M_IC_GUARD:-0}"
        printf 'IC_HARD=%s\n' "${M_IC_HARD:-0}"
        printf 'SOFT_START=%s\n' "${M_SOFT:-0}"
        printf 'TAIL_STEP=%s\n' "${M_TAIL:-0}"
        printf 'PRED_T=%s\n' "${M_PRED:-0}"
        printf 'TAIL_PCT=%s\n' "${S_TAIL:-0}"
        printf 'PRED_FLAG=%s\n' "${S_PRED:-0}"
        printf 'SOFT_FLAG=%s\n' "${S_SOFT:-0}"
        printf 'VM_MV=%s\n' "${S_VM:-}"
        printf 'POWER_W=%s\n' "${S_PWR:-0}"
        printf 'NOW_W10=%s\n' "${S_NOW10:-0}"
        printf 'PEAK_W10=%s\n' "${S_PEAK10:-0}"
        printf 'AVG_W10=%s\n' "${S_AVG10:-0}"
        printf 'PCT=%s\n' "${S_PCT:-0}"
        printf 'TIER=%s\n' "${S_TIER:-0}"
        printf 'TARGET_MA=%s\n' "${S_TGT:-0}"
        printf 'APPLIED_MA=%s\n' "${APPLIED:-0}"
        printf 'DIRECT=%s\n' "${ST_DIRECT:-0}"
        printf 'STOP_BY=%s\n' "${ST_BY:-}"
        printf 'MSG=%s\n' "${S_MSG:-}"
        printf 'LIMIT=%s\n' "${M_LIMIT:-0}"
        printf 'HARD=%s\n' "${M_HARD:-0}"
        printf 'RESUME=%s\n' "${M_RESUME:-0}"
        printf 'T1=%s\n' "${M_T1:-0}"
        printf 'T2=%s\n' "${M_T2:-0}"
        printf 'T3=%s\n' "${M_T3:-0}"
        printf 'MAX_MA=%s\n' "${M_MAX:-0}"
        printf 'LIM_KIND=%s\n' "$N_LIM_KIND"
        printf 'LIM_NODE=%s\n' "$N_LIM_PATH"
        printf 'LIM_UNIT=%s\n' "$N_LIM_UNIT"
        printf 'STOP_KIND=%s\n' "$N_STOP_KIND"
        printf 'STOP_NODE=%s\n' "$N_STOP_PATH"
        printf 'TEMP_SRC=%s\n' "$N_TEMP_SRC"
        printf 'PID=%s\n' "$$"
    } > "$_sw_tmp" 2>/dev/null && mv -f "$_sw_tmp" "$SNAP" 2>/dev/null
}

do_stop() {
    _ds_soc=$1
    _ds_by=$2
    if [ "$ST_DIRECT" = "1" ]; then
        ST_BY=$_ds_by
        return 0
    fi
    if stop_on "$_ds_soc"; then
        ST_DIRECT=1; ST_HARD=1; ST_BY=$_ds_by
        log "进入停充[$_ds_by]：SOC=${_ds_soc}% 通道=$N_STOP_KIND"
    elif limit_apply 500; then
        ST_DIRECT=1; ST_HARD=0; ST_BY=$_ds_by
        log "进入停充[$_ds_by]：无停充通道，已压流到 500mA（软停）"
    else
        log "停充[$_ds_by]失败：无停充/限流通道，交回原厂"
        release_control
    fi
}

ensure_stop_alive() {
    [ "$ST_DIRECT" = "1" ] || return 0
    if [ "$ST_HARD" = "1" ]; then
        _es_ok=0
        case "$N_STOP_KIND" in
            keep)
                # 温度/IC 停充时把保持电量跟着当前 SOC 走，避免电量略降时被补电脉冲
                if [ "$ST_BY" != "soc" ] && [ "$(rd "$N_STOP_PATH/force_val")" != "$S_SOC" ]; then
                    echo "$S_SOC" > "$N_STOP_PATH/force_val" 2>/dev/null
                fi
                [ "$(rd "$N_STOP_PATH/force_active")" = "1" ] && _es_ok=1 ;;
            chargen) [ "$(rd "$N_STOP_PATH")" = "0" ] && _es_ok=1 ;;
        esac
        if [ "$_es_ok" != "1" ]; then
            if stop_on "$S_SOC"; then
                log "停充被外部清掉，已重新接管"
            else
                log "停充重写失败，交回原厂"
                release_control
            fi
        fi
    else
        if ! limit_apply 500; then
            log "软停写失败，交回原厂"
            release_control
        fi
    fi
    return 0
}

tick() {
    ensure_conf
    load_conf
    S_MSG=""; S_TGT=0; S_PCT=0; S_TIER=0; S_PWR=0
    S_TAIL=0; S_PRED=0; S_SOFT=0
    S_SOC=$(read_soc)
    S_TEMP=$(read_temp)
    S_IC_TEMP=$(read_ic_temp)
    S_VM=$(read_vm)
    S_UON=$(read_uon)

    # 原厂档：完全放手
    if [ "$M_MODE" = "4" ]; then
        release_control
        TEMP_PREV=""; PLUG_T0=""
        S_MSG="原厂档：不干预"
        snap_write
        return 0
    fi

    # 未插电：放手
    if [ "$S_UON" != "1" ]; then
        release_control
        PLUG_T0=""; TEMP_PREV=""
        S_MSG="未插电"
        snap_write
        return 0
    fi
    [ -n "$PLUG_T0" ] || PLUG_T0=$(date +%s)

    # 读数无效：不赌，交回原厂
    if [ -z "$S_SOC" ] || [ -z "$S_TEMP" ]; then
        release_control
        S_MSG="读数无效，交回原厂"
        err_log "读数无效(SOC=${S_SOC:-空} 温度=${S_TEMP:-空})，已交回原厂"
        snap_write
        return 0
    fi

    # 单次充电上限
    if [ "$M_LIMIT" != "0" ] && [ "$S_SOC" -ge "$M_LIMIT" ]; then
        do_stop "$S_SOC" soc
        S_MSG="已达充电上限 ${M_LIMIT}%"
        snap_write
        return 0
    fi

    # IC 温度读数（有节点且护栏开启才参与）
    S_IC_OK=0
    if [ "$M_IC_GUARD" = "1" ] && [ -n "$S_IC_TEMP" ]; then S_IC_OK=1; fi

    # 停充保持中：满足恢复条件才放开
    if [ "$ST_DIRECT" = "1" ]; then
        if [ "$ST_BY" = "temp" ]; then
            if [ "$S_TEMP" -le "$M_RESUME" ]; then
                if [ "$S_IC_OK" = "1" ] && [ "$S_IC_TEMP" -ge "$M_IC_HARD" ]; then
                    ST_BY=ic
                    log "电池温度已回落，但 IC 温度 ${S_IC_TEMP} 仍 ≥ ${M_IC_HARD}，继续停充"
                else
                    release_control
                    S_MSG="温度回落到 ${S_TEMP}，恢复充电"
                    log "温度回落到 ${S_TEMP}，恢复充电"
                    snap_write
                    return 0
                fi
            fi
        elif [ "$ST_BY" = "ic" ]; then
            if { [ "$S_IC_OK" != "1" ] || [ "$S_IC_TEMP" -le "$M_IC_RESUME" ]; } && [ "$S_TEMP" -le "$M_HARD" ]; then
                release_control
                S_MSG="IC 温度回落到 ${S_IC_TEMP:-?}，恢复充电"
                log "IC 温度回落到 ${S_IC_TEMP:-?}，恢复充电"
                snap_write
                return 0
            fi
        elif [ "$ST_BY" = "soc" ]; then
            if [ "$M_LIMIT" = "0" ] || [ "$S_SOC" -lt "$M_LIMIT" ]; then
                release_control
                S_MSG="电量低于上限/上限已关，恢复充电"
                log "电量 ${S_SOC}% 已低于上限或上限关闭，恢复充电"
                snap_write
                return 0
            fi
        fi
        ensure_stop_alive
        S_MSG="停充中[$ST_BY]"
        snap_write
        return 0
    fi

    # 硬停温度（电池）
    if [ "$S_TEMP" -ge "$M_HARD" ]; then
        log "温度 ${S_TEMP} ≥ 硬停 ${M_HARD}，停充降温"
        do_stop "$S_SOC" temp
        S_MSG="温度过高，停充降温"
        TEMP_PREV=$S_TEMP
        snap_write
        return 0
    fi
    # 硬停温度（充电 IC/主板，探测到节点才启用）
    if [ "$S_IC_OK" = "1" ] && [ "$S_IC_TEMP" -ge "$M_IC_HARD" ]; then
        log "IC 温度 ${S_IC_TEMP} ≥ 硬停 ${M_IC_HARD}，停充降温"
        do_stop "$S_SOC" ic
        S_MSG="IC 温度过高，停充降温"
        TEMP_PREV=$S_TEMP
        snap_write
        return 0
    fi

    # 温度阶梯降流（含可选的预测式温控：按最近温升提前一拍降档，只降不升）
    if [ "$S_TEMP" -ge "$M_T3" ]; then
        _tk_actpct=45; S_PCT=45; S_TIER=3
    elif [ "$S_TEMP" -ge "$M_T2" ]; then
        _tk_actpct=65; S_PCT=65; S_TIER=2
    elif [ "$S_TEMP" -ge "$M_T1" ]; then
        _tk_actpct=85; S_PCT=85; S_TIER=1
    else
        _tk_actpct=100; S_PCT=100; S_TIER=0
    fi
    if [ "$M_PRED" = "1" ] && [ -n "$TEMP_PREV" ] && [ "$S_TEMP" -gt "$TEMP_PREV" ] && [ "$S_PCT" -gt 45 ]; then
        _tk_slope=$(( S_TEMP - TEMP_PREV ))
        [ "$_tk_slope" -gt 15 ] && _tk_slope=15
        _tk_proj=$(( S_TEMP + _tk_slope ))
        if [ "$_tk_proj" -ge "$M_T3" ]; then
            S_PCT=45; S_TIER=3
        elif [ "$_tk_proj" -ge "$M_T2" ] && [ "$_tk_actpct" -gt 65 ]; then
            S_PCT=65; S_TIER=2
        elif [ "$_tk_proj" -ge "$M_T1" ] && [ "$_tk_actpct" -gt 85 ]; then
            S_PCT=85; S_TIER=1
        fi
        if [ "$S_PCT" -lt "$_tk_actpct" ]; then S_PRED=1; fi
    fi

    # SOC 尾段阶梯（无散热器/自定义档；满血档保持满功率直到充电上限）
    case "$M_MODE" in 5|6)
        if [ "$M_TAIL" = "1" ] && [ -n "$S_SOC" ]; then
            if [ "$S_SOC" -ge 78 ]; then S_TAIL=40
            elif [ "$S_SOC" -ge 74 ]; then S_TAIL=60
            elif [ "$S_SOC" -ge 70 ]; then S_TAIL=80
            else S_TAIL=100
            fi
            if [ "$S_TAIL" -lt "$S_PCT" ]; then S_PCT=$S_TAIL; fi
        fi ;;
    esac

    S_PWR=$M_EFF_PWR
    _tk_ma=$(( S_PWR * 1000000 / S_VM ))
    _tk_tgt=$(( _tk_ma * S_PCT / 100 ))
    [ "$_tk_tgt" -gt "$M_MAX" ] && _tk_tgt=$M_MAX
    [ "$_tk_tgt" -lt 500 ] && _tk_tgt=500

    # 插线软启动：前 SOFT_T 秒先压低电流站稳握手
    if [ "$M_SOFT" = "1" ] && [ "$M_SOFT_T" -gt 0 ] && [ -n "$PLUG_T0" ]; then
        _tk_el=$(( $(date +%s) - PLUG_T0 ))
        if [ "$_tk_el" -ge 0 ] && [ "$_tk_el" -lt "$M_SOFT_T" ] && [ "$_tk_tgt" -gt "$M_SOFT_A" ]; then
            _tk_tgt=$M_SOFT_A; S_SOFT=1
        fi
    fi
    S_TGT=$_tk_tgt
    TEMP_PREV=$S_TEMP

    if [ "$N_LIM_KIND" = "none" ]; then
        S_MSG="无可用限流节点，仅监测"
        err_log "未找到可写限流节点，当前仅监测温度/电量（无法控流）"
        snap_write
        return 0
    fi

    if limit_apply "$S_TGT"; then
        S_MSG="控流 ${S_PWR}W ${S_PCT}%"
        [ "$S_SOFT" = "1" ] && S_MSG="$S_MSG · 软启动"
        [ "$S_PRED" = "1" ] && S_MSG="$S_MSG · 预测提前降档"
    else
        log "限流写入失败/回读不一致（$N_LIM_PATH），交回原厂"
        release_control
        S_MSG="限流写入失败，已交回原厂"
    fi
    snap_write
}

trap 'cleanup; exit 0' TERM INT HUP
trap 'cleanup' EXIT

TICKS=${X3_TICKS:-0}
SLEEP_S=${X3_SLEEP:-3}
isint "$TICKS" || TICKS=0
isint "$SLEEP_S" || SLEEP_S=3

hist_resume

while :; do
    # 旧版 iQOO 充电模块中途被打开时会起它自己的守护：检测到就让位退出并还原节点
    if old_gt_running; then
        log "检测到旧版 iQOO 充电模块守护在运行，本模块让位退出并还原节点"
        break
    fi
    tick
    record_sample
    snap_write
    # 心跳日志：充电时每 60 秒一行完整状态（参考 ChargeBoost）
    _hb_now=$(date +%s)
    if [ "$S_UON" = "1" ] && [ -n "$S_SOC" ] && [ $(( _hb_now - _HB_T )) -ge 60 ]; then
        log "心跳: SOC=${S_SOC}% 温度=${S_TEMP} IC=${S_IC_TEMP:-无} 目标=${S_TGT}mA 实发=${APPLIED:-0}mA 档=${S_PCT}% 状态=${S_MSG}"
        _HB_T=$_hb_now
    fi
    if [ "$TICKS" -gt 0 ]; then
        TICKS=$(( TICKS - 1 ))
        [ "$TICKS" -le 0 ] && break
    fi
    sleep "$SLEEP_S"
done
