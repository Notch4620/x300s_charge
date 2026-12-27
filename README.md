# X300s 充电管家

只为 **vivo X300s（V2548A，天玑 9500，7100mAh，90W）** 写的 KernelSU 充电模块。纯运行期写 sysfs 节点，不碰分区；退出/卸载/被杀后自动还原原厂值。

## 安装
1. KernelSU 管理器 → 模块 → 安装 → 选本仓库 Releases 里的 `x300s_charge_vX.Y.Z.zip`
2. 重启（建议 soft-reboot）或 `su -c 'sh /data/adb/modules/x300s_charge/ctl.sh start'`
3. 已装旧版「iQOO 充电管理」请先卸载（模块检测到旧守护会自动让位）

装好后模块自带 `updateJson`，以后在 KernelSU 管理器里直接检查更新即可。

## 两个主模式（WebUI 一键切）
| 模式 | 功率 | 温度墙 |
|---|---|---|
| 5 无散热器（默认） | 40W | ≥38/40/42℃ → 85/65/45%，≥45℃ 停充，≤37℃ 恢复 |
| 7 散热器满血 | 90W（26A 封顶） | ≥41/43/44℃ → 85/65/45%，≥45℃ 停充，≤38℃ 恢复 |

另有 1 低温 15W、6 自定义、4 原厂；单次充电上限默认 80%（可改 0 或 50~100）。

## WebUI（v2.0.0 起自动适配多种管理器）
- 执行桥自动探测：遍历 KernelSU / KernelSU Next / SukiSU 的 `window.ksu`、WebUI X 的 `$webui/$webuiX/webuiX/WebUIBridge/webui`、MMRL `$mmrl`、APatch、Magisk 等 10 个对象 × 3 种调用签名，逐个用 `echo X3OK` 探测通过才用；顶部显示"执行桥：xx · styleN"，探不到会在红色横幅明确提示并在「诊断」里给出探测记录
- 模式卡片、实时状态（含 IC 温度 / 尾段档 / 策略介入标记）、双 Y 轴功率曲线（实时/平均/峰值/温度，可点图例开关、点曲线测点）、极值统计
- 快速调参：充电上限、无散热器功率、满血功率、满血温度墙
- 进阶策略开关：插线软启动 / SOC 尾段阶梯 / 预测式温控 / 充电 IC 温度护栏
- 守护启停/重启/日志/诊断/发送日志（带超时；上传成功明确显示链接，失败显示原因与手机保存路径）

## v2.0.0 参照 ChargeBoost 的策略与功能
- **看门狗自愈**（`watch.sh`）：开机与守护一起拉起，每 20 秒确认守护存活，被杀自动重启；手动「停止并还原」写 `stopped` 标记后看门狗退出
- **插线软启动**（默认关）：插电前 `SOFT_T` 秒电流压到 `SOFT_A`（默认 10s / 6A），站稳握手再拉满
- **SOC 尾段阶梯**（默认开，仅无散热器/自定义档）：70/74/78% 后逐级 80/60/40%，满血档不生效
- **预测式温控**（默认开）：按最近温升斜率提前一拍降档（只降不升，不放宽阈值）
- **充电 IC 温度护栏**（默认开，探测到 IC 热区才启用）：≥`IC_HARD_T`（默认 65.0℃）停充，≤`IC_RESUME_T`（默认 58.0℃）恢复
- **心跳日志**：充电时每 60 秒一行完整状态；日志 256KB 轮转保留 1000 行
- WebUI 顶部执行桥显示、所有命令超时控制、诊断包含 WebUI 桥接信息

## 命令行
```
sh /data/adb/modules/x300s_charge/ctl.sh status|nodes|diag|dump|hist|bundle|send
sh /data/adb/modules/x300s_charge/ctl.sh mode 5|7|1|6|4
sh /data/adb/modules/x300s_charge/ctl.sh pwr 40
sh /data/adb/modules/x300s_charge/ctl.sh limit 80
sh /data/adb/modules/x300s_charge/ctl.sh set <KEY> <VALUE>
sh /data/adb/modules/x300s_charge/ctl.sh start|stop|watch|release|log [n]
```
配置：`/data/adb/x300s_charge.conf`（3 秒内生效）

## 注意
- 满血 90W 是原厂标称峰值，实际到不到取决于充电器/线材/散热/温度。
- 不做温度伪装、不停系统温控、不改分区。
- 卸载自动停守护并还原节点。
