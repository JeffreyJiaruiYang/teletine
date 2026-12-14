@echo off
setlocal
rem Optional machine-specific overrides (gitignored): set JAVA_HOME, ANDROID_HOME, PUB_CACHE, FLUTTER_HOME
if exist "%~dp0local_env.bat" call "%~dp0local_env.bat"
if defined FLUTTER_HOME set "PATH=%FLUTTER_HOME%\bin;%PATH%"
if defined JAVA_HOME set "PATH=%JAVA_HOME%\bin;%PATH%"
if defined ANDROID_HOME set "PATH=%ANDROID_HOME%\platform-tools;%PATH%"

cd /d "%~dp0"
echo [Teletine] Building standalone Android APK...
call flutter build apk --release --split-per-abi
if errorlevel 1 (
    echo [Teletine] Build FAILED. Ensure flutter, JDK 17, and Android SDK are on PATH or configured in local_env.bat.
    exit /b 1
)
echo.
echo [Teletine] Done! Install arm64-v8a APK on most Android phones:
echo   %~dp0build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
endlocal
