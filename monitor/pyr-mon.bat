@echo off
rem pyroclast-nemochonk: de monitor van Strata op Windows, aangesloten op de container. Stoppen met q.
rem   pyr-mon.bat [IP-van-de-container]     het adres wordt onthouden
rem Dit ene bestand is genoeg: de rest haalt het bij elke start van de container.
rem Downloaden op een andere pc:  http://IP-van-de-container:8081/pyr-mon.bat
setlocal
set "DIR=%LOCALAPPDATA%\pyr-mon"
if not exist "%DIR%" mkdir "%DIR%"
set "STD="
set "IP=%~1"
if not defined IP if exist "%DIR%\adres.txt" set /p IP=<"%DIR%\adres.txt"
if not defined IP set "IP=%STD%"
if not defined IP set /p IP=IP-adres van de container:
if not defined IP goto :fail
>"%DIR%\adres.txt" echo %IP%

set "PY=py -3"
%PY% -c "import sys" >nul 2>&1 || set "PY=python"
%PY% -c "import sys; sys.exit(sys.version_info < (3, 10))" >nul 2>&1 || (
  echo Python ontbreekt op deze pc. Druk op een toets om het te installeren, of sluit dit venster.
  pause >nul
  winget install -e --id Python.Python.3.12 --scope user
  echo Sluit dit venster en start pyr-mon.bat opnieuw.
  goto :fail
)
if not exist "%DIR%\venv\Scripts\python.exe" %PY% -m venv "%DIR%\venv"
"%DIR%\venv\Scripts\python.exe" -c "import textual" >nul 2>&1 || (
  echo Eenmalig onderdeel installeren...
  "%DIR%\venv\Scripts\python.exe" -m pip install -q textual==8.2.8 || goto :fail
)
for %%F in (pyr-mon.py strata-monitor.pyz) do (
  curl -fsS -m 10 -o "%DIR%\%%F" "http://%IP%:8081/%%F" || (
    echo Geen verbinding met %IP%:8081. Staat de container aan? Ander adres:  pyr-mon.bat NIEUW-IP
    goto :fail
  )
)
"%DIR%\venv\Scripts\python.exe" -B "%DIR%\pyr-mon.py" --connect "http://%IP%:8081" || goto :fail
exit /b 0

:fail
echo.
pause
exit /b 1
