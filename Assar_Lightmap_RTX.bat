@echo off
title Mirai360 - OptiX RTX Lightmap Baker
if "%~1"=="" (
    echo.
    echo ====================================================================
    echo   MIRAI360 - OPTIX RTX LIGHTMAP BAKER (Blender Headless na RTX)
    echo ====================================================================
    echo   Como usar: ARRASTE o arquivo .glb para cima deste .bat!
    echo   (Ele detecta automaticamente o _metadata.json na mesma pasta)
    echo ====================================================================
    echo.
    pause
    exit /b 1
)

set "BLENDER_EXE="
for /d %%D in ("C:\Program Files\Blender Foundation\Blender *") do (
    if exist "%%D\blender.exe" set "BLENDER_EXE=%%D\blender.exe"
)

if "%BLENDER_EXE%"=="" (
    where blender >nul 2>&1
    if %errorlevel%==0 set "BLENDER_EXE=blender"
)

if "%BLENDER_EXE%"=="" (
    echo [ERRO] Blender nao encontrado em "C:\Program Files\Blender Foundation\".
    echo Instale o Blender (gratuito) em https://www.blender.org/download/ e tente novamente.
    pause
    exit /b 1
)

echo Usando Blender: %BLENDER_EXE%
echo Arquivo GLB:    %~1
echo.
"%BLENDER_EXE%" --background --python "%~dp0baker\mirai_optix_baker.py" -- "%~1" 2048 32
echo.
pause
