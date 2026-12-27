#!/system/bin/sh
# ============================================================
#  X300s 充电管家 —— 控制入口
#  用法：
#    ctl.sh start | stop | status | nodes | dump | hist | diag | bundle | send | watch
#    ctl.sh mode 1|4|5|6|7    （1低温 4原厂 5无散热器 6自定义 7散热器满血）
#    ctl.sh limit 0|50..100      （单次充电上限，0=关）
#    ctl.sh pwr 15..90           （无散热器/自定义档功率上限 W）
#    ctl.sh set <KEY> <VALUE>    （白名单键，见下）
#    ctl.sh release              （停守护 + 还原所有节点）
#    ctl.sh log [行数]
# ============================================================
case "$0" in
    */*) MODDIR=$(cd "${0%/*}" 2>/dev/null && pwd) ;;
    *)   MODDIR=$(pwd) ;;
esac
[ -f "$MODDIR/core.sh" ] || MODDIR=/data/adb/modules/x300s_charge
. "$MODDIR/core.sh"

ensure_conf

use_help() {
    echo "用法: ctl.sh {start|stop|watch|status|nodes|dump|hist|diag|bundle|send|mode N|limit N|pwr N|set K V|release|log [n]}"
    echo "  mode: 1=低温 4=原厂 5=无散热器(40W/原厂温度墙) 6=自定义 7=散热器满血(90W)"
}

watch_alive() {
    [ -f "$MBASE/x300s_charge.watch.pid" ] || return 1
    _wa_p=$(cat "$MBASE/x300s_charge.watch.pid" 2>/dev/null)
    isint "$_wa_p" || return 1
    kill -0 "$_wa_p" 2>/dev/null || return 1
    _wa_c=$(tr '\0' ' ' < "/proc/$_wa_p/cmdline" 2>/dev/null)
    case "$_wa_c" in *watch.sh*) return 0 ;; esac
    return 1
}

start_watch() {
    if watch_alive; then
        echo "看门狗已在运行 (pid $(cat "$MBASE/x300s_charge.watch.pid" 2>/dev/null))"
        return 0
    fi
    rm -f "$MBASE/x300s_charge.watch.pid" 2>/dev/null
    for _sw_m in setsid nohup plain; do
        case "$_sw_m" in
            setsid) command -v setsid >/dev/null 2>&1 || continue
                setsid sh "$MODDIR/watch.sh" >/dev/null 2>&1 </dev/null & ;;
            nohup)  command -v nohup >/dev/null 2>&1 || continue
                nohup sh "$MODDIR/watch.sh" >/dev/null 2>&1 </dev/null & ;;
            plain)  ( sh "$MODDIR/watch.sh" >/dev/null 2>&1 </dev/null & ) ;;
        esac
        _sw_i=0
        while [ "$_sw_i" -lt 3 ] && ! watch_alive; do sleep 0.4; _sw_i=$(( _sw_i + 1 )); done
        if watch_alive; then
            echo "看门狗已启动 (pid $(cat "$MBASE/x300s_charge.watch.pid" 2>/dev/null))"
            return 0
        fi
    done
    echo "看门狗启动失败（守护仍可单独 start）"
    return 1
}

stop_watch() {
    if [ -f "$MBASE/x300s_charge.watch.pid" ]; then
        _swp=$(cat "$MBASE/x300s_charge.watch.pid" 2>/dev/null)
        if isint "$_swp" && kill -0 "$_swp" 2>/dev/null; then
            kill "$_swp" 2>/dev/null
        fi
        rm -f "$MBASE/x300s_charge.watch.pid" 2>/dev/null
    fi
}

start_daemon() {
    rm -f "$MBASE/x300s_charge.stopped" 2>/dev/null
    if old_gt_running; then
        _sa_op=$(cat "$OLD_PIDF" 2>/dev/null)
        _sa_oc=$(tr '\0' ' ' < "/proc/$_sa_op/cmdline" 2>/dev/null)
        echo "检测到旧版 iQOO 充电模块正在运行 (pid $_sa_op: $_sa_oc)，请先停用/卸载它（避免两个守护抢节点）"
        return 1
    fi
    if daemon_alive; then
        echo "守护已在运行 (pid $(cat "$PIDF" 2>/dev/null))"
        return 0
    fi
    rm -f "$PIDF" 2>/dev/null
    _sa_errf="$MBASE/x300s_charge.start.err"
    _sa_ok=0
    # 依次尝试 setsid → nohup → 裸后台，谁先活下来用谁（覆盖系统缺 setsid / 后台被挂起的情况）
    for _sa_m in setsid nohup plain; do
        : > "$_sa_errf" 2>/dev/null
        case "$_sa_m" in
            setsid)
                command -v setsid >/dev/null 2>&1 || continue
                setsid sh "$MODDIR/daemon.sh" >/dev/null 2>"$_sa_errf" </dev/null & ;;
            nohup)
                command -v nohup >/dev/null 2>&1 || continue
                nohup sh "$MODDIR/daemon.sh" >/dev/null 2>"$_sa_errf" </dev/null & ;;
            plain)
                ( sh "$MODDIR/daemon.sh" >/dev/null 2>"$_sa_errf" </dev/null & ) ;;
        esac
        _sa_i=0
        while [ "$_sa_i" -lt 3 ] && ! daemon_alive; do
            sleep 0.5
            _sa_i=$(( _sa_i + 1 ))
        done
        if daemon_alive; then _sa_ok=1; break; fi
        [ -s "$_sa_errf" ] && _sa_err_keep=$_sa_errf.keep && cp -f "$_sa_errf" "$_sa_err_keep" 2>/dev/null
    done
    if [ "$_sa_ok" = "1" ]; then
        echo "守护已启动 (pid $(cat "$PIDF" 2>/dev/null))"
        return 0
    fi
    if [ -n "${_sa_err_keep:-}" ] && [ -s "$_sa_err_keep" ]; then
        cp -f "$_sa_err_keep" "$_sa_errf" 2>/dev/null
    fi
    echo "启动失败，最近日志："
    tail -n 6 "$LOG" 2>/dev/null || echo "（没有日志：守护可能根本没跑起来）"
    if [ -s "$_sa_errf" ]; then
        echo "守护 stderr："
        tail -n 8 "$_sa_errf"
    fi
    if sh -n "$MODDIR/daemon.sh" 2>&1; then
        echo "daemon.sh 语法检查: OK"
    fi
    return 1
}

# 在前台跑 1 拍，收集输出与退出码（诊断用；正常结束会自己还原节点）
daemon_trial() {
    _tr_out=""
    if command -v timeout >/dev/null 2>&1; then
        _tr_out=$(X3_TICKS=1 X3_SLEEP=0 timeout 15 sh "$MODDIR/daemon.sh" 2>&1)
        _tr_rc=$?
    else
        _tr_out=$(X3_TICKS=1 X3_SLEEP=0 sh "$MODDIR/daemon.sh" 2>&1)
        _tr_rc=$?
    fi
    echo "退出码=$_tr_rc"
    printf '%s\n' "$_tr_out" | tail -n 15
}

stop_daemon() {
    touch "$MBASE/x300s_charge.stopped" 2>/dev/null
    stop_watch
    _sd_pid=""
    [ -f "$PIDF" ] && _sd_pid=$(cat "$PIDF" 2>/dev/null)
    if isint "$_sd_pid" && kill -0 "$_sd_pid" 2>/dev/null; then
        kill "$_sd_pid" 2>/dev/null
        _sd_i=0
        while kill -0 "$_sd_pid" 2>/dev/null && [ "$_sd_i" -lt 20 ]; do
            sleep 0.2
            _sd_i=$(( _sd_i + 1 ))
        done
        kill -9 "$_sd_pid" 2>/dev/null
    fi
    rm -f "$PIDF" 2>/dev/null
    # 双保险：即使守护被强杀来不及还原，这里再按上次记录的节点还原一次
    restore_prev
    echo "守护已停止，节点已还原"
}

status_show() {
    echo "X300s 充电管家 状态"
    if daemon_alive; then
        echo "  守护: 运行中 (pid $(cat "$PIDF" 2>/dev/null))"
    else
        echo "  守护: 未运行"
    fi
    if watch_alive; then
        echo "  看门狗: 运行中 (pid $(cat "$MBASE/x300s_charge.watch.pid" 2>/dev/null))"
    else
        echo "  看门狗: 未运行"
    fi
    load_conf
    _st_pwr=0
    case "$M_MODE" in
        1) _st_mn="低温(${M_LOW}W)" ;;
        5) _st_mn="无散热器(${M_PWR}W)" ;;
        6) _st_mn="自定义(${M_PWR}W)" ;;
        7) _st_mn="散热器满血(${M_PWR}W)" ;;
        *) _st_mn="原厂(不干预)"
    esac
    echo "  配置: 模式=$M_MODE($_st_mn) 上限=${M_LIMIT}% 硬停=$(fmt_c "$M_HARD") 恢复=$(fmt_c "$M_RESUME") 阶梯=$(fmt_c "$M_T1")/$(fmt_c "$M_T2")/$(fmt_c "$M_T3") 电流上限=${M_MAX}mA"
    if [ -f "$SNAP" ]; then
        _ss_t=$(kv_file "$SNAP" TIME)
        _ss_soc=$(kv_file "$SNAP" SOC)
        _ss_tp=$(kv_file "$SNAP" TEMP)
        _ss_uon=$(kv_file "$SNAP" PLUGGED)
        _ss_vm=$(kv_file "$SNAP" VM_MV)
        _ss_tgt=$(kv_file "$SNAP" TARGET_MA)
        _ss_ap=$(kv_file "$SNAP" APPLIED_MA)
        _ss_dir=$(kv_file "$SNAP" DIRECT)
        _ss_by=$(kv_file "$SNAP" STOP_BY)
        _ss_pct=$(kv_file "$SNAP" PCT)
        _ss_msg=$(kv_file "$SNAP" MSG)
        [ "$_ss_uon" = "1" ] && _ss_plug="已插电" || _ss_plug="未插电"
        echo "  快照: ${_ss_t:-—}"
        echo "        插电=$_ss_plug 电量=${_ss_soc:-—}% 温度=$(fmt_c "${_ss_tp:-}") 电池电压=${_ss_vm:-—}mV"
        if [ "$_ss_dir" = "1" ]; then
            echo "        停充=是[$_ss_by] 目标=${_ss_tgt}mA 实发=${_ss_ap}mA"
        else
            echo "        停充=否 目标=${_ss_tgt}mA 实发=${_ss_ap:-0}mA 档位=${_ss_pct:-0}%"
        fi
        echo "        状态: ${_ss_msg:-—}"
    else
        echo "  快照: 暂无（守护还没跑过）"
    fi
    if [ -f "$NODEF" ]; then
        echo "  节点: 限流=$(kv_file "$NODEF" LIM_KIND) $(kv_file "$NODEF" LIM_PATH)"
        echo "        停充=$(kv_file "$NODEF" STOP_KIND) $(kv_file "$NODEF" STOP_PATH)"
        echo "        温度=$(kv_file "$NODEF" TEMP_SRC)"
    else
        echo "  节点: 尚未探测（ctl.sh nodes 可探测）"
    fi
}

# 给 WebUI 用的机器可读输出：每行 KEY=VALUE
dump_kv() {
    load_conf
    if daemon_alive; then echo "RUN=1"; else echo "RUN=0"; fi
    echo "PID=$(cat "$PIDF" 2>/dev/null)"
    echo "MODE=$M_MODE"
    echo "EFF_PWR=$M_EFF_PWR"
    echo "EFF_MAX=$M_MAX"
    echo "EFF_T1=$M_T1"
    echo "EFF_T2=$M_T2"
    echo "EFF_T3=$M_T3"
    echo "EFF_HARD=$M_HARD"
    echo "EFF_RESUME=$M_RESUME"
    echo "PWR_W=$M_PWR"
    echo "LOW_PWR_W=$M_LOW"
    echo "SOC_LIMIT=$M_LIMIT"
    echo "SINK_PWR_W=$(conf_get SINK_PWR_W 90)"
    echo "SINK_MAX_MA=$(conf_get SINK_MAX_MA 26000)"
    echo "SINK_T1=$(conf_get SINK_T1 410)"
    echo "SINK_T2=$(conf_get SINK_T2 430)"
    echo "SINK_T3=$(conf_get SINK_T3 440)"
    echo "SINK_HARD_T=$(conf_get SINK_HARD_T 450)"
    echo "SINK_RESUME_T=$(conf_get SINK_RESUME_T 380)"
    echo "SOFT_START=$(conf_get SOFT_START 0)"
    echo "SOFT_A=$(conf_get SOFT_A 6000)"
    echo "SOFT_T=$(conf_get SOFT_T 10)"
    echo "TAIL_STEP=$(conf_get TAIL_STEP 1)"
    echo "PRED_T=$(conf_get PRED_T 1)"
    echo "IC_GUARD=$(conf_get IC_GUARD 1)"
    echo "IC_HARD_T=$(conf_get IC_HARD_T 650)"
    echo "IC_RESUME_T=$(conf_get IC_RESUME_T 580)"
    if [ -f "$SNAP" ]; then
        for _dk_k in TIME PLUGGED SOC TEMP IC_TEMP IC_SRC IC_GUARD SOFT_START TAIL_STEP PRED_T TAIL_PCT PRED_FLAG SOFT_FLAG VM_MV PCT TIER TARGET_MA APPLIED_MA DIRECT STOP_BY MSG LIM_KIND STOP_KIND TEMP_SRC NOW_W10 PEAK_W10 AVG_W10; do
            echo "S_$_dk_k=$(kv_file "$SNAP" "$_dk_k" 2>/dev/null)"
        done
    fi
}

# 充电记录：每行 epoch|实时0.1W|峰值0.1W|均值0.1W|温度0.1℃|SOC|sum|n
hist_show() {
    if [ ! -s "$HIST" ]; then
        echo "EMPTY=1"
        return 0
    fi
    echo "COUNT=$(wc -l < "$HIST" 2>/dev/null | tr -d ' ')"
    tail -n 1200 "$HIST" 2>/dev/null
}

diag_show() {
    echo "== 模块 =="
    echo "MODDIR=$MODDIR"
    echo "文件: $(ls "$MODDIR" 2>/dev/null | tr '\n' ' ')"
    echo "配置: $([ -s "$CONF" ] && echo 有 || echo 无)  快照: $([ -f "$SNAP" ] && echo 有 || echo 无)  记录: $([ -s "$HIST" ] && echo 有 || echo 无)"
    echo "== 守护 =="
    if daemon_alive; then echo "daemon_alive=1 pid=$(_d=$(cat "$PIDF" 2>/dev/null); echo "$_d")"; else echo "daemon_alive=0"; fi
    if watch_alive; then echo "看门狗=1 pid=$(cat "$MBASE/x300s_charge.watch.pid" 2>/dev/null)"; else echo "看门狗=0"; fi
    [ -f "$MBASE/x300s_charge.stopped" ] && echo "手动停止标记=有"
    if old_gt_running; then echo "旧版 iQOO 守护正在运行 pid=$(cat "$OLD_PIDF" 2>/dev/null)（会阻止本模块启动）"; else echo "旧版 iQOO 守护: 未检测到"; fi
    [ -f "$PIDF" ] && echo "pidfile=$(cat "$PIDF" 2>/dev/null)"
    [ -f "$OLD_PIDF" ] && echo "旧 pidfile=$(cat "$OLD_PIDF" 2>/dev/null) cmd=$(tr '\0' ' ' < "/proc/$(cat "$OLD_PIDF" 2>/dev/null)/cmdline" 2>/dev/null)"
    if sh -n "$MODDIR/daemon.sh" 2>&1; then echo "daemon.sh 语法检查: OK"; fi
    if [ -s "$MBASE/x300s_charge.start.err" ]; then
        echo "-- 上次启动 stderr --"
        tail -n 8 "$MBASE/x300s_charge.start.err"
    fi
    echo "== 最近日志 =="
    tail -n 12 "$LOG" 2>/dev/null || echo "（无日志）"
    echo "== 节点探测 =="
    if detect_nodes; then
        echo "电池=$N_BAT"
        echo "插电信号=${N_ONLINE:-无} 温度=${N_TEMP_SRC:-无} IC温度=${N_IC_SRC:-无}"
        echo "限流=$N_LIM_KIND ${N_LIM_UNIT:-} $N_LIM_PATH 原值=$N_LIM_ORIG"
        echo "停充=$N_STOP_KIND $N_STOP_PATH"
    else
        echo "找不到电池节点（$SYS/class/power_supply/battery|bms|batt/capacity 均不可读）"
    fi
    echo "== 配置生效值 =="
    load_conf
    echo "MODE=$M_MODE EFF_PWR=${M_EFF_PWR}W EFF_MAX=${M_MAX}mA 阶梯=$M_T1/$M_T2/$M_T3 硬停=$M_HARD 恢复=$M_RESUME 上限=$M_LIMIT%"
    echo "策略: 软启动=$M_SOFT($M_SOFT_A"mA"/${M_SOFT_T}s) 尾段阶梯=$M_TAIL 预测温控=$M_PRED IC护栏=$M_IC_GUARD($M_IC_HARD/$M_IC_RESUME)"
    if ! daemon_alive; then
        echo "== 前台试跑 1 拍（守护未运行才会跑；结束自动还原）=="
        daemon_trial
    fi
}

# ---------------- 诊断包 / 远程上传 ----------------
build_bundle() {
    _bb_ver=$(kv_file "$MODDIR/module.prop" version 2>/dev/null)
    echo "==== X300s 充电管家 诊断包 ===="
    echo "生成时间: $(date '+%Y-%m-%d %H:%M:%S %z' 2>/dev/null)"
    echo "模块版本: ${_bb_ver:-?}"
    echo "设备: $(getprop ro.product.vendor.model 2>/dev/null) / $(getprop ro.product.model 2>/dev/null) / $(getprop ro.build.display.id 2>/dev/null)"
    echo "内核: $(uname -a 2>/dev/null)"
    echo "上传工具: curl=$(command -v curl 2>/dev/null || echo 无) wget=$(command -v wget 2>/dev/null || echo 无) nc=$(command -v nc 2>/dev/null || echo 无) busybox=$([ -x /data/adb/ksu/bin/busybox ] && echo ksu-busybox || (command -v busybox 2>/dev/null || echo 无))"
    echo
    echo "==== diag ===="
    diag_show 2>&1
    echo
    echo "==== 配置 conf ===="
    cat "$CONF" 2>/dev/null
    echo
    echo "==== 快照 snapshot ===="
    cat "$SNAP" 2>/dev/null
    echo
    echo "==== 日志 log (最近120行) ===="
    tail -n 120 "$LOG" 2>/dev/null
    echo
    echo "==== 充电记录 hist (最近60行) ===="
    tail -n 60 "$HIST" 2>/dev/null
    echo
    echo "==== power_supply 目录 ===="
    ls "$SYS/class/power_supply" 2>/dev/null
    echo "==== pmic-votable 目录 ===="
    ls "$SYS/kernel/debug/pmic-votable" 2>/dev/null
    grep debugfs /proc/mounts 2>/dev/null
    return 0
}

_wget_bin() {
    command -v wget >/dev/null 2>&1 && { echo wget; return 0; }
    [ -x /data/adb/ksu/bin/busybox ] && { echo "/data/adb/ksu/bin/busybox wget"; return 0; }
    command -v busybox >/dev/null 2>&1 && { echo "busybox wget"; return 0; }
    return 1
}
_nc_bin() {
    command -v nc >/dev/null 2>&1 && { echo nc; return 0; }
    [ -x /data/adb/ksu/bin/busybox ] && { echo "/data/adb/ksu/bin/busybox nc"; return 0; }
    command -v busybox >/dev/null 2>&1 && { echo "busybox nc"; return 0; }
    command -v toybox >/dev/null 2>&1 && { echo "toybox nc"; return 0; }
    return 1
}
# 原始 POST：$1=文件 $2=URL，响应体打到 stdout
post_raw() {
    if command -v curl >/dev/null 2>&1; then
        _pr=$(curl -sS -L --max-time 15 -H 'Content-Type: text/plain' --data-binary @"$1" "$2" 2>/dev/null) && { printf '%s' "$_pr"; return 0; }
        _pr=$(curl -sS -k -L --max-time 15 -H 'Content-Type: text/plain' --data-binary @"$1" "$2" 2>/dev/null) && { printf '%s' "$_pr"; return 0; }
    fi
    _wb=$(_wget_bin 2>/dev/null) || return 1
    _pr=$($_wb -q -T 15 -O - --header='Content-Type: text/plain' --post-file="$1" "$2" 2>/dev/null) && [ -n "$_pr" ] && { printf '%s' "$_pr"; return 0; }
    return 1
}
# termbin：把文件喂给 nc 拿短链
termbin_put() {
    _nb=$(_nc_bin 2>/dev/null) || return 1
    _tp_out=$($_nb termbin.com 9999 < "$1" 2>/dev/null | tr -d '\r\n')
    case "$_tp_out" in http://*|https://*) printf '%s' "$_tp_out"; return 0 ;; esac
    return 1
}
# 依次尝试各上传通道，成功打印 URL 返回 0
upload_bundle() {
    _ub_f=$1
    _ub_url=""
    _ub_custom=$(conf_get SEND_URL "")
    if [ -n "$_ub_custom" ]; then
        _ub_r=$(post_raw "$_ub_f" "$_ub_custom")
        case "$_ub_r" in
            http://*|https://*) printf '%s' "$_ub_r"; return 0 ;;
            "") ;;
            *) echo "自定义接口返回：$(printf '%s' "$_ub_r" | head -n 3)" >&2; return 0 ;;
        esac
    fi
    # paste.rs：raw POST，返回 URL
    _ub_url=$(post_raw "$_ub_f" "https://paste.rs/" | tr -d '\r\n')
    case "$_ub_url" in
        https://paste.rs/*) printf '%s' "$_ub_url"; return 0 ;;
    esac
    # termbin
    _ub_url=$(termbin_put "$_ub_f")
    case "$_ub_url" in
        http://*|https://*) printf '%s' "$_ub_url"; return 0 ;;
    esac
    # dpaste / 0x0.st 用 curl 表单
    if command -v curl >/dev/null 2>&1; then
        _ub_url=$(curl -sS -k --max-time 15 -F "content=<$1" "https://dpaste.com/api/v2/" 2>/dev/null | tr -d '\r\n')
        case "$_ub_url" in
            https://dpaste.com/*) printf '%s' "$_ub_url"; return 0 ;;
        esac
        _ub_url=$(curl -sS -k --max-time 15 -F "file=@$1" "https://0x0.st" 2>/dev/null | tr -d '\r\n')
        case "$_ub_url" in
            https://0x0.st/*|http://0x0.st/*) printf '%s' "$_ub_url"; return 0 ;;
        esac
    fi
    return 1
}
send_bundle() {
    _sb_tmp="/data/local/tmp/x300s_diag.$$.txt"
    [ -d /data/local/tmp ] || _sb_tmp="$MBASE/x300s_diag.txt"
    build_bundle > "$_sb_tmp" 2>/dev/null || { echo "生成诊断包失败"; return 1; }
    _sb_url=$(upload_bundle "$_sb_tmp" 2>/dev/null)
    if [ -n "$_sb_url" ]; then
        printf '%s\n' "$_sb_url" > "$MBASE/x300s_charge.lasturl" 2>/dev/null
        echo "上传成功: $_sb_url"
        echo "把这个链接发我即可。"
        rm -f "$_sb_tmp" 2>/dev/null
        return 0
    fi
    # 上传失败：落盘到 Download 方便手动发送
    _sb_out=""
    for _sb_d in /storage/emulated/0/Download /sdcard/Download /sdcard; do
        if [ -d "$_sb_d" ]; then
            _sb_out="$_sb_d/x300s_diag_$(date '+%Y%m%d_%H%M%S').txt"
            cp -f "$_sb_tmp" "$_sb_out" 2>/dev/null && break
            _sb_out=""
        fi
    done
    [ -n "$_sb_out" ] || _sb_out="$_sb_tmp"
    echo "上传失败（可能没网、被墙，或系统没有 curl/wget/nc）"
    echo "诊断包已保存: $_sb_out"
    echo "直接把这个文件发我即可。"
    return 1
}

fmt_c() {
    case "$1" in ''|*[!0-9]*) echo "—" ;; *)
        echo "$(( $1 / 10 )).$(( $1 % 10 ))℃" ;;
    esac
}

check_range() { # $1=val $2=min $3=max
    isint "$1" && [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]
}

set_key() {
    _sk_k=$1
    _sk_v=$2
    case "$_sk_k" in
        MODE)
            case "$_sk_v" in 1|4|5|6|7) ;; *) echo "MODE 只能是 1/4/5/6/7"; return 1 ;; esac ;;
        PWR_W|SINK_PWR_W)
            check_range "$_sk_v" 15 90 || { echo "$_sk_k 需在 15~90"; return 1; } ;;
        LOW_PWR_W)
            check_range "$_sk_v" 5 30 || { echo "LOW_PWR_W 需在 5~30"; return 1; } ;;
        MAX_MA|SINK_MAX_MA)
            check_range "$_sk_v" 1000 26000 || { echo "$_sk_k 需在 1000~26000"; return 1; } ;;
        T1|T2|T3|SINK_T1|SINK_T2|SINK_T3)
            check_range "$_sk_v" 250 480 || { echo "温度需在 25.0~48.0℃"; return 1; } ;;
        RESUME_T|SINK_RESUME_T)
            check_range "$_sk_v" 250 450 || { echo "$_sk_k 需在 25.0~45.0℃"; return 1; } ;;
        HARD_T|SINK_HARD_T)
            check_range "$_sk_v" 320 500 || { echo "$_sk_k 需在 32.0~50.0℃"; return 1; } ;;
        SOC_LIMIT)
            if [ "$_sk_v" != "0" ]; then
                check_range "$_sk_v" 50 100 || { echo "SOC_LIMIT 只能是 0 或 50~100"; return 1; }
            fi ;;
        SOFT_START|TAIL_STEP|PRED_T|IC_GUARD)
            case "$_sk_v" in 0|1) ;; *) echo "$_sk_k 只能是 0 或 1"; return 1 ;; esac ;;
        SOFT_A)
            check_range "$_sk_v" 2000 20000 || { echo "SOFT_A 需在 2000~20000"; return 1; } ;;
        SOFT_T)
            check_range "$_sk_v" 0 120 || { echo "SOFT_T 需在 0~120"; return 1; } ;;
        IC_HARD_T)
            check_range "$_sk_v" 450 950 || { echo "IC_HARD_T 需在 45.0~95.0℃"; return 1; } ;;
        IC_RESUME_T)
            check_range "$_sk_v" 350 900 || { echo "IC_RESUME_T 需在 35.0~90.0℃"; return 1; } ;;
        SEND_URL)
            if [ -n "$_sk_v" ]; then
                case "$_sk_v" in
                    http://*|https://*) ;;
                    *) echo "SEND_URL 需为 http(s):// 开头，或留空清除"; return 1 ;;
                esac
                case "$_sk_v" in *" "*|*"'"*|*'"'*|*'`'*|*'$'*|*';'*|*'&'*|*'|'*)
                    echo "SEND_URL 不能包含空格或 shell 特殊字符"; return 1 ;;
                esac
            fi ;;
        *)
            echo "不支持的键：$_sk_k（可用：MODE PWR_W LOW_PWR_W MAX_MA T1 T2 T3 HARD_T RESUME_T SOC_LIMIT SINK_PWR_W SINK_MAX_MA SINK_T1 SINK_T2 SINK_T3 SINK_HARD_T SINK_RESUME_T SOFT_START SOFT_A SOFT_T TAIL_STEP PRED_T IC_GUARD IC_HARD_T IC_RESUME_T SEND_URL）"
            return 1 ;;
    esac
    conf_set "$_sk_k" "$_sk_v" || { echo "写入配置失败"; return 1; }
    echo "已设置 $_sk_k=$_sk_v（下一拍 3 秒内生效）"
    return 0
}

CMD=$1
shift 2>/dev/null

case "$CMD" in
    start) start_daemon ;;
    watch) start_watch ;;
    stop) stop_daemon ;;
    status) status_show ;;
    dump) dump_kv ;;
    hist) hist_show ;;
    diag) diag_show ;;
    bundle) build_bundle ;;
    send) send_bundle ;;
    mode)
        V=${1:-}
        case "$V" in 1|4|5|6|7) ;; *) echo "mode 只能是 1(低温)/4(原厂)/5(无散热器)/6(自定义)/7(散热器满血)"; exit 1 ;; esac
        conf_set MODE "$V" && echo "已切换到模式 $V（下一拍 3 秒内生效）" ;;
    limit)
        V=${1:-}
        if [ "$V" != "0" ]; then check_range "$V" 50 100 || { echo "limit 只能是 0 或 50~100"; exit 1; }; fi
        conf_set SOC_LIMIT "$V" && echo "充电上限已设为 $V%（0=关闭）" ;;
    pwr)
        V=${1:-}
        check_range "$V" 15 90 || { echo "pwr 需在 15~90"; exit 1; }
        conf_set PWR_W "$V" && echo "功率上限已设为 ${V}W（无散热器/自定义档生效）" ;;
    set)
        [ -n "$1" ] && [ "$#" -ge 2 ] || { echo "用法: ctl.sh set KEY VALUE"; exit 1; }
        set_key "$1" "$2" || exit 1 ;;
    nodes)
        detect_nodes || { echo "找不到电池节点"; exit 1; }
        echo "电池目录: $N_BAT"
        echo "温度源  : $N_TEMP_SRC"
        echo "限流通道: $N_LIM_KIND  path=$N_LIM_PATH unit=$N_LIM_UNIT 原值=$N_LIM_ORIG"
        echo "停充通道: $N_STOP_KIND  path=$N_STOP_PATH"
        echo "插电信号: ${N_ONLINE:-（无 online 节点，用 status 判断）}"
        ;;
    release)
        stop_daemon ;;
    log)
        N=${1:-40}
        isint "$N" || N=40
        [ -f "$LOG" ] && tail -n "$N" "$LOG" || echo "暂无日志"
        ;;
    ""|-h|help|--help) use_help ;;
    *) use_help; exit 1 ;;
esac
exit $?
