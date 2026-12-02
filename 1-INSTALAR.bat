@echo off
chcp 65001 >nul
title GestHora - Instalação
cd /d "%~dp0"

where node >nul 2>nul
if errorlevel 1 (
  echo Node.js não foi encontrado neste computador.
  echo Instale a versão LTS em https://nodejs.org e execute este arquivo novamente.
  pause
  exit /b 1
)

where npm >nul 2>nul
if errorlevel 1 (
  echo O npm não foi encontrado. Reinstale o Node.js LTS.
  pause
  exit /b 1
)

echo Instalando os componentes do GestHora...
call npm install
if errorlevel 1 (
  echo.
  echo A instalação não foi concluída. Envie um print desta janela.
  pause
  exit /b 1
)

echo.
echo Instalação concluída.
echo Agora execute 2-ABRIR-LOCAL.bat.
pause
