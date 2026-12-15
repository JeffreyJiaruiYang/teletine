@echo off
setlocal
rem Optional machine-specific overrides (gitignored): set ANDROID_HOME or ADB
if exist "%~dp0local_env.bat" call "%~dp0local_env.bat"
if not defined ADB (
    if defined ANDROID_HOME (
        set "ADB=%ANDROID_HOME%\platform-tools\adb.exe"
    ) else (
        set "ADB=adb"
    )
)

set "DEST=/sdcard/Android/data/com.coilfish.otolith_ring/files/models"
if not defined MODEL_SRC set "MODEL_SRC=%~dp0..\client\models"

echo [Teletine] Checking ADB device...
"%ADB%" devices
echo.
echo [Teletine] Creating target folders on phone...
"%ADB%" shell mkdir -p "%DEST%/sense-voice"

if exist "%MODEL_SRC%\sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09\model.int8.onnx" (
    echo [Teletine] Pushing SenseVoice model.int8.onnx (~228 MB)...
    "%ADB%" push "%MODEL_SRC%\sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09\model.int8.onnx" "%DEST%/sense-voice/model.int8.onnx"
    "%ADB%" push "%MODEL_SRC%\sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09\tokens.txt" "%DEST%/sense-voice/tokens.txt"
) else (
    echo [WARN] SenseVoice model not found in %MODEL_SRC%
)

if exist "%MODEL_SRC%\eres2net_base_zh.onnx" (
    echo [Teletine] Pushing ERes2Net speaker model (~38 MB)...
    "%ADB%" push "%MODEL_SRC%\eres2net_base_zh.onnx" "%DEST%/eres2net_base_zh.onnx"
) else if exist "%MODEL_SRC%\campplus_zh.onnx" (
    echo [Teletine] Pushing CAM++ speaker model (~28 MB)...
    "%ADB%" push "%MODEL_SRC%\campplus_zh.onnx" "%DEST%/campplus_zh.onnx"
)

if exist "%MODEL_SRC%\sherpa-onnx-pyannote-segmentation-3-0\model.onnx" (
    echo [Teletine] Pushing Pyannote speaker diarization model (~6 MB)...
    "%ADB%" shell mkdir -p "%DEST%/pyannote-segmentation-3-0"
    "%ADB%" push "%MODEL_SRC%\sherpa-onnx-pyannote-segmentation-3-0\model.onnx" "%DEST%/pyannote-segmentation-3-0/model.onnx"
)

echo.
echo [Teletine] Push complete! Open Teletine on your phone -> Settings -> "一键下载离线模型" (will only fetch 2 MB silero_vad.onnx) or "重新扫描本地目录".
endlocal
