@echo off
chcp 65001 >nul
title Mirai360 — Compressor GLB Web (Draco + WebP)
echo ========================================================
echo   MIRAI360 — COMPRESSOR GLB PARA WEB (DRACO + WEBP 2K)
echo ========================================================
echo.

set "SCRIPT_DIR=%~dp0"
set "COMPRESS_JS=%SCRIPT_DIR%viewer\scripts\compress-glb.mjs"

if not "%~1"=="" (
    set "IN_GLB=%~1"
    goto :RUN_COMPRESS
)

echo Abrindo seletor de arquivo .GLB...
for /f "usebackq delims=" %%I in (`powershell -NoProfile -Sta -Command "Add-Type -AssemblyName System.Windows.Forms; $f = New-Object System.Windows.Forms.OpenFileDialog; $f.Filter = 'glTF Binary (*.glb)|*.glb'; $f.Title = 'Selecione o arquivo .GLB para comprimir para Web'; if ($f.ShowDialog() -eq 'OK') { Write-Output $f.FileName }"`) do set "IN_GLB=%%I"

if "%IN_GLB%"=="" (
    echo Operacao cancelada.
    pause
    exit /b 0
)

:RUN_COMPRESS
for %%F in ("%IN_GLB%") do (
    set "OUT_GLB=%%~dpnF_web.glb"
)

echo.
echo Entrada : "%IN_GLB%"
echo Saida   : "%OUT_GLB%"
echo.

pushd "%SCRIPT_DIR%viewer"
node "%COMPRESS_JS%" "%IN_GLB%" "%OUT_GLB%" 2048
popd

echo.
echo ========================================================
echo   Concluido! Arraste o arquivo _web.glb no Viewer.
echo ========================================================
pause
