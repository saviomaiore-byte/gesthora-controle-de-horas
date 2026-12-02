@echo off
setlocal
pushd "%~dp0.." || exit /b 1
set "SCRATCH=%TEMP%\hour-counter-build-%RANDOM%-%RANDOM%"
mkdir "%SCRATCH%" || exit /b 1
py -3 -m PyInstaller --noconfirm --onefile --windowed --name HourCounter-Windows-0.1.13 --distpath downloads --workpath "%SCRATCH%" --specpath "%SCRATCH%" connector/hour_counter_agent.py
set "RESULT=%ERRORLEVEL%"
popd
exit /b %RESULT%

