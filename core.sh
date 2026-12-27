#!/system/bin/sh
# ============================================================
#  X300s 充电管家 —— 核心库
#  只针对 vivo X300s（V2548A，天玑 9500，7100mAh 单电芯，90W 有线）
#  设计原则：
#   1) 只写 /data/adb/x300s_charge* 与运行时探测到的 /sys 节点；不碰任何分区
#   2) 节点全部运行时探测 + 写入回读校验；任何一步不确定 → 还原并交回原厂
#   3) 退出 / 卸载 / 被杀（下次启动）都会把改过的节点还原
#   4) 不做温度伪装、不停系统温控、不改协议位图
# ============================================================

MBASE=${X3_BASE:-/data/adb}
CONF=${X3_CONF:-$MBASE/x300s_charge.conf}
STATE=${X3_STATE:-$MBASE/x300s_charge.state}
SNAP=${X3_SNAP:-$MBASE/x300s_charge.snapshot}
LOG=${X3_LOG:-$MBASE/x300s_charge.log}
PIDF=${X3_PIDF:-$MBASE/x300s_charge.pid}
NODEF=${X3_NODEF:-$MBASE/x300s_charge.nodes}
ERRF=${X3_ERRF:-$MBASE/x300s_charge.err}
HIST=${X3_HIST:-$MBASE/x300s_charge.hist}
SYS=${X3_SYS:-/sys}
OLD_PIDF=${X3_OLD_PIDF:-/data/adb/iqoo_gt.pid}

# ---------------- 基础工具 ----------------
log() {
    echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
    _lz=$(wc -c < "$LOG" 2>/dev/null)
    if [ "${_lz:-0}" -gt 262144 ]; then
        tail -n 1000 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG" 2>/dev/null
    fi
}

# 限频日志：同一句错误只记一次，状态变了再记
err_log() {
    _el_prev=""
    [ -f "$ERRF" ] && IFS= read -r _el_prev < "$ERRF" 2>/dev/null
    [ "$_el_prev" = "$1" ] && return 0
    printf '%s\n' "$1" > "$ERRF" 2>/dev/null
    log "$1"
}

isint() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    return 0
}

rd() {
    _rd_v=""
    if [ -r "$1" ]; then
        IFS= read -r _rd_v < "$1" 2>/dev/null || true
    fi
    printf '%s\n' "$_rd_v"
}

# 从 key=value 文件里取一个键
kv_file() {
    [ -f "$1" ] || return 1
    while IFS='=' read -r _kf_k _kf_v || [ -n "$_kf_k" ]; do
        if [ "$_kf_k" = "$2" ]; then
            printf '%s' "$_kf_v"
            return 0
        fi
    done < "$1"
    return 1
}

# ---------------- 配置 ----------------
conf_defaults() {
    cat > "$CONF" <<'EOF'
# ============================================================
#  X300s 充电管家 配置（改完等下一拍 3 秒内自动生效；也可用 ctl.sh set）
#  温度单位一律 0.1℃：380 = 38.0℃
# ============================================================
# 档位：1=低温(15W)  5=无散热器(PWR_W，原厂温度墙)  6=自定义(PWR_W)  7=散热器满血(SINK_*)  4=原厂(不干预)
MODE=5
# 无散热器/自定义档功率上限（W，15~90）。原厂电池侧平均约 33~36W，40W 略高一点
PWR_W=40
# 低温档功率上限（W，5~30）
LOW_PWR_W=15
# 电流硬上限（mA，1000~26000）。45W@4.1V≈10.98A，12000 给低压段留余量
MAX_MA=12000
# 温度阶梯（无散热器/自定义档，原厂温度墙）：T1→85%，T2→65%，T3→45%（必须 T1<T2<T3<HARD_T）
T1=380
T2=400
T3=420
# 硬停温度：到达即停充；回落到 RESUME_T 恢复
HARD_T=450
RESUME_T=370
# ---- 模式 7「散热器满血」专用参数（与上面一套互不影响，切回 5 仍用上面的值） ----
# 满血功率（W，标称 90W 有线）
SINK_PWR_W=90
# 满血电流硬上限（mA，1000~26000）：90W 在低压段约需 24~25A，留到 26A 不提前截断
SINK_MAX_MA=26000
# 散热器压得住所以阶梯放宽 2~3℃，但 45℃ 硬停墙不放宽
SINK_T1=410
SINK_T2=430
SINK_T3=440
SINK_HARD_T=450
SINK_RESUME_T=380
# 单次充电上限（%，0=关闭，50~100）：
#   80 = 7100mAh 的 80% ≈ 5680mAh；想充满就改 100 或 0
SOC_LIMIT=80
# 自定义日志上传地址（POST 文本原文，返回 URL；留空=自动用 paste.rs / termbin 等公共粘贴站）
SEND_URL=
# ---- 进阶策略（参考 ChargeBoost：默认值尽量温和，不影响上面两档主策略） ----
# 插线软启动：刚插电前 SOFT_T 秒只给 SOFT_A(mA)，先站稳协议再拉满（1=开 0=关；默认关）
SOFT_START=0
SOFT_A=6000
SOFT_T=10
# SOC 尾段阶梯：无散热器/自定义档在 70/74/78% 后逐级降到 80/60/40%（防尾段高温；满血档不生效，1=开 0=关）
TAIL_STEP=1
# 预测式温控：按最近温升斜率提前一拍降档（只降不升，1=开 0=关）
PRED_T=1
# 充电 IC / 主板温度护栏：探测到充电 IC 温度节点才启用；≥IC_HARD_T 停充，≤IC_RESUME_T 恢复
IC_GUARD=1
IC_HARD_T=650
IC_RESUME_T=580
EOF
}

