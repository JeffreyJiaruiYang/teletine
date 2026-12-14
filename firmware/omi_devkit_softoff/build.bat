@echo off
chcp 65001 >nul
setlocal
rem Set NCS_ROOT in environment or create local_env.bat (gitignored) e.g.: set "NCS_ROOT=C:\ncs"
if exist "%~dp0local_env.bat" call "%~dp0local_env.bat"
if not defined NCS_ROOT (
    echo [ERROR] NCS_ROOT is not set. Set NCS_ROOT to your nRF Connect SDK root or add local_env.bat.
    exit /b 1
)
if not defined NCS_VER set "NCS_VER=v2.7.0"
set "NCS_ROOT_FWD=%NCS_ROOT:\=/%"

if exist "%NCS_ROOT%\env.bat" call "%NCS_ROOT%\env.bat"
set "ZEPHYR_BASE=%NCS_ROOT%\%NCS_VER%\zephyr"
robocopy "%~dp0." "%NCS_ROOT%\apps\omi_softoff" /MIR /XF build.bat build_diag.bat local_env.bat *.uf2 /XD build /NFL /NDL /NJH /NJS >nul
cd /d "%NCS_ROOT%\%NCS_VER%"
west build -b xiao_ble/nrf52840/sense --pristine always -d "%NCS_ROOT_FWD%/build_step2" "%NCS_ROOT_FWD%/apps/omi_softoff" -- ^
  -DNCS_TOOLCHAIN_VERSION=NONE ^
  -DCONF_FILE=prj_softoff_bare_xiao.conf ^
  -DCACHED_CONF_FILE=prj_softoff_bare_xiao.conf ^
  -DDTC_OVERLAY_FILE="%NCS_ROOT_FWD%/apps/omi_softoff/overlay/xiao_ble_sense_devkitv2-adafruit.overlay" || goto :err
copy /y "%NCS_ROOT%\build_step2\zephyr\zephyr.uf2" "%~dp0omi_devkit1_softoff.uf2" >nul
echo.
echo BUILD OK: %~dp0omi_devkit1_softoff.uf2
endlocal
goto :eof
:err
echo BUILD FAILED
endlocal
exit /b 1
