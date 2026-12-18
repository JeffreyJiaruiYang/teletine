@echo off
setlocal
rem 按 assets\model_manifest.json 从 GitHub k2-fsa/sherpa-onnx 官方 Releases 下载模型、
rem 逐个核对 SHA-256，再用 adb 推到手机。app 启动时还会再核一次，通过后挪进私有目录。
rem 可选第一个参数：包名，比如 push_models.bat com.coilfish.otolith_ring.v2
rem Optional machine-specific overrides (gitignored): set ANDROID_HOME
if exist "%~dp0local_env.bat" call "%~dp0local_env.bat"

set "PKG=%~1"
if "%PKG%"=="" set "PKG=com.coilfish.otolith_ring"

python -I "%~dp0tools\fetch_models.py" --push --pkg %PKG%
endlocal
