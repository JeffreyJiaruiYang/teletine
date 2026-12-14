@echo off
chcp 65001 >nul
call D:\ncs\env.bat
set ZEPHYR_BASE=D:\ncs\v2.7.0\zephyr
robocopy "%~dp0." D:\ncs\apps\omi_softoff /MIR /XF build.bat build_diag.bat *.uf2 /XD build /NFL /NDL /NJH /NJS >nul
cd /d D:\ncs\v2.7.0
west build -b xiao_ble/nrf52840/sense --pristine always -d D:/ncs/build_diag D:/ncs/apps/omi_softoff -- ^
  -DNCS_TOOLCHAIN_VERSION=NONE ^
  -DCONF_FILE=prj_diag_pcm.conf ^
  -DCACHED_CONF_FILE=prj_diag_pcm.conf ^
  -DDTC_OVERLAY_FILE=D:/ncs/apps/omi_softoff/overlay/xiao_ble_sense_devkitv2-adafruit.overlay || goto :err
copy /y D:\ncs\build_diag\zephyr\zephyr.uf2 "%~dp0omi_devkit1_diag_pcm.uf2" >nul
echo.
echo BUILD OK: %~dp0omi_devkit1_diag_pcm.uf2
goto :eof
:err
echo BUILD FAILED
exit /b 1