ensure_conf() {
    if [ ! -s "$CONF" ]; then
        conf_defaults
    fi
}

conf_get() {
    _cg_def=${2:-}
    if [ -f "$CONF" ]; then
        while IFS='=' read -r _cg_k _cg_v || [ -n "$_cg_k" ]; do
            if [ "$_cg_k" = "$1" ]; then
                [ -n "$_cg_v" ] && { printf '%s\n' "$_cg_v"; return 0; }
                break
            fi
        done < "$CONF"
    fi
    printf '%s\n' "$_cg_def"
}

# 只在 ctl.sh（单写者）里用；原子重写
conf_set() {
    ensure_conf
    _cs_ok=0
    _cs_tmp="$CONF.tmp.$$"
    : > "$_cs_tmp" 2>/dev/null || return 1
    while IFS= read -r _cs_line || [ -n "$_cs_line" ]; do
        case "$_cs_line" in
            *=*)
                _cs_k=${_cs_line%%=*}
                if [ "$_cs_k" = "$1" ]; then
                    printf '%s=%s\n' "$1" "$2" >> "$_cs_tmp"
                    _cs_ok=1
                else
                    printf '%s\n' "$_cs_line" >> "$_cs_tmp"
                fi ;;
            *)
                printf '%s\n' "$_cs_line" >> "$_cs_tmp" ;;
        esac
    done < "$CONF"
    [ "$_cs_ok" = "1" ] || printf '%s=%s\n' "$1" "$2" >> "$_cs_tmp"
    mv -f "$_cs_tmp" "$CONF" 2>/dev/null || { rm -f "$_cs_tmp" 2>/dev/null; return 1; }
    return 0
}

