@echo off
chcp 65001 >nul
cd /d "%~dp0"
py -3 hour_counter.py --sync --watch
pause
