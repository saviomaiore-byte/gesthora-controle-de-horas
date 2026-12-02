@echo off
chcp 65001 >nul
title GestHora - Ambiente local
cd /d "%~dp0"

if not exist "node_modules" (
  echo O GestHora ainda não foi instalado.
  echo Execute primeiro o arquivo 1-INSTALAR.bat.
  pause
  exit /b 1
)

echo GestHora local iniciando...
echo O navegador abrirá em http://localhost:5173
echo Para encerrar, pressione Ctrl+C ou feche esta janela.
start "" "http://localhost:5173"
call npm run dev -- --host 127.0.0.1
pause
