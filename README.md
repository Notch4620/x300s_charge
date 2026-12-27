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

## WebUI
- 模式卡片、实时状态、双 Y 轴功率曲线（实时/平均/峰值/温度，可点图例开关、点曲线测点）、极值统计
- 快速调参：充电上限、无散热器功率、满血功率、满血温度墙
- 守护启停/重启/日志/诊断/发送日志

## 命令行
```
sh /data/adb/modules/x300s_charge/ctl.sh status|nodes|diag|dump|hist|bundle|send
sh /data/adb/modules/x300s_charge/ctl.sh mode 5|7|1|6|4
sh /data/adb/modules/x300s_charge/ctl.sh pwr 40
sh /data/adb/modules/x300s_charge/ctl.sh limit 80
sh /data/adb/modules/x300s_charge/ctl.sh set <KEY> <VALUE>
sh /data/adb/modules/x300s_charge/ctl.sh start|stop|release|log [n]
```
配置：`/data/adb/x300s_charge.conf`（3 秒内生效）

## 注意
- 满血 90W 是原厂标称峰值，实际到不到取决于充电器/线材/散热/温度。
- 不做温度伪装、不停系统温控、不改分区。
- 卸载自动停守护并还原节点。