# 读配置并做范围/顺序校验（只在内存里纠正，不改文件）
load_conf() {
    M_MODE=$(conf_get MODE 5)
    case "$M_MODE" in 1|4|5|6|7) ;; *) M_MODE=5 ;; esac

    M_PWR=$(conf_get PWR_W 40)
    isint "$M_PWR" || M_PWR=40
    [ "$M_PWR" -lt 15 ] && M_PWR=15
    [ "$M_PWR" -gt 90 ] && M_PWR=90

    M_LOW=$(conf_get LOW_PWR_W 15)
    isint "$M_LOW" || M_LOW=15
    [ "$M_LOW" -lt 5 ] && M_LOW=5
    [ "$M_LOW" -gt 30 ] && M_LOW=30

    M_MAX=$(conf_get MAX_MA 12000)
    isint "$M_MAX" || M_MAX=12000
    [ "$M_MAX" -lt 1000 ] && M_MAX=1000
    [ "$M_MAX" -gt 26000 ] && M_MAX=26000

    M_T1=$(conf_get T1 380); isint "$M_T1" || M_T1=380
    M_T2=$(conf_get T2 400); isint "$M_T2" || M_T2=400
    M_T3=$(conf_get T3 420); isint "$M_T3" || M_T3=420
    M_HARD=$(conf_get HARD_T 450); isint "$M_HARD" || M_HARD=450
    M_RESUME=$(conf_get RESUME_T 370); isint "$M_RESUME" || M_RESUME=370

    # 模式 7（散热器满血）整组替换为 SINK_* 参数
    if [ "$M_MODE" = "7" ]; then
        M_PWR=$(conf_get SINK_PWR_W 90); isint "$M_PWR" || M_PWR=90
        [ "$M_PWR" -lt 15 ] && M_PWR=15
        [ "$M_PWR" -gt 90 ] && M_PWR=90
        M_MAX=$(conf_get SINK_MAX_MA 26000); isint "$M_MAX" || M_MAX=26000
        [ "$M_MAX" -lt 1000 ] && M_MAX=1000
        [ "$M_MAX" -gt 26000 ] && M_MAX=26000
        M_T1=$(conf_get SINK_T1 410); isint "$M_T1" || M_T1=410
        M_T2=$(conf_get SINK_T2 430); isint "$M_T2" || M_T2=430
        M_T3=$(conf_get SINK_T3 440); isint "$M_T3" || M_T3=440
        M_HARD=$(conf_get SINK_HARD_T 450); isint "$M_HARD" || M_HARD=450
        M_RESUME=$(conf_get SINK_RESUME_T 380); isint "$M_RESUME" || M_RESUME=380
    fi

    [ "$M_HARD" -lt 320 ] && M_HARD=320
    [ "$M_HARD" -gt 500 ] && M_HARD=500
    [ "$M_RESUME" -lt 250 ] && M_RESUME=250
    [ "$M_RESUME" -ge "$M_HARD" ] && M_RESUME=$(( M_HARD - 50 ))
    [ "$M_RESUME" -lt 250 ] && M_RESUME=250

    [ "$M_T1" -lt 250 ] && M_T1=250
    [ "$M_T1" -ge $(( M_HARD - 20 )) ] && M_T1=$(( M_HARD - 20 ))
    [ "$M_T2" -le "$M_T1" ] && M_T2=$(( M_T1 + 10 ))
    [ "$M_T3" -le "$M_T2" ] && M_T3=$(( M_T2 + 10 ))
    [ "$M_T3" -ge "$M_HARD" ] && M_T3=$(( M_HARD - 5 ))
    [ "$M_T2" -ge "$M_T3" ] && M_T2=$(( M_T3 - 5 ))

    M_LIMIT=$(conf_get SOC_LIMIT 80)
    isint "$M_LIMIT" || M_LIMIT=80
    if [ "$M_LIMIT" != "0" ]; then
        if [ "$M_LIMIT" -lt 50 ] || [ "$M_LIMIT" -gt 100 ]; then M_LIMIT=80; fi
    fi

    M_SOFT=$(conf_get SOFT_START 0); case "$M_SOFT" in 0|1) ;; *) M_SOFT=0 ;; esac
    M_SOFT_A=$(conf_get SOFT_A 6000); isint "$M_SOFT_A" || M_SOFT_A=6000
    [ "$M_SOFT_A" -lt 2000 ] && M_SOFT_A=2000
    [ "$M_SOFT_A" -gt 20000 ] && M_SOFT_A=20000
    M_SOFT_T=$(conf_get SOFT_T 10); isint "$M_SOFT_T" || M_SOFT_T=10
    [ "$M_SOFT_T" -lt 0 ] && M_SOFT_T=0
    [ "$M_SOFT_T" -gt 120 ] && M_SOFT_T=120
    M_TAIL=$(conf_get TAIL_STEP 1); case "$M_TAIL" in 0|1) ;; *) M_TAIL=1 ;; esac
    M_PRED=$(conf_get PRED_T 1); case "$M_PRED" in 0|1) ;; *) M_PRED=1 ;; esac
    M_IC_GUARD=$(conf_get IC_GUARD 1); case "$M_IC_GUARD" in 0|1) ;; *) M_IC_GUARD=1 ;; esac
    M_IC_HARD=$(conf_get IC_HARD_T 650); isint "$M_IC_HARD" || M_IC_HARD=650
    [ "$M_IC_HARD" -lt 450 ] && M_IC_HARD=450
    [ "$M_IC_HARD" -gt 950 ] && M_IC_HARD=950
    M_IC_RESUME=$(conf_get IC_RESUME_T 580); isint "$M_IC_RESUME" || M_IC_RESUME=580
    [ "$M_IC_RESUME" -lt 350 ] && M_IC_RESUME=350
    [ "$M_IC_RESUME" -ge "$M_IC_HARD" ] && M_IC_RESUME=$(( M_IC_HARD - 50 ))
    [ "$M_IC_RESUME" -lt 350 ] && M_IC_RESUME=350

    case "$M_MODE" in
        1) M_EFF_PWR=$M_LOW ;;
        5|6|7) M_EFF_PWR=$M_PWR ;;
        *) M_EFF_PWR=0 ;;
    esac
}

