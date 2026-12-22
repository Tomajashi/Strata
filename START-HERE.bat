@echo off
rem Strata for Windows: the first run installs everything and starts the model; later runs just start it.
rem Needs only an NVIDIA or AMD graphics driver. Python is installed for your user account if it is missing (no admin needed).
setlocal
rem Python reads and writes text as UTF-8, not in the Windows code page (cp1251, cp866, ...): a folder or user name with Cyrillic or other letters stays intact (#3202).
set "PYTHONUTF8=1"
if not defined STRATA_TOKEN_DB set "STRATA_TOKEN_DB=%USERPROFILE%\.strata\token_usage.db"
title Strata
cd /d "%~dp0"
rem the Terminal's sources and everything setup writes live in terminal\ (0.2.16 layout); an older clone's .venv moves there once
if exist "terminal\setup.py" (
  if not exist "terminal\.venv" if exist ".venv\Scripts\python.exe" move ".venv" "terminal\.venv" >nul
  cd /d "%~dp0terminal"
)
rem A bundled Python runtime (the python\ folder of the terminal archive) is used when it is there: nothing to find,
rem install or download. (START-HERE.bat --setup, --update)
if exist "python\python.exe" goto bundled
if exist ".venv\Scripts\python.exe" goto run

call :findpy
if defined PY goto venv
echo.
echo  Python 3.10 or newer is not installed. Installing Python 3.12 for your user account ...
where winget >nul 2>nul
if errorlevel 1 goto pyorg
winget install -e --id Python.Python.3.12 --scope user --silent --source winget --accept-package-agreements --accept-source-agreements --disable-interactivity
call :findpy
if defined PY goto venv
:pyorg
echo  Downloading the Python installer from python.org ...
powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol='Tls12'; Invoke-WebRequest -UseBasicParsing https://www.python.org/ftp/python/3.12.10/python-3.12.10-amd64.exe -OutFile \"$env:TEMP\strata-python-setup.exe\""
if exist "%TEMP%\strata-python-setup.exe" "%TEMP%\strata-python-setup.exe" /quiet InstallAllUsers=0 PrependPath=1 Include_launcher=1 Include_test=0
call :findpy
if defined PY goto venv
echo.
echo  Python could not be installed automatically.
echo  Install 64-bit Python 3.12 from https://www.python.org/downloads/ ("Add python.exe to PATH"),
echo  then double-click START-HERE.bat again.
pause
exit /b 1

:venv
rem a private environment inside this folder, so nothing is installed into the system Python
%PY% -m venv .venv
if exist ".venv\Scripts\python.exe" goto run
echo  Could not create the Python environment in .venv
pause
exit /b 1

:bundled
set "PYTHONNOUSERSITE=1"
set "PYTHONHOME="
set "PYTHONPATH="
set "PY_RUN=python\python.exe"
if /i "%~1"=="--tokens" goto open_monitor
if /i "%~1"=="--monitor" goto open_monitor
if "%~1"=="" if not defined STRATA_NO_MONITOR call :ask_monitor "%PY_RUN%"
rem one block, read before it runs: setup.py --update pulls the newest code, which can change this very file
(
  "python\python.exe" setup.py %*
  if errorlevel 1 pause
  exit /b
)

:run
set "PY_RUN=.venv\Scripts\python.exe"
if /i "%~1"=="--tokens" goto open_monitor
if /i "%~1"=="--monitor" goto open_monitor
if "%~1"=="" if not defined STRATA_NO_MONITOR call :ask_monitor "%PY_RUN%"
rem one block, read before it runs: setup.py --update pulls the newest code, which can change this very file
(
  ".venv\Scripts\python.exe" setup.py %*
  if errorlevel 1 pause
  exit /b
)

:ask_monitor
set "MON_SCRIPT=%USERPROFILE%\Documents\strata-request-monitor\monitor.py"
if not exist "%MON_SCRIPT%" goto :eof
if exist "%STRATA_TOKEN_DB%" "%~1" -c "import datetime,os,sqlite3; db=os.environ.get('STRATA_TOKEN_DB',''); conn=sqlite3.connect('file:'+db+'?mode=ro',uri=True,timeout=2.0); r=conn.execute('SELECT COUNT(*),COALESCE(SUM(prompt_tokens),0),COALESCE(SUM(output_tokens),0),MIN(ts_epoch) FROM token_events').fetchone(); conn.close(); f=lambda v: f'{v/1e9:.2f}B' if v>=1e9 else f'{v/1e6:.2f}M' if v>=1e6 else f'{v/1e3:.1f}K' if v>=1e4 else f'{v/1e3:.2f}K' if v>=1e3 else str(int(v)); print(f'\n Token history: {f(r[1])} in · {f(r[2])} out · {int(r[0]):,} requests (since {datetime.datetime.fromtimestamp(r[3]).strftime(\"%%Y-%%m-%%d\")})') if r and r[0] else None" 2>nul
echo.
set "MON="
set /p "MON= Request & Token Monitor GUI? (Y = Live, T = Token Graphs, N = No GUI, Enter = Y): "
if /i "%MON%"=="n" set "STRATA_NO_MONITOR=1" & echo  GUI skipped. Token history logging stays on. & goto :eof
if /i "%MON%"=="no" set "STRATA_NO_MONITOR=1" & echo  GUI skipped. Token history logging stays on. & goto :eof
if /i "%MON%"=="t" set "STRATA_NO_MONITOR=" & set "STRATA_MONITOR_TAB=tokens" & goto :eof
if /i "%MON%"=="tokens" set "STRATA_NO_MONITOR=" & set "STRATA_MONITOR_TAB=tokens" & goto :eof
set "STRATA_NO_MONITOR="
set "STRATA_MONITOR_TAB=live"
goto :eof

:open_monitor
set "MON_SCRIPT=%USERPROFILE%\Documents\strata-request-monitor\monitor.py"
if not exist "%MON_SCRIPT%" (
  echo  Monitor script not found: %MON_SCRIPT%
  pause
  exit /b 1
)
set "MON_PY=%PY_RUN%"
for %%P in ("%PY_RUN%") do if exist "%%~dpPpythonw.exe" set "MON_PY=%%~dpPpythonw.exe"
start "" "%MON_PY%" "%MON_SCRIPT%" --tab tokens --token-db "%STRATA_TOKEN_DB%"
echo  Opened Token Usage ^& Request Monitor.
exit /b 0

:findpy
rem the py launcher first, then python on PATH (not the Microsoft Store stub), then the usual per-user folders
set "PY="
py -3 -c "import sys; sys.exit(0 if sys.version_info >= (3, 10) and sys.maxsize > 2**32 else 1)" >nul 2>nul
if not errorlevel 1 set "PY=py -3" & goto :eof
python -c "import sys; sys.exit(0 if sys.version_info >= (3, 10) and sys.maxsize > 2**32 else 1)" >nul 2>nul
if not errorlevel 1 set "PY=python" & goto :eof
for %%V in (313 312 311 310) do if exist "%LOCALAPPDATA%\Programs\Python\Python%%V\python.exe" set "PY="%LOCALAPPDATA%\Programs\Python\Python%%V\python.exe"" & goto :eof
goto :eof
