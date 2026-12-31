@echo off
rem pyroclast-nemochonk: de monitor van Strata op Windows, aangesloten op de container. Stoppen met q.
rem   pyr-mon.bat [IP-van-de-container]     het adres wordt onthouden
setlocal
set "DIR=%LOCALAPPDATA%\pyr-mon"
if not exist "%DIR%" mkdir "%DIR%"
set "IP=%~1"
if not defined IP if exist "%DIR%\adres.txt" set /p IP=<"%DIR%\adres.txt"
if not defined IP set /p IP=IP-adres van de container:
if not defined IP goto :fail
>"%DIR%\adres.txt" echo %IP%

set "PY=py -3"
%PY% -c "import sys" >nul 2>&1 || set "PY=python"
%PY% -c "import sys; sys.exit(sys.version_info < (3, 10))" >nul 2>&1 || (
  echo Python 3.10 of nieuwer ontbreekt. Installeren:  winget install Python.Python.3.12
  goto :fail
)
if not exist "%DIR%\venv\Scripts\python.exe" %PY% -m venv "%DIR%\venv"
"%DIR%\venv\Scripts\python.exe" -c "import textual" >nul 2>&1 || (
  echo Eenmalig onderdeel installeren...
  "%DIR%\venv\Scripts\python.exe" -m pip install -q textual==8.2.8 || goto :fail
)
"%DIR%\venv\Scripts\python.exe" -B "%~dp0pyr-mon.py" --connect "http://%IP%:8081" || goto :fail
exit /b 0

:fail
echo.
pause
exit /b 1