# ---------------- 节点探测 ----------------
mount_debugfs_if_needed() {
    [ "$SYS" = "/sys" ] || return 0
    [ -d "$SYS/kernel/debug/pmic-votable" ] && return 0
    grep -q " /sys/kernel/debug " /proc/mounts 2>/dev/null || \
        mount -t debugfs none /sys/kernel/debug 2>/dev/null
    return 0
}

# 把原始温度读数归一成 0.1℃；支持 0.1℃ / ℃ / 0.01℃ / m℃ 四种常见格式
norm_temp() {
    _nt_raw=$1
    case "$_nt_raw" in ''|*[!0-9-]*) return 1 ;; esac
    [ "$_nt_raw" -le 0 ] && return 1
    if [ "$_nt_raw" -ge 12000 ] && [ "$_nt_raw" -le 150000 ]; then
        _nt_c=$(( _nt_raw / 100 ))
    elif [ "$_nt_raw" -ge 1200 ] && [ "$_nt_raw" -le 9999 ]; then
        _nt_c=$(( _nt_raw / 10 ))
    elif [ "$_nt_raw" -ge 80 ] && [ "$_nt_raw" -le 1199 ]; then
        _nt_c=$_nt_raw
    elif [ "$_nt_raw" -ge 8 ] && [ "$_nt_raw" -le 79 ]; then
        _nt_c=$(( _nt_raw * 10 ))
    else
        return 1
    fi
    [ "$_nt_c" -ge 50 ] && [ "$_nt_c" -le 900 ] || return 1
    echo "$_nt_c"
    return 0
}

