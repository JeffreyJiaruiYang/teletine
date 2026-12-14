@echo off
setlocal
set "ADB=D:\dev\android-sdk\platform-tools\adb.exe"
if not exist "%ADB%" set "ADB=D:\android-tools\sdk\platform-tools\adb.exe"

set "DEST=/sdcard/Android/data/com.coilfish.otolith_ring/files/models"
set "SRC=D:\MyProject\omi\client\models"

echo [Otolith] Checking ADB device...
"%ADB%" devices
echo.
echo [Otolith] Creating target folders on phone...
"%ADB%" shell mkdir -p "%DEST%/sense-voice"

if exist "%SRC%\sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09\model.int8.onnx" (
    echo [Otolith] Pushing SenseVoice model.int8.onnx (~228 MB)...
    "%ADB%" push "%SRC%\sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09\model.int8.onnx" "%DEST%/sense-voice/model.int8.onnx"
    "%ADB%" push "%SRC%\sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09\tokens.txt" "%DEST%/sense-voice/tokens.txt"
) else (
    echo [WARN] SenseVoice model not found in %SRC%
)

if exist "%SRC%\campplus_zh.onnx" (
    echo [Otolith] Pushing CAM++ speaker model (~28 MB)...
    "%ADB%" push "%SRC%\campplus_zh.onnx" "%DEST%/campplus_zh.onnx"
)

echo.
echo [Otolith] Push complete! Open Otolith on your phone -> Settings -> "一键下载离线模型" (will only fetch 2 MB silero_vad.onnx) or "重新扫描本地目录".
endlocal
