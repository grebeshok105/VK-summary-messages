@echo off
setlocal EnableExtensions
chcp 65001 >nul
set "PS_FILE=%~dp0count_vk_messages.ps1"
if not exist "%PS_FILE%" echo ERROR: count_vk_messages.ps1 not found next to this .bat. Put both files in the same folder. & pause & exit /b 1
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS_FILE%" %*
set "EXIT_CODE=%ERRORLEVEL%"
echo.
pause
exit /b %EXIT_CODE%