detect_nodes() {
    mount_debugfs_if_needed
    N_BAT=""
    N_LIM_KIND=none; N_LIM_PATH=""; N_LIM_UNIT=""; N_LIM_ORIG=""
    N_STOP_KIND=none; N_STOP_PATH=""
    N_TEMP=""; N_TEMP_SRC=""; N_VOLT=""; N_STATUS=""; N_ONLINE=""
    N_IC_TEMP=""; N_IC_SRC=""

    for _dn_d in battery bms batt; do
        if [ -r "$SYS/class/power_supply/$_dn_d/capacity" ]; then
            N_BAT="$SYS/class/power_supply/$_dn_d"
            break
        fi
    done
    [ -n "$N_BAT" ] || return 1

    [ -r "$N_BAT/voltage_now" ] && N_VOLT="$N_BAT/voltage_now"
    [ -r "$N_BAT/status" ] && N_STATUS="$N_BAT/status"
    for _dn_p in "$SYS/class/power_supply/usb/online" \
                 "$SYS/class/power_supply/ac/online" \
                 "$SYS/class/power_supply/usb/present"; do
        [ -r "$_dn_p" ] && { N_ONLINE="$_dn_p"; break; }
    done

    # 温度源：battery/temp > cms/main_batt_temp > thermal_zone 里带 batt 的
    for _dn_p in "$N_BAT/temp" "$SYS/class/cms_class/main_batt_temp"; do
        [ -r "$_dn_p" ] || continue
        if [ -n "$(norm_temp "$(rd "$_dn_p")")" ]; then
            N_TEMP="$_dn_p"; N_TEMP_SRC="$_dn_p"; break
        fi
    done
    if [ -z "$N_TEMP" ]; then
        for _dn_z in "$SYS"/class/thermal/thermal_zone*; do
            [ -r "$_dn_z/type" ] || continue
            _dn_ty=$(rd "$_dn_z/type")
            case "$_dn_ty" in
                *batt*|*BATT*|*Battery*)
                    if [ -n "$(norm_temp "$(rd "$_dn_z/temp")")" ]; then
                        N_TEMP="$_dn_z/temp"; N_TEMP_SRC="thermal:$_dn_ty"; break
                    fi ;;
            esac
        done
    fi

    # 充电 IC/主板温度源（可选）：thermal_zone 类型带 charger/fchg/pmic/ic 字样的只读温感
    for _dn_z in "$SYS"/class/thermal/thermal_zone*; do
        [ -r "$_dn_z/type" ] || continue
        _dn_ty=$(rd "$_dn_z/type")
        case "$_dn_ty" in
            *charger*|*CHARGER*|*fchg*|*FCHG*|*charge_ic*|*CHG_IC*|*pmic*|*PMIC*|*batt_ic*|*BATT_IC*)
                if [ -n "$(norm_temp "$(rd "$_dn_z/temp")")" ]; then
                    N_IC_TEMP="$_dn_z/temp"; N_IC_SRC="thermal:$_dn_ty"; break
                fi ;;
        esac
    done

    # 限流节点：vivo DCHG_FCC > cms fchg_fcc_ma > cms cccm > battery cccm > battery ccc > charge_control_limit
    _dn_fcc="$SYS/kernel/debug/pmic-votable/DCHG_FCC"
    if [ -w "$_dn_fcc/force_val" ] && [ -w "$_dn_fcc/force_active" ]; then
        _dn_o=$(rd "$_dn_fcc/force_val")
        isint "$_dn_o" || _dn_o=0
        N_LIM_KIND=dchg; N_LIM_PATH="$_dn_fcc"; N_LIM_UNIT=ma; N_LIM_ORIG="$_dn_o"
    else
        for _dn_c in \
            "$SYS/class/cms_class/fchg_fcc_ma|ma" \
            "$SYS/class/cms_class/constant_charge_current_max|ua" \
            "$N_BAT/constant_charge_current_max|ua" \
            "$N_BAT/constant_charge_current|ua" \
            "$N_BAT/charge_control_limit|ua"; do
            _dn_p=${_dn_c%|*}; _dn_u=${_dn_c#*|}
            [ -w "$_dn_p" ] || continue
            _dn_o=$(rd "$_dn_p")
            isint "$_dn_o" || continue
            [ "$_dn_o" -le 0 ] && continue
            N_LIM_KIND=file; N_LIM_PATH="$_dn_p"; N_LIM_UNIT="$_dn_u"; N_LIM_ORIG="$_dn_o"
            break
        done
    fi

    # 停充通道：KEEP_CHG_SOC 真直驱 > charging_enabled 开关
    # 说明：input_suspend 会让 usb/online 等插拔信号失真，容易造成停充/释放振荡，故不用作停充通道
    _dn_ks="$SYS/kernel/debug/pmic-votable/KEEP_CHG_SOC"
    if [ -w "$_dn_ks/force_val" ] && [ -w "$_dn_ks/force_active" ]; then
        N_STOP_KIND=keep; N_STOP_PATH="$_dn_ks"
    else
        for _dn_p in "$N_BAT/charging_enabled" "$N_BAT/charging_enable"; do
            [ -w "$_dn_p" ] && { N_STOP_KIND=chargen; N_STOP_PATH="$_dn_p"; break; }
        done
    fi
    return 0
}

save_nodes() {
    cat > "$NODEF" <<EOF
LIM_KIND=$N_LIM_KIND
LIM_PATH=$N_LIM_PATH
LIM_UNIT=$N_LIM_UNIT
LIM_ORIG=$N_LIM_ORIG
STOP_KIND=$N_STOP_KIND
STOP_PATH=$N_STOP_PATH
TEMP_SRC=$N_TEMP_SRC
IC_SRC=$N_IC_SRC
BAT=$N_BAT
EOF
    chmod 600 "$NODEF" 2>/dev/null
}

