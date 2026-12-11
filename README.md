# Coilfish Teletine 麦克脆片（代号 omi）

> 2026-12-11 定名：**Teletine** = tele + saltine（苏打饼干），和相机 Teletoast（tele + toast）成对：一个看、一个听。中文名「麦克脆片」，对应 Teletoast 的「焦片相机」。项目文件夹和代码仍叫 omi。

随身戴的录音吊坠：按住按键或说「欧米欧米」，电脑上的本地 AI 把话整理成**任务 / 记录 / 备忘**，自动记日记，日历里每天留下一圈。
硬件是 Seeed XIAO nRF52840 Sense（Omi DevKit 1 同款）+ 160 mAh 电池，全部本地运行（Whisper、Qwen3 / LM Studio、CAM++ 声纹）。

2026-12-10 起这个项目的所有东西都放在这里（原来的 `05-年轮吊坠`、`06-吊坠固件`、`voice-habit-journal` 都并进来了）。

## 目录

| 位置 | 内容 | 状态 |
|---|---|---|
| [client/](client/) | 电脑客户端 + 本地网页 http://localhost:8765 。双击 `run.bat` 启动 | 在用 |
| [firmware/omi_devkit_softoff/](firmware/omi_devkit_softoff/) | 当前固件：官方 Omi DevKit 2 配置去掉扩展板 + 软件开关机 + 按住说话 + LED 不常亮。`build.bat` 编译，`flash.ps1` 刷机 | 在用 |
| [firmware/third_party/omi/](firmware/third_party/omi/) | Omi 官方固件源码（稀疏克隆，只读） | 参考 |
| [hardware/enclosure/pendant_v3/](hardware/enclosure/pendant_v3/) | 当前外壳 v3：薄壁、燕尾滑盖、主板托柱；`外壳v3-正面布局.png` | 待按实物改 v4（加按键、磁铁） |
| [docs/开发记录.md](docs/开发记录.md) | 固件和客户端的完整说明、踩坑记录、以后再做 | |
| [docs/方案.md](docs/方案.md) | 最初的全本地方案 | |
| `docs/示例-日历视图.jpg` | 日历视图示例图 | |

## 旧版（legacy）

| 位置 | 是什么 |
|---|---|
| `firmware/legacy/step1_power_toggle/` | 第一步：Arduino 版软件开关机（GPREGRET2 方案，在这块板上不行） |
| `firmware/legacy/official-uf2/` | 官方 Friend 1.0.4 固件和 bootloader 0.9.0 的 uf2，想刷回官方固件时用 |
| `hardware/enclosure/legacy/pendant_v1_rings/` | 外壳 v1：年轮纹（觉得丑，弃用） |
| `hardware/enclosure/legacy/pendant_v2_dots/` | 外壳 v2：Teletoast 同款 Bayer 网点 |
| `hardware/enclosure/legacy/magnetic_base_v0/` | 最早的 Omi 磁吸底座原型（55.3 × 38.8 mm，和 Remy 背对背） |
| `legacy/omi-ble-test/` | 最早测试蓝牙时装的 bleak 库 |

## 现在的状态（2026-12-10）

- 固件：软件开关机真机通过；按住说话和「运行时 LED 不亮」已刷入，按键焊好后待真机验证
- 客户端：按停顿切句、唤醒词复核、指令窗口、前后文合并、声纹、被动整理、编辑、日历都已完成
- 外壳：等实测尺寸（开关、磁铁、电池厚度）后出 v4

版本习惯：当前版放在不带 legacy 的目录里，旧版挪进同级的 `legacy/`，文件夹名带版本号。
