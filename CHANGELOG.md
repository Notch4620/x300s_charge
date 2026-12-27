# 更新日志 · X300s 充电管家

## v2.0.0
参照 ChargeBoost v2.8.3（奶娃版）优化：
- **修复"一直显示守护未运行 / 实时状态空白 / 发送日志无链接"**：WebUI 重写 root 执行桥——遍历 `window.ksu` / `$webui` / `$webuiX` / `webuiX` / `WebUIBridge` / `webui` / `$mmrl` / `apatch` / `kernelsu` / `magisk` × 3 种 exec 签名，用 `echo X3OK` 逐个探测；顶部显示"执行桥：名称 · styleN"，失败给红色横幅与诊断记录；所有命令加超时
- 新增看门狗 `watch.sh`：开机与守护同启，每 20 秒巡检，守护被杀自动拉起；手动停止写 `stopped` 标记并退出看门狗
- 新增进阶策略（WebUI 可开关）：插线软启动、SOC 尾段阶梯（无散热器/自定义档 70/74/78% → 80/60/40%）、预测式温控（温升斜率提前一拍降档，只降不升）、充电 IC 温度护栏（自动探测 IC 热区，≥65℃ 停充 / ≤58℃ 恢复，默认开）
- 心跳日志：充电时每 60 秒一行；日志轮转放宽到 256KB / 1000 行
- 新配置键：`SOFT_START SOFT_A SOFT_T TAIL_STEP PRED_T IC_GUARD IC_HARD_T IC_RESUME_T`
- `ctl.sh` 新增 `watch` 子命令；`dump`/`diag` 输出新策略与 IC 温度；`set` 支持新键校验

## v1.3.2
- 修复旧版 iQOO 守护误判：只有进程命令行确实含 `iqoo`（且不是本模块）才让位，不再被其他模块的 `daemon.sh` 误吓退
- WebUI 启动守护：依次尝试 setsid → nohup → 裸后台，逐步确认是否真活；失败时把 stderr 存到 `/data/adb/x300s_charge.start.err` 并展示最近日志与语法检查
- WebUI 命令回显兼容 errno/code/exitCode/stdout/output；`act()` 失败判定不再只看退出码，失败时直接显示命令原文
- 发送日志：成功时 toast + 日志框都显示完整链接（并尝试复制到剪贴板）；失败时明确显示原因与手机落盘路径，不再"显示已上传却没有链接"
- `ctl.sh diag` 增强：daemon.sh 语法检查、上次启动 stderr、守护未运行时自动前台试跑 1 拍并输出退出码

## v1.3.1
- 模块内加入 `updateJson`：KernelSU 管理器里可直接检查并下载更新
- 功能同 v1.3.0：无散热器(40W) / 散热器满血(90W) 双模式、45℃ 硬停墙、80% 充电上限
- WebUI：双 Y 轴功率曲线（实时绿 / 平均蓝 / 峰值橙 / 温度红）、点选读数、极值统计
- WebUI「发送日志」/ `ctl.sh send`：诊断包上传返回链接，失败落盘 Download

## v1.3.0
- 充电曲线参考 ChargeBoost：双 Y 轴、图例开关、峰/均/实时读数、总能量、时长、温度、电量变化
- 新增远程发送日志（paste.rs / termbin / dpaste / 0x0.st / 自定义 SEND_URL）

## v1.2.0
- 新增功率曲线（实时/平均/峰值）与守护诊断（`ctl.sh diag`、未运行提示、诊断按钮）

## v1.1.0
- 新增两套主模式：5 无散热器（40W 原厂温度墙）、7 散热器满血（90W / 26A 封顶，45℃ 硬停）
- 新增 KernelSU WebUI

## v1.0.0
- 首发：运行时探测 sysfs 节点 + 回读校验，温度阶梯降流、45℃ 硬停、80% 上限，退出/卸载/被杀自动还原
