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

rem Optional first argument: package id, e.g. push_models.bat com.coilfish.otolith_ring.v2
set "PKG=%~1"
if "%PKG%"=="" set "PKG=com.coilfish.otolith_ring"
set "DEST=/sdcard/Android/data/%PKG%/files/models"
if not defined MODEL_SRC set "MODEL_SRC=%~dp0..\client\models"

echo [Teletine] Checking ADB device...
"%ADB%" devices
echo.
rem The app must create its own Android/data folder first. If adb creates it,
rem it is owned by "shell" and the app cannot read the models inside.
echo [Teletine] Launching %PKG% once so it creates its own storage folder...
"%ADB%" shell monkey -p %PKG% -c android.intent.category.LAUNCHER 1 >nul 2>&1
timeout /t 5 /nobreak >nul
echo.
echo [Teletine] Creating target folders on phone...
"%ADB%" shell mkdir -p "%DEST%/sense-voice-official"

if exist "%MODEL_SRC%\sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17\model.int8.onnx" (
    echo [Teletine] Pushing SenseVoice model.int8.onnx ^(~228 MB^)...
    "%ADB%" push "%MODEL_SRC%\sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17\model.int8.onnx" "%DEST%/sense-voice-official/model.int8.onnx"
    "%ADB%" push "%MODEL_SRC%\sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17\tokens.txt" "%DEST%/sense-voice-official/tokens.txt"
) else (
    echo [WARN] SenseVoice model not found in %MODEL_SRC%
)

if exist "%MODEL_SRC%\silero_vad.onnx" (
    echo [Teletine] Pushing Silero VAD ^(~1 MB^)...
    "%ADB%" push "%MODEL_SRC%\silero_vad.onnx" "%DEST%/silero_vad.onnx"
) else (
    echo [WARN] silero_vad.onnx not found in %MODEL_SRC% ^(offline builds cannot download it^)
)

if exist "%MODEL_SRC%\eres2net_base_zh.onnx" (
    echo [Teletine] Pushing ERes2Net speaker model ^(~38 MB^)...
    "%ADB%" push "%MODEL_SRC%\eres2net_base_zh.onnx" "%DEST%/eres2net_base_zh.onnx"
) else if exist "%MODEL_SRC%\campplus_zh.onnx" (
    echo [Teletine] Pushing CAM++ speaker model ^(~28 MB^)...
    "%ADB%" push "%MODEL_SRC%\campplus_zh.onnx" "%DEST%/campplus_zh.onnx"
)

if exist "%MODEL_SRC%\sherpa-onnx-pyannote-segmentation-3-0\model.onnx" (
    echo [Teletine] Pushing Pyannote speaker diarization model ^(~6 MB^)...
    "%ADB%" shell mkdir -p "%DEST%/pyannote-segmentation-3-0"
    "%ADB%" push "%MODEL_SRC%\sherpa-onnx-pyannote-segmentation-3-0\model.onnx" "%DEST%/pyannote-segmentation-3-0/model.onnx"
)

rem adb-created folders belong to "shell" with mode 2770, which the app cannot read.
echo [Teletine] Making model folders readable by the app...
"%ADB%" shell chmod -R a+rwX "%DEST%"
"%ADB%" shell am force-stop %PKG%

echo.
echo [Teletine] Push complete! Open Teletine on your phone ^> Settings ^> "重新扫描本地目录".
endlocal
