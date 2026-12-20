# Coilfish Teletine · 饼干 Biscuit

随身录音吊坠，也是一块可以在衣料两侧滑动的磁力推牌。手机端在本地完成语音识别、说话人区分和记录整理，录音留在手机里。

[外壳与装配](hardware/enclosure/README.md) · [安卓应用](app/) · [固件](firmware/omi_devkit_softoff/) · [下载](https://github.com/JeffreyJiaruiYang/teletine/releases) · [非商业许可](LICENSE)

[![Magnetic Clip 1.1.2 的 C1 四瓣花顶盖、夹心侧面和衣服片](hardware/enclosure/magnetic_clip/small.png)](hardware/enclosure/magnetic_clip/preview.png)

**Magnetic Clip 1.1.2**　主机和衣服片隔着衣料吸合。两面都压入 0.2 mm 深的四瓣花与鱼骨纹，合体厚度保持 14 mm。点击渲染图查看大图。

## 选哪款外壳

| [Taggie · 无磁项链](hardware/enclosure/taggie/装配说明.md) | [Magnetic Debug · 磁吸调试](hardware/enclosure/magnetic_debug/装配说明.md) |
|:---:|:---:|
| [![Taggie 正面、挂环和底壳](hardware/enclosure/taggie/small.png)](hardware/enclosure/taggie/preview.png) | [![Debug 正面、接口与底壳加强筋](hardware/enclosure/magnetic_debug/small.png)](hardware/enclosure/magnetic_debug/preview.png) |

| 型号与装配说明 | 主机厚度 | 加衣服片 | 结构与用途 |
|---|---:|---:|---|
| [Magnetic Clip 1.1.2](hardware/enclosure/magnetic_clip/装配说明.md) | 10.4 mm | 14.0 mm | 磁铁封入底壳，取消可拆中框。适合夹在衣服上推滑，可沿用 1.1.1 底壳和 A 组衣服片。 |
| [Taggie 1.1.1](hardware/enclosure/taggie/装配说明.md) | 8.0 mm | 无 | 长方挂孔穿环，适合挂绳佩戴。只打印上下壳，无需暂停放磁铁。 |
| [Magnetic Debug 1.1.1](hardware/enclosure/magnetic_debug/装配说明.md) | 9.8 mm | 13.4 mm | 可拆中框，方便对比 A/B 两种磁铁间距。**仅用假电池无电试装**，底壳受压时中框有翘起风险。 |

厚度不含衣料或挂环。图片为模型渲染，当前版本尚未完成实物验证。[查看完整尺寸、版本规则和构建方法](hardware/enclosure/README.md)。

## 硬件与供电

- **主板**　Seeed Studio XIAO nRF52840 Sense，使用板载 PDM 麦克风、六轴 IMU 和 USB-C 接口。
- **电池**　项目选用 502025 锂电池（200 mAh）。带保护板按 20 × 27 × 5 mm 试装，选购前核对实际包胶和引线尺寸。
- **按键**　没有独立电源开关。顶盖圆钮用于复位（RST），固件软关机后电池仍与主板相连。

<details>
<summary>产品家族与音频测试记录</summary>

> **产品家族命名**
> - **饼干（Biscuit）**：一代无马达磁力推牌录音吊坠（**本 Source-Available 公开仓库主体，支持个人免费 DIY 与魔改 · 非商用**）
> - **威化（Wafer）**：二代线性马达 + 3D 霍尔触觉研发线（本地独立存放于 `wafer/`，不混入一代公开代码）
> - **吐司（Teletoast）**：配套复古焦片相机（`tele + toast`），和 **Teletine**（`tele + saltine` 苏打饼干）一听一看成对

> **⚠️ 硬件/音频关键结论（2026-12-12 实测闭环）**：详见 **[AUDIO_NOISE_DIAGNOSTIC.md](AUDIO_NOISE_DIAGNOSTIC.md)**。通过纯电池 F1–F8 原始 PCM 矩阵已确认 XIAO 板载麦周期性「哒哒哒」杂音源于蓝牙瞬时电流经共享电源/地线耦合，并锁定了 XIAO 过渡期最优固件参数（`0 dBm / DCDC ON / 100 ms / S0S1`）与下一代自研 PCB 独立低噪声麦供电方案。

</details>

---

## 📦 直接下载成品（免编译：3D 打印 STL / 加密固件 / 安卓离线 APK）

[GitHub Releases](https://github.com/JeffreyJiaruiYang/teletine/releases) 提供已发布的成品。当前外壳目录保存参数化源码和预览，打印前请核对版本。

- **旧版 v13 外壳 STL 包**：`teletine-v13-biscuit-502025-print.zip`（含 `lid.stl` / `tray.stl` / `clothing_plate.stl` / `rst.stl` + `装配说明.md`，直接切片打印）。[当前三款外壳](hardware/enclosure/)使用连片式复位键，无需单独打印 rst.stl。
- **加密固件（双击 RST 拖进 `XIAO-SENSE` 即可）**：`omi_devkit1_softoff.uf2`（含低功耗状态呼吸灯、BLE 加密与单机主解绑）
- **独立离线安卓 App**：`teletine-v1.0.0-arm64-v8a.apk`

---

## 仓库目录（一代饼干）

| 路径 | 内容 | 状态 |
|---|---|---|
| [app/](app/) | **离线安卓 App（Flutter）**：100% 端侧语音识别（`sherpa_onnx` + SenseVoice-Small int8 + Silero VAD + CAM++ + GTCRN + CED-Tiny）+ AICore 总结 + 日历年轮 + 推牌交互 + BLE 加密配对与一键解绑 | 在用 |
| [firmware/omi_devkit_softoff/](firmware/omi_devkit_softoff/) | **一代饼干固件（Zephyr / NCS）**：基于 Omi DevKit 2，加入 **BLE LE Secure Connections 加密 + 单机主解绑（双向兼容余音 iOS App）**、软件开关机（`0xF3000` 独立闪存隔离）、TB1 自适应音频合包、100 Hz 六轴 IMU 推牌检测、PTT 按住说话与单色低功耗状态呼吸灯 | 在用 |
| [hardware/enclosure/](hardware/enclosure/) | [Taggie 无磁项链](hardware/enclosure/taggie/装配说明.md) · [可换中框调试版](hardware/enclosure/magnetic_debug/装配说明.md) · [14 mm 一体磁吸版](hardware/enclosure/magnetic_clip/装配说明.md) | 在用 |
| [client/](client/) | **电脑端伴侣工具（Python，可选）**：蓝牙收音 + 本地网页 `http://localhost:8765`（支持 SenseVoice / Qwen3-ASR / Whisper + 本地 LLM） | 可选 |
| [docs/](docs/) | 开发记录、指示灯设计规范、实机底噪与合包实验报告、产品笔记 | 持续更新 |

> 注：第三方参考 3D 模型（如 `XIAO-nRF52840 v15.step`）未提交至本仓库，获取链接见 [hardware/enclosure/reference/README.md](hardware/enclosure/reference/README.md)。

---

## 开放许可与社区政策（欢迎个人复刻、二创与贡献 · 禁止盗卖整机）

本项目采用 **三层分类许可 + 创作者豁免白名单 + 双向非独占 CLA**，详细法律文本见 **[LICENSE](LICENSE)**、**[CLA.md](CLA.md)** 与 **[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)**：

| 范围 | 许可证 | 说明 |
|---|---|---|
| **核心代码、固件修改、离线 App、客户端** | [**PolyForm Noncommercial 1.0.0**](https://polyformproject.org/licenses/noncommercial/1.0.0/) | 免费使用、复制、修改与非商业分发；保留官方商业授权权利（上游 Omi 固件原文件保持 MIT，见 [firmware/omi_devkit_softoff/LICENSE](firmware/omi_devkit_softoff/LICENSE)） |
| **3D 外壳、硬件设计、猫猫与搭档角色、美术、文档** | [**CC BY-NC 4.0**](https://creativecommons.org/licenses/by-nc/4.0/) | 允许复制、修改、同人二创及非商业分享，要求署名，不强制衍生作品采用相同协议 |
| **SDK、API、扩展模块开发工具**（`sdk/` 或显式标注 MIT 的文件） | [**MIT License**](https://opensource.org/licenses/MIT) | 允许自由开发、集成、修改及商业销售，保留版权和许可声明 |

### 社区与创作者行为白名单（附加许可豁免）

| 行为 | 政策 |
|---|---|
| 视频广告收益 | ✅ 允许 |
| 直播打赏 | ✅ 允许 |
| 视频商业赞助 | ✅ 允许 |
| 同人创作 | ✅ 允许 |
| 免费分享角色素材及二创 | ✅ 允许 |
| 其他非商业开源项目引用角色 | ✅ 允许（保留原许可与署名） |
| 独立原创模块 / 配件销售 | ✅ 允许 |
| 帮朋友制作设备，仅收取实际材料成本 | ✅ 允许 |
| 企业赞助项目开发 | ✅ 允许 |
| 学校教学、展览、研究 | ✅ 允许 |
| 直接复制整机或预制套件销售 | ❌ 需要商业授权 |
| 使用核心代码开发商业产品 | ❌ 需要商业授权 |
| 直接销售角色、设计及素材 | ❌ 需要商业授权 |

> **贡献代码（PR）**：提交 PR 须同意 **[CLA.md](CLA.md)** —— 贡献者**完整保留自己代码的版权与商业化权利**，同时授予 Teletine 官方非独占的使用与商业化许可（且仅限于实际提交的内容，不波及贡献者其他独立作品）。
> **商标说明**：`Teletine / Coilfish / Teletoast / 麦克脆片` 品牌名与官方标识不得用于冒充官方或暗示官方背书。
> **作者与商业授权联系**：Jeffrey Yang — <jeffreyjr@vt.edu>
