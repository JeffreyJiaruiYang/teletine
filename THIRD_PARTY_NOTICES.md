# Third-Party Notices & Licenses

This repository (Teletine Gen-1 **Biscuit / 饼干**) builds upon and depends on the following third-party open-source projects, models, fonts, and SDKs. All third-party copyrights and licenses belong to their respective owners.

---

## 1. Firmware (`firmware/omi_devkit_softoff/`)

| Component | Source / Author | License | Notes |
|---|---|---|---|
| **Omi DevKit Firmware** | Based Hardware Contributors (`BasedHardware/omi`) | **MIT** | Base firmware architecture; see `firmware/omi_devkit_softoff/LICENSE` |
| **Yuyin BLE Security & Owner-Binding (`teletine_sec.c/h`)** | Mingyang (`leemingynng-create/yuyin`, © 2026) | **MIT** | BLE LE Secure Connections encryption, single-owner binding, and software unbind protocol (`5975796E`) adapted for Teletine |
| **Battery Driver (`battery.c/h`)** | Marcus Alexander Tjomsaas (2024) | **Apache-2.0** | Retains original Apache-2.0 header in `src/lib/battery/` |
| **Opus Audio Codec 1.2.1** | Xiph.Org Foundation, Skype Limited, Google Inc., CSIRO, Parrot, Mark Borgerding | **BSD-3-Clause** | Vendored in `src/lib/opus-1.2.1/` with original headers intact |
| **Zephyr RTOS** | Linux Foundation / Zephyr Project | **Apache-2.0** | Build-time SDK dependency (not vendored in repo) |
| **Nordic nRF Connect SDK & SoftDevice Controller** | Nordic Semiconductor ASA | **Nordic 5-Clause License** | Build-time SDK dependency; compiled `.uf2` binaries are permitted for use solely on Nordic Semiconductor ICs |

---

## 2. Offline Android App (`app/`)

### Dart / Flutter Packages (`app/pubspec.yaml`)
- **`sherpa_onnx`** (k2-fsa) — **Apache-2.0**
- **`dynamic_color`** (Material Foundation) — **Apache-2.0**
- **`opus_codec`**, **`opus_codec_dart`** — **BSD-2-Clause** (wraps **libopus**, **BSD-3-Clause**)
- **`sqflite`** — **BSD-2-Clause**
- **`flutter_reactive_ble`**, **`flutter_local_notifications`**, **`http`**, **`path`**, **`path_provider`**, **`shared_preferences`** — **BSD-3-Clause**
- **`flutter_foreground_task`**, **`permission_handler`**, **`archive`**, **`flutter_svg`**, **`audioplayers`** — **MIT**

### Bundled Assets (`app/assets/`)
| Asset | Source / Author | License | Notes |
|---|---|---|---|
| **GTCRN Speech Denoiser (`gtcrn_simple.onnx`)** | `Xiaobin-Rong/gtcrn` (via `k2-fsa/sherpa-onnx`) | **MIT** | Bundled for optional clean playback denoising |
| **CED-Tiny Audio Tagging Weights (`ced-tiny/model.int8.onnx`)** | Xiaomi Corporation (`mispeech/ced-tiny`, via `sherpa-onnx`) | **Apache-2.0** | Pre-trained model weights only (no GPL training code included) |
| **Google Blobmoji (`assets/blobmoji/*.svg`)** | Google Noto Color Emoji / Blobmoji | **Apache-2.0** | Used for sound-event & emotion badges |
| **Courier Prime**, **IM Fell English**, **Libre Caslon Text** | Google Fonts / respective designers | **SIL OFL 1.1** | Full license texts included in `app/assets/fonts/OFL-*.txt` |

### Proprietary Android SDK Dependency (Not Vendored)
- **Google ML Kit GenAI Prompt API (`com.google.mlkit:genai-prompt`)** — Governed by the **Google APIs Terms of Service** and **ML Kit GenAI API Additional Terms of Service** (closed-source Maven dependency fetched by Gradle at build time for on-device Gemini Nano / AICore summarization). Not open-source software; users building or distributing APKs with this dependency must comply with Google's terms.

---

## 3. On-Device AI Models Downloaded at Runtime (Not Stored in Git)

The Android app loads the following models. All files come only from the official GitHub releases of `k2-fsa/sherpa-onnx`; the exact download URL, file size and SHA-256 of every file are pinned in `app/assets/model_manifest.json`, and the app refuses to load any file that does not match. `app/tools/fetch_models.py` downloads and verifies them from the same manifest:

| Model | Source | License | Notes |
|---|---|---|---|
| **Silero VAD (`silero_vad.onnx`)** | `snakers4/silero-vad` | **MIT** | Voice Activity Detection |
| **SenseVoiceSmall int8 (`sense-voice-official/model.int8.onnx`)** | Alibaba FunAudioLLM / FunASR (`FunAudioLLM/SenseVoice`, official `iic/SenseVoiceSmall` weights), converted to ONNX int8 by `k2-fsa/sherpa-onnx` (`sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17`) | **FunASR Model Open Source License Agreement v1.1** | Code is MIT; weights follow the model license. Attribution: "SenseVoiceSmall by FunASR/FunAudioLLM", model name retained. A copy of the v1.1 text ships in `app/assets/licenses/FUNASR_MODEL_LICENSE.txt` and is shown in the app's license page. The earlier Cantonese fine-tune (ASLP-lab WSYue-ASR, `…-int8-2025-09-09`) is no longer used. |
| **3D-Speaker ERes2Net (`eres2net_base_zh.onnx`)** | Alibaba DAMO Academy (`modelscope/3D-Speaker`, `iic/speech_eres2net_base_sv_zh-cn_3dspeaker_16k`, via `sherpa-onnx`) | **Apache-2.0** | Speaker verification (voiceprint), preferred when present |
| **Pyannote segmentation-3.0 (`pyannote-segmentation-3-0/model.onnx`)** | CNRS / pyannote (`pyannote/segmentation-3.0`, via `sherpa-onnx`) | **MIT** | Optional speaker diarization (who spoke when) |

---

## 4. Desktop Companion Client (`client/`, Optional)

- **`bleak`**, **`faster-whisper`** — **MIT**
- **`sherpa-onnx`**, **`onnxruntime`**, **`Qwen3-ASR`** (Alibaba Qwen) — **Apache-2.0**
- **`numpy`**, **`opuslib`** — **BSD-3-Clause**

---

## 5. 3D CAD Tooling (`hardware/enclosure/`)

- **CadQuery** — **Apache-2.0** (used to generate STL/STEP meshes from `build.py`).
- Third-party hardware reference CAD (`XIAO-nRF52840 v15.step`) is excluded via `.gitignore`; see `hardware/enclosure/reference/README.md` for official download links.
