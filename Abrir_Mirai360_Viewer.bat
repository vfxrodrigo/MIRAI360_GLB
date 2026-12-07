@echo off
title Mirai360 - GLB Architectural Viewer
cd /d "%~dp0viewer"

if not exist "node_modules" (
    echo Instalando dependencias do Mirai360 Viewer...
    call npm.cmd install
)

echo Iniciando servidor local Mirai360 GLB Viewer...
start "" "http://localhost:5173"
call npm.cmd run dev -- --port 5173
pause
