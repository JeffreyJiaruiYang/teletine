@echo off
rem 编译 step2：官方 Omi DevKit1 固件 + 软件开关机。工具链和 SDK 都在 D:\ncs
rem CMake 不认中文路径和反斜杠，所以先把源码同步到 D:\ncs\apps\omi_softoff 再编译
chcp 65001 >nul
call D:\ncs\env.bat
set ZEPHYR_BASE=D:\ncs\v2.7.0\zephyr
robocopy "%~dp0." D:\ncs\apps\omi_softoff /MIR /XF build.bat *.uf2 /XD build /NFL /NDL /NJH /NJS >nul
cd /d D:\ncs\v2.7.0
west build -b xiao_ble/nrf52840/sense --pristine always -d D:/ncs/build_step2 D:/ncs/apps/omi_softoff -- ^
  -DNCS_TOOLCHAIN_VERSION=NONE ^
  -DCONF_FILE=prj_softoff_bare_xiao.conf ^
  -DCACHED_CONF_FILE=prj_softoff_bare_xiao.conf ^
  -DDTC_OVERLAY_FILE=D:/ncs/apps/omi_softoff/overlay/xiao_ble_sense_devkitv2-adafruit.overlay || goto :err
copy /y D:\ncs\build_step2\zephyr\zephyr.uf2 "%~dp0omi_devkit1_softoff.uf2" >nul
echo.
echo BUILD OK: %~dp0omi_devkit1_softoff.uf2
goto :eof
:err
echo BUILD FAILED
exit /b 1
