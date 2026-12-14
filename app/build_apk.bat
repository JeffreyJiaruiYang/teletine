@echo off
setlocal
set "JAVA_HOME=D:\dev\jdk17"
set "ANDROID_HOME=D:\dev\android-sdk"
set "PUB_CACHE=D:\dev\pub-cache"
set "PATH=D:\dev\flutter\bin;D:\dev\jdk17\bin;D:\dev\android-sdk\platform-tools;%PATH%"

cd /d "%~dp0"
echo [Otolith] Building standalone Android APK...
call flutter build apk --release --split-per-abi
if errorlevel 1 (
    echo [Otolith] Build FAILED.
    exit /b 1
)
echo.
echo [Otolith] Done! Install arm64-v8a APK on most Android phones:
echo   %~dp0build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
endlocal
