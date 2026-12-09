@echo off
title Mirai360 - OptiX RTX Lightmap Baker
set "GLB_FILE=%~1"

if "%GLB_FILE%"=="" (
    echo Abrindo janela para selecionar o arquivo .glb...
    for /f "usebackq delims=" %%F in (`powershell -NoProfile -Command "Add-Type -AssemblyName System.Windows.Forms; $f = New-Object System.Windows.Forms.OpenFileDialog; $f.Filter = 'glTF Binary (*.glb)|*.glb'; $f.Title = 'Escolha o arquivo .glb para Assar Lightmap na RTX'; if ($f.ShowDialog() -eq 'OK') { $f.FileName }"`) do set "GLB_FILE=%%F"
)

if "%GLB_FILE%"=="" (
    echo Nenhum arquivo selecionado.
    pause
    exit /b 1
)

set "BLENDER_EXE="
if exist "C:\Users\PROJETO1\Desktop\Bforartists-5.1.0-Windows\bforartists.exe" (
    set "BLENDER_EXE=C:\Users\PROJETO1\Desktop\Bforartists-5.1.0-Windows\bforartists.exe"
)
if "%BLENDER_EXE%"=="" (
    for /d %%D in ("C:\Program Files\Blender Foundation\Blender *") do (
        if exist "%%D\blender.exe" set "BLENDER_EXE=%%D\blender.exe"
    )
)

if "%BLENDER_EXE%"=="" (
    where blender >nul 2>&1
    if %errorlevel%==0 set "BLENDER_EXE=blender"
)

if "%BLENDER_EXE%"=="" (
    echo [ERRO] Blender nao encontrado em "C:\Program Files\Blender Foundation\".
    echo Instale o Blender gratuito em https://www.blender.org/download/ e tente novamente.
    pause
    exit /b 1
)

echo Usando Blender: %BLENDER_EXE%
echo Arquivo GLB:    %GLB_FILE%
echo.
"%BLENDER_EXE%" --background --python "%~dp0baker\mirai_optix_baker.py" -- "%GLB_FILE%" 2048 32
echo.
pause
