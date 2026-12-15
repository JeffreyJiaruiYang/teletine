@echo off
rem Teletine desktop companion client. Keeps venv, pip cache, and models inside this folder.
rem Keep this file ASCII only: Windows cmd misreads UTF-8 Chinese in .bat files.
cd /d "%~dp0"
set "PIP_CACHE_DIR=%~dp0.cache\pip"
set "HF_HOME=%~dp0.cache\huggingface"
set "HF_HUB_OFFLINE=1"
set "HF_HUB_DISABLE_SYMLINKS_WARNING=1"
set "PYTHONIOENCODING=utf-8"
set "PYTHONWARNINGS=ignore"

if not exist ".venv\Scripts\python.exe" (
  echo First run: creating local Python 3.11 virtual environment and installing packages...
  py -3.11 -m venv .venv || goto :err
  ".venv\Scripts\python.exe" -m pip install -r requirements.txt || goto :err
)

start "" http://localhost:8765
echo.
echo Teletine client is starting. Web page: http://localhost:8765
echo Tips: run.bat --no-asr (record only) ^| run.bat --unbind (clear BLE owner bond)
echo To stop: close this window or press Ctrl+C
echo.
".venv\Scripts\python.exe" client.py %*
pause
goto :eof

:err
echo Install failed. Check that Python 3.11 and network access are available, then retry.
pause
