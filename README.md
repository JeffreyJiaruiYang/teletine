# Coilfish Teletine · 一代「饼干」开源仓库

> **产品家族命名**
> - **饼干（Biscuit）**：一代无马达磁力推牌录音吊坠（**本开源仓库主体**）
> - **威化（Wafer）**：二代线性马达 + 3D 霍尔触觉研发线（本地独立存放于 `wafer/`，不混入一代开源代码）
> - **吐司（Teletoast）**：配套复古焦片相机（`tele + toast`），和 **Teletine**（`tele + saltine` 苏打饼干）一听一看成对

随身佩戴的离线 AI 录音吊坠 + 磁力推牌：基于 **Seeed XIAO nRF52840 Sense**（160–200 mAh 锂电池、板载 PDM 麦克风、6 轴 IMU），搭配 **100% 离线安卓 App**（Silero VAD + SenseVoice-Small int8 + CAM++ 声纹 + Google AICore 端侧总结），录音留在手机里，自动整理成日常记录与日历年轮。

> **⚠️ 硬件/音频关键结论（2026-12-12 实测闭环）**：详见 **[AUDIO_NOISE_DIAGNOSTIC.md](AUDIO_NOISE_DIAGNOSTIC.md)**。通过纯电池 F1–F8 原始 PCM 矩阵已确认 XIAO 板载麦周期性「哒哒哒」杂音源于蓝牙瞬时电流经共享电源/地线耦合，并锁定了 XIAO 过渡期最优固件参数（`0 dBm / DCDC ON / 100 ms / S0S1`）与下一代自研 PCB 独立低噪声麦供电方案。

---

## 仓库目录（一代饼干）

| 路径 | 内容 | 状态 |
|---|---|---|
| [app/](app/) | **离线安卓 App（Flutter）**：100% 端侧语音识别（`sherpa_onnx` + SenseVoice-Small int8 + Silero VAD + CAM++ + GTCRN + CED-Tiny）+ AICore 总结 + 日历年轮 + 推牌交互 | 在用 |
| [firmware/omi_devkit_softoff/](firmware/omi_devkit_softoff/) | **一代饼干固件（Zephyr / NCS）**：基于 Omi DevKit 固件，加入软件开关机（按 RST 开关）、100 Hz 6 轴 IMU 推牌检测、按住说话与单色低功耗呼吸灯（见 [docs/指示灯设计规范.md](docs/指示灯设计规范.md)）。`build.bat` 编译，`flash.ps1` 刷机 | 在用 |
| [hardware/enclosure/magnetic_clip_v13/](hardware/enclosure/magnetic_clip_v13/) | **一代饼干 3D 打印外壳（v13）**：[鱼骨夹心饼干预览](hardware/enclosure/magnetic_clip_v13/preview.png) · [CadQuery 构建脚本](hardware/enclosure/magnetic_clip_v13/build.py) · 两种电池尺寸的装配说明 | 在用 |
| [client/](client/) | **电脑端伴侣工具（Python，可选）**：蓝牙收音 + 本地网页 `http://localhost:8765`（支持 SenseVoice / Qwen3-ASR / Whisper + 本地 LLM） | 可选 |
| [docs/](docs/) | 开发记录、指示灯设计规范、实机底噪与合包实验报告、产品笔记 | 持续更新 |

> 注：第三方参考 3D 模型（如 `XIAO-nRF52840 v15.step`）未提交至本仓库，获取链接见 [hardware/enclosure/reference/README.md](hardware/enclosure/reference/README.md)。

---

## 开源许可与版权说明

- **代码、固件修改与脚本**：[Apache License 2.0](LICENSE)（上游 Omi 固件保留 MIT 许可，详见 [firmware/omi_devkit_softoff/LICENSE](firmware/omi_devkit_softoff/LICENSE)）。
- **3D 打印外壳脚本（`hardware/enclosure/`）**：Apache-2.0 / **CC BY 4.0** 双许可。
- **原创手绘美术与品牌资产**：作者亲手绘制的猫猫形象（`app/assets/images/mascot_cat.png`、`app/assets/images/cat/*`）、原创搭档插画（`app/assets/companions/*`）及 `Teletine / Coilfish / Teletoast` 品牌标识 **保留所有权利（All Rights Reserved）**，允许在个人构建与学习本项目时保留使用，未经书面授权不得提取用于商业产品或周边分发。
- **第三方开源组件、字体、离线模型与 SDK 声明**：完整清单见 **[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)**。