# 还原上一次运行可能残留的节点改动（开机/软重启后守护被杀的情况）
restore_prev() {
    [ -f "$NODEF" ] || return 0
    _rp_lk=$(kv_file "$NODEF" LIM_KIND)
    _rp_lp=$(kv_file "$NODEF" LIM_PATH)
    _rp_lo=$(kv_file "$NODEF" LIM_ORIG)
    _rp_sk=$(kv_file "$NODEF" STOP_KIND)
    _rp_sp=$(kv_file "$NODEF" STOP_PATH)
    if [ "$_rp_lk" = "dchg" ] && [ -n "$_rp_lp" ]; then
        echo 0 > "$_rp_lp/force_active" 2>/dev/null
        echo 0 > "$_rp_lp/force_val" 2>/dev/null
    elif [ "$_rp_lk" = "file" ] && [ -n "$_rp_lp" ] && [ -n "$_rp_lo" ]; then
        [ -w "$_rp_lp" ] && echo "$_rp_lo" > "$_rp_lp" 2>/dev/null
    fi
    if [ "$_rp_sk" = "keep" ] && [ -n "$_rp_sp" ]; then
        echo 0 > "$_rp_sp/force_active" 2>/dev/null
        echo 0 > "$_rp_sp/force_val" 2>/dev/null
    elif [ "$_rp_sk" = "chargen" ] && [ -n "$_rp_sp" ]; then
        [ -w "$_rp_sp" ] && echo 1 > "$_rp_sp" 2>/dev/null
    fi
    return 0
}

# ---------------- 读数 ----------------
read_soc() {
    _rs=$(rd "$N_BAT/capacity")
    isint "$_rs" || return 1
    [ "$_rs" -ge 0 ] && [ "$_rs" -le 100 ] || return 1
    echo "$_rs"
}

read_temp() {
    [ -n "$N_TEMP" ] || return 1
    _rt=$(norm_temp "$(rd "$N_TEMP")")
    [ -n "$_rt" ] || return 1
    echo "$_rt"
}

read_ic_temp() {
    [ -n "$N_IC_TEMP" ] || return 1
    _rit=$(norm_temp "$(rd "$N_IC_TEMP")")
    [ -n "$_rit" ] || return 1
    echo "$_rit"
}

read_vm() {
    _rv=$(rd "$N_VOLT")
    if isint "$_rv"; then
        if [ "$_rv" -ge 1000000 ]; then _rv=$(( _rv / 1000 )); fi
        if [ "$_rv" -ge 2800 ] && [ "$_rv" -le 4800 ]; then
            echo "$_rv"
            return 0
        fi
    fi
    echo 4200
}

read_uon() {
    if [ -n "$N_ONLINE" ]; then
        _ru=$(rd "$N_ONLINE")
        case "$_ru" in
            1) echo 1; return 0 ;;
            0) echo 0; return 0 ;;
        esac
    fi
    if [ -n "$N_STATUS" ]; then
        _rus=$(rd "$N_STATUS")
        case "$_rus" in
            Charging|Full|"Not charging") echo 1; return 0 ;;
        esac
    fi
    echo 0
}

# ---------------- 控流 ----------------
# 当前实发（本地记录）
APPLIED=""
ST_DIRECT=0
ST_HARD=0
ST_BY=""

limit_apply() {
    _la_ma=$1
    case "$N_LIM_KIND" in
        dchg)
            if [ "$(rd "$N_LIM_PATH/force_val")" = "$_la_ma" ] && \
               [ "$(rd "$N_LIM_PATH/force_active")" = "1" ]; then
                APPLIED="$_la_ma"
                return 0
            fi
            echo "$_la_ma" > "$N_LIM_PATH/force_val" 2>/dev/null
            echo 1 > "$N_LIM_PATH/force_active" 2>/dev/null
            if [ "$(rd "$N_LIM_PATH/force_val")" = "$_la_ma" ] && \
               [ "$(rd "$N_LIM_PATH/force_active")" = "1" ]; then
                APPLIED="$_la_ma"
                return 0
            fi
            echo 0 > "$N_LIM_PATH/force_active" 2>/dev/null
            APPLIED=""
            return 1 ;;
        file)
            _la_v=$_la_ma
            [ "$N_LIM_UNIT" = "ua" ] && _la_v=$(( _la_ma * 1000 ))
            if [ -w "$N_LIM_PATH" ] && [ "$(rd "$N_LIM_PATH")" = "$_la_v" ]; then
                APPLIED="$_la_ma"
                return 0
            fi
            echo "$_la_v" > "$N_LIM_PATH" 2>/dev/null
            if [ "$(rd "$N_LIM_PATH")" = "$_la_v" ]; then
                APPLIED="$_la_ma"
                return 0
            fi
            limit_restore
            return 1 ;;
        *)
            return 1 ;;
    esac
}

