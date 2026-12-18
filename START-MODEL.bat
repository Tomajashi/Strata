@echo off
rem Asks which installed model to start, then starts it (the same server a run-<model>.bat starts).
rem Every strata-<model>.json that setup wrote in this folder is one choice, so a model installed later shows up here by itself.
setlocal EnableDelayedExpansion
set "PYTHONUTF8=1"
title Strata - pick a model
cd /d "%~dp0"
rem the Terminal's sources and everything setup wrote live in terminal\ (0.2.16 layout); an older clone's .venv moves there once
if exist "terminal\setup.py" (
  if not exist "terminal\.venv" if exist ".venv\Scripts\python.exe" move ".venv" "terminal\.venv" >nul
  cd /d "%~dp0terminal"
)

set "PY=.venv\Scripts\python.exe"
if exist "python\python.exe" (
  set "PY=python\python.exe"
  set "PYTHONNOUSERSITE=1"
  set "PYTHONHOME="
  set "PYTHONPATH="
)
if not exist "%PY%" (
  echo  Strata is not set up here yet: run START-HERE.bat first.
  pause
  exit /b 1
)

rem the installed models: name, port, and config from each valid strata-*.json whose model files exist
set N=0
set "LISTFILE=%TEMP%\strata-models-%RANDOM%.tmp"
"%PY%" -c "import sys;exec(open(sys.argv[1],encoding='utf-8').read().split('#'+'PY'+chr(10),1)[1])" "%~f0" --list > "%LISTFILE%"
for /f "usebackq tokens=1,2,3 delims=|" %%A in ("%LISTFILE%") do (
  set /a N+=1
  set "NAME!N!=%%A"
  set "PORT!N!=%%B"
  set "CFG!N!=%%C"
)
del /q "%LISTFILE%" 2>nul
if %N%==0 (
  echo  No model is installed in this folder yet: run START-HERE.bat first.
  pause
  exit /b 1
)

echo.
echo  Which model should Strata start?
echo.
for /l %%I in (1,1,%N%) do echo    %%I^)  !NAME%%I!   ^(port !PORT%%I!^)
echo.

:ask
set "PICK="
set "SEL="
set /p "PICK= Number (1-%N%), or Q to quit: "
if not defined PICK goto ask
if /i "!PICK!"=="q" exit /b 0
for /l %%I in (1,1,%N%) do if "!PICK!"=="%%I" set "SEL=%%I"
if not defined SEL (
  echo  "!PICK!" is not on the list.
  goto ask
)

set "NAME=!NAME%SEL%!"
set "CFG=!CFG%SEL%!"
set "PORT=!PORT%SEL%!"

rem the context length: the Python at the end of this file asks for it and saves it in the model's strata-<model>.json
"%PY%" -c "import sys;exec(open(sys.argv[1],encoding='utf-8').read().split('#'+'PY'+chr(10),1)[1])" "%~f0" "!CFG!"
if errorlevel 10 exit /b 0
if errorlevel 1 (
  pause
  exit /b 1
)

rem requests answered at the same time (the server's --parallel, for this start only; 1 = one at a time, the others wait)
echo.
echo  Requests answered at the same time. More than 1 needs extra graphics memory for each one.
:par
set "PAR="
set "PAROK="
set /p "PAR= Type 1 to 8 (Enter = 1): "
if not defined PAR set "PAR=1"
for /l %%I in (1,1,8) do if "!PAR!"=="%%I" set "PAROK=1"
if not defined PAROK (
  echo  "!PAR!" is not a number from 1 to 8.
  goto par
)
set "PARARG="
if not "!PAR!"=="1" set "PARARG=--parallel !PAR!"

rem request monitor GUI option (shows which local/LAN clients send requests)
echo.
set "MON="
set /p "MON= Open Request Monitor GUI? (Y/n, Enter = Y): "
if /i "!MON!"=="n" (
  set "STRATA_NO_MONITOR=1"
) else if /i "!MON!"=="no" (
  set "STRATA_NO_MONITOR=1"
) else (
  set "STRATA_NO_MONITOR="
)

title Strata !NAME!
echo.
echo  Starting !NAME! on http://localhost:!PORT! ^(!PAR! at a time^) ...
echo.
set "STRATA_ROUTE_TAIL_SKIP=0"
"%PY%" serve\server.py --engine strata --config "!CFG!" --port !PORT! !PARARG! --open
if errorlevel 1 pause
exit /b

rem Below is Python, not batch: cmd stops at the "exit /b" above, and the line above the Python code is its start marker.
#PY
# The context-length question: shows the model's context, asks for a new one and saves it in the model's run config
# (strata-<model>.json), so later starts (run-<model>.bat too) use it until it is changed here or SETUP.bat writes its own.
# It goes where the config sets it: "user_args" when that list has it (the person's own options win at every start), else "args".
# Exit code 10: the person quit.
import glob, json, os, re, sys

if len(sys.argv) > 2 and sys.argv[2] == "--list":
    for p in sorted(glob.glob("strata-*.json")):
        try:
            with open(p, encoding="utf-8") as f:
                c = json.load(f)
        except Exception:
            continue
        name = c.get("display_name") or c.get("model_name")
        if not name:
            continue
        args_list = c.get("args") or []
        if any(
            isinstance(a, str) and len(a) > 2 and a[1] == ":" and a[2] in ("\\", "/") and not os.path.exists(a)
            for a in args_list
        ):
            continue
        print(f"{name}|{c.get('port', 8080)}|{os.path.abspath(p)}")
    sys.exit(0)

path = sys.argv[2]
with open(path, encoding="utf-8") as f:
    cfg = json.load(f)
user = cfg.get("user_args")
ctx_flags = ("--max-context", "--max-ctx")
if isinstance(user, list) and any(fl in user for fl in ctx_flags):
    args = user
else:
    args = cfg.get("args")
if not isinstance(args, list):
    args = []
flag = next((fl for fl in ctx_flags if fl in args), "--max-ctx" if cfg.get("arch") == "qwen4exp_q4_lite" else "--max-context")
i = args.index(flag) if flag in args else -1
cur = int(args[i + 1]) if 0 <= i < len(args) - 1 and str(args[i + 1]).isdigit() else None


def label(n):
    return f"{n // 1024}K" if n % 1024 == 0 else f"{n} tokens"


print()
print(" Context length: how much text the model keeps in mind at once. A longer one takes more memory.")
print(f" Now: {label(cur)}" if cur else " Now: not set (the engine's default)")
keep = label(cur) if cur else "it"
while True:
    try:
        text = input(f" Type 32k, 64k, 128k, 256k or a number of tokens (Enter keeps {keep}, Q quits): ")
    except EOFError:
        sys.exit(10)
    t = text.strip().lower().replace(" ", "").replace(",", "").replace("_", "")
    if t == "q":
        sys.exit(10)
    if not t:
        break
    m = re.fullmatch(r"(\d+)(k?)", t)
    if not m:
        print(f' "{text.strip()}" is not a context length.')
        continue
    n = int(m.group(1)) * (1024 if m.group(2) else 1)
    if not 8192 <= n <= 262144:
        print(" Use 8k to 256k (262144 tokens). A longer context needs rope scaling, which SETUP.bat sets up.")
        continue
    if n != cur and isinstance(cfg.get("args"), list):
        if i >= 0:
            args[i + 1] = str(n)
        else:
            cfg["args"] += [flag, str(n)]
        tmp = path + ".tmp"                     # written whole or not at all, as setup writes it
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(json.dumps(cfg, indent=1))
        os.replace(tmp, path)
        print(f" Context: {label(n)} - saved, the next start uses it too.")
    break