limit_restore() {
    case "$N_LIM_KIND" in
        dchg)
            [ -d "$N_LIM_PATH" ] || { APPLIED=""; return 0; }
            echo 0 > "$N_LIM_PATH/force_active" 2>/dev/null
            echo 0 > "$N_LIM_PATH/force_val" 2>/dev/null ;;
        file)
            if [ -n "$N_LIM_ORIG" ] && [ -w "$N_LIM_PATH" ]; then
                echo "$N_LIM_ORIG" > "$N_LIM_PATH" 2>/dev/null
            fi ;;
    esac
    APPLIED=""
    return 0
}

# ---------------- 停充 ----------------
stop_on() {
    _so_soc=$1
    case "$N_STOP_KIND" in
        keep)
            echo "$_so_soc" > "$N_STOP_PATH/force_val" 2>/dev/null
            echo 1 > "$N_STOP_PATH/force_active" 2>/dev/null
            if [ "$(rd "$N_STOP_PATH/force_active")" = "1" ] && \
               [ "$(rd "$N_STOP_PATH/force_val")" = "$_so_soc" ]; then
                return 0
            fi
            echo 0 > "$N_STOP_PATH/force_active" 2>/dev/null
            echo 0 > "$N_STOP_PATH/force_val" 2>/dev/null
            return 1 ;;
        chargen)
            echo 0 > "$N_STOP_PATH" 2>/dev/null
            [ "$(rd "$N_STOP_PATH")" = "0" ] && return 0
            echo 1 > "$N_STOP_PATH" 2>/dev/null
            return 1 ;;
        *)
            return 1 ;;
    esac
}

stop_off() {
    case "$N_STOP_KIND" in
        keep)
            [ -d "$N_STOP_PATH" ] || return 0
            echo 0 > "$N_STOP_PATH/force_active" 2>/dev/null
            echo 0 > "$N_STOP_PATH/force_val" 2>/dev/null ;;
        chargen)
            [ -w "$N_STOP_PATH" ] && echo 1 > "$N_STOP_PATH" 2>/dev/null ;;
    esac
    return 0
}

# 释放所有控制：先放开停充，再把限流还原成原厂值
release_control() {
    if [ "$ST_DIRECT" = "1" ] && [ "$ST_HARD" = "1" ]; then
        stop_off
    fi
    ST_DIRECT=0; ST_HARD=0; ST_BY=""
    limit_restore
    return 0
}

# ---------------- 旧模块冲突检测 ----------------
old_gt_running() {
    [ -f "$OLD_PIDF" ] || return 1
    _og_p=$(cat "$OLD_PIDF" 2>/dev/null)
    isint "$_og_p" || return 1
    kill -0 "$_og_p" 2>/dev/null || return 1
    _og_c=$(tr '\0' ' ' < "/proc/$_og_p/cmdline" 2>/dev/null)
    # 只有 cmdline 确实带 iqoo 才算旧模块守护（避免 pid 被复用/别的模块 daemon.sh 误判）
    case "$_og_c" in
        *iqoo*)
            case "$_og_c" in *x300s_charge*) return 1 ;; esac
            return 0 ;;
    esac
    return 1
}

daemon_alive() {
    [ -f "$PIDF" ] || return 1
    _da_p=$(cat "$PIDF" 2>/dev/null)
    isint "$_da_p" || return 1
    kill -0 "$_da_p" 2>/dev/null || return 1
    _da_c=$(tr '\0' ' ' < "/proc/$_da_p/cmdline" 2>/dev/null)
    case "$_da_c" in
        *daemon.sh*) return 0 ;;
    esac
    return 1
}
