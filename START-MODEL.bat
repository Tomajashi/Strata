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

rem the installed models: name, port, config, and serve script from each valid strata-*.json whose model files exist
set N=0
set "LISTFILE=%TEMP%\strata-models-%RANDOM%.tmp"
"%PY%" -c "import sys;exec(open(sys.argv[1],encoding='utf-8').read().split('#'+'PY'+chr(10),1)[1])" "%~f0" --list > "%LISTFILE%"
for /f "usebackq tokens=1,2,3,4 delims=|" %%A in ("%LISTFILE%") do (
  set /a N+=1
  set "NAME!N!=%%A"
  set "PORT!N!=%%B"
  set "CFG!N!=%%C"
  set "SERVE!N!=%%D"
)
del /q "%LISTFILE%" 2>nul
if %N%==0 (
  echo  No model is installed in this folder yet: run START-HERE.bat first.
  pause
  exit /b 1
)

echo.
if not defined STRATA_TOKEN_DB set "STRATA_TOKEN_DB=%USERPROFILE%\.strata\token_usage.db"
"%PY%" -c "import sys;exec(open(sys.argv[1],encoding='utf-8').read().split('#'+'PY'+chr(10),1)[1])" "%~f0" --token-summary
echo  Which model should Strata start?
echo.
for /l %%I in (1,1,%N%) do echo    %%I^)  !NAME%%I!   ^(port !PORT%%I!^)
echo    T^)  Open Token Usage ^& Request Monitor ^(no model^)
echo.

:ask
set "PICK="
set "SEL="
set /p "PICK= Number (1-%N%), T for Token Monitor, or Q to quit: "
if not defined PICK goto ask
if /i "!PICK!"=="q" exit /b 0
if /i "!PICK!"=="t" goto open_monitor
for /l %%I in (1,1,%N%) do if "!PICK!"=="%%I" set "SEL=%%I"
if not defined SEL (
  echo  "!PICK!" is not on the list.
  goto ask
)

set "NAME=!NAME%SEL%!"
set "CFG=!CFG%SEL%!"
set "PORT=!PORT%SEL%!"
set "SERVE=!SERVE%SEL%!"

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

rem network access option (this PC only vs LAN / other devices on your network)
echo.
:lan
set "LAN="
set "HOSTARG="
set "HOSTLABEL=localhost only"
set /p "LAN= Allow LAN access from other devices? (Y = LAN 0.0.0.0, N = Localhost only, Enter = Y): "
if not defined LAN set "LAN=y"
if /i "!LAN!"=="y" (
  set "HOSTARG=--host 0.0.0.0"
  set "HOSTLABEL=LAN 0.0.0.0"
) else if /i "!LAN!"=="yes" (
  set "HOSTARG=--host 0.0.0.0"
  set "HOSTLABEL=LAN 0.0.0.0"
) else if /i "!LAN!"=="n" (
  set "HOSTARG=--host 127.0.0.1"
  set "HOSTLABEL=localhost only"
) else if /i "!LAN!"=="no" (
  set "HOSTARG=--host 127.0.0.1"
  set "HOSTLABEL=localhost only"
) else (
  echo  "!LAN!" is not Y or N.
  goto lan
)

rem request & token monitor GUI option (live clients + persistent token counter & graphs)
if not defined STRATA_TOKEN_DB set "STRATA_TOKEN_DB=%USERPROFILE%\.strata\token_usage.db"
echo.
set "MON="
set /p "MON= Request & Token Monitor GUI? (Y = Live, T = Token Graphs, N = No GUI, Enter = Y): "
if /i "!MON!"=="n" (
  set "STRATA_NO_MONITOR=1"
  echo  GUI skipped. Token history logging stays on ^(!STRATA_TOKEN_DB!^).
) else if /i "!MON!"=="no" (
  set "STRATA_NO_MONITOR=1"
  echo  GUI skipped. Token history logging stays on ^(!STRATA_TOKEN_DB!^).
) else if /i "!MON!"=="t" (
  set "STRATA_NO_MONITOR="
  set "STRATA_MONITOR_TAB=tokens"
) else if /i "!MON!"=="tokens" (
  set "STRATA_NO_MONITOR="
  set "STRATA_MONITOR_TAB=tokens"
) else (
  set "STRATA_NO_MONITOR="
  set "STRATA_MONITOR_TAB=live"
)

title Strata !NAME!
echo.
echo  Starting !NAME! on http://localhost:!PORT! ^(!PAR! at a time, !HOSTLABEL!^) ...
echo.
set "STRATA_ROUTE_TAIL_SKIP=0"
for %%P in ("%PY%") do set "PY_ABS=%%~fP"
for %%D in ("!SERVE!\..\..") do if exist "%%~fD\serve\server.py" cd /d "%%~fD"
"!PY_ABS!" "!SERVE!" --engine strata --config "!CFG!" --port !PORT! !HOSTARG! !PARARG! --open
if errorlevel 1 pause
exit /b

:open_monitor
set "MON_SCRIPT=%USERPROFILE%\Documents\strata-request-monitor\monitor.py"
if not exist "!MON_SCRIPT!" (
  echo  Monitor script not found: !MON_SCRIPT!
  pause
  exit /b 1
)
set "MON_PY=%PY%"
for %%P in ("%PY%") do if exist "%%~dpPpythonw.exe" set "MON_PY=%%~dpPpythonw.exe"
start "" "!MON_PY!" "!MON_SCRIPT!" --tab tokens --token-db "!STRATA_TOKEN_DB!"
echo  Opened Token Usage ^& Request Monitor.
exit /b 0

rem Below is Python, not batch: cmd stops at the "exit /b" above, and the line above the Python code is its start marker.
#PY
# The context-length question: shows the model's context, asks for a new one and saves it in the model's run config
# (strata-<model>.json), so later starts (run-<model>.bat too) use it until it is changed here or SETUP.bat writes its own.
# It goes where the config sets it: "user_args" when that list has it (the person's own options win at every start), else "args".
# Exit code 10: the person quit.
import glob, json, os, re, sys

if len(sys.argv) > 2 and sys.argv[2] == "--token-summary":
    import datetime, sqlite3
    db = os.environ.get("STRATA_TOKEN_DB") or os.path.join(os.path.expanduser("~"), ".strata", "token_usage.db")
    if os.path.isfile(db):
        try:
            conn = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=2.0)
            cols = {str(r[1]) for r in conn.execute("PRAGMA table_info(token_events)").fetchall()}
            if "gpu_energy_wh" in cols:
                row = conn.execute("SELECT COUNT(*), COALESCE(SUM(prompt_tokens),0), COALESCE(SUM(output_tokens),0), MIN(ts_epoch), COALESCE(SUM(gpu_energy_wh),0.0) FROM token_events").fetchone()
            else:
                row = conn.execute("SELECT COUNT(*), COALESCE(SUM(prompt_tokens),0), COALESCE(SUM(output_tokens),0), MIN(ts_epoch), 0.0 FROM token_events").fetchone()
            conn.close()
            if row and row[0]:
                def _ft(v):
                    v = float(v)
                    if v >= 1e9: return f"{v/1e9:.2f}B"
                    if v >= 1e6: return f"{v/1e6:.2f}M"
                    if v >= 1e4: return f"{v/1e3:.1f}K"
                    if v >= 1e3: return f"{v/1e3:.2f}K"
                    return str(int(v))
                def _fe(wh):
                    wh = float(wh)
                    if wh >= 1000.0: return f"{wh/1000.0:.2f} kWh"
                    if wh >= 10.0: return f"{wh:.1f} Wh"
                    if wh >= 0.01: return f"{wh:.2f} Wh"
                    return f"{wh*1000.0:.1f} mWh"
                since = datetime.datetime.fromtimestamp(row[3]).strftime("%Y-%m-%d") if row[3] else "-"
                energy_suf = f" · {_fe(row[4])}" if row[4] and float(row[4]) > 0 else ""
                print(f" Token history: {_ft(row[1])} in · {_ft(row[2])} out · {int(row[0]):,} requests{energy_suf} (since {since})")
                print()
        except Exception:
            pass
    sys.exit(0)

if len(sys.argv) > 2 and sys.argv[2] == "--list":
    for p in sorted(glob.glob("strata-*.json")):
        try:
            with open(p, encoding="utf-8-sig") as f:
                c = json.load(f)
        except Exception:
            continue
        name = str(c.get("display_name") or c.get("model_name") or os.path.splitext(os.path.basename(p))[0]).replace("|", "-")
        args_list = c.get("args") or []
        skip_next = False
        missing = False
        for a in args_list:
            if skip_next:
                skip_next = False
                continue
            if a in ("--expert-profile-save", "--log"):
                skip_next = True
                continue
            if isinstance(a, str) and len(a) > 2 and a[1] == ":" and a[2] in ("\\", "/") and not os.path.exists(a):
                missing = True
                break
        if missing:
            continue
        serve_script = c.get("serve_script") or "serve\\server.py"
        print(f"{name}|{c.get('port', 8080)}|{os.path.abspath(p)}|{serve_script}")
    sys.exit(0)

path = sys.argv[2]
with open(path, encoding="utf-8-sig") as f:
    cfg = json.load(f)
user = cfg.get("user_args")
ctx_flags = ("--max-context", "--max-ctx", "--ctx")
if isinstance(user, list) and any(fl in user for fl in ctx_flags):
    args = user
else:
    args = cfg.get("args")
if not isinstance(args, list):
    args = []
flag = next((fl for fl in ctx_flags if fl in args), "--ctx" if cfg.get("arch") in ("nemochonk", "nemotron_h_moe") else ("--max-ctx" if cfg.get("arch") == "qwen4exp_q4_lite" else "--max-context"))
i = args.index(flag) if flag in args else -1
cur = int(args[i + 1]) if 0 <= i < len(args) - 1 and str(args[i + 1]).isdigit() else None


def label(n):
    if n % 1048576 == 0:
        return f"{n // 1048576}M"
    return f"{n // 1024}K" if n % 1024 == 0 else f"{n} tokens"


def _gpu_vram_gib():
    try:
        import subprocess
        out = subprocess.check_output(
            ["nvidia-smi", "--query-gpu=memory.total", "--format=csv,noheader,nounits"],
            stderr=subprocess.DEVNULL, text=True, timeout=2.0
        ).strip().splitlines()
        if out and out[0].strip().isdigit():
            return int(out[0].strip()) / 1024.0
    except Exception:
        pass
    return 20.0


def _set_flag(arg_list, flag_name, value):
    if flag_name in arg_list:
        idx = arg_list.index(flag_name)
        if idx + 1 < len(arg_list):
            arg_list[idx + 1] = str(value)
        else:
            arg_list.append(str(value))
    else:
        arg_list.extend([flag_name, str(value)])


def _del_flag(arg_list, flag_name):
    while flag_name in arg_list:
        idx = arg_list.index(flag_name)
        del arg_list[idx:idx + 2]


def _describe_vram_plan(arch, n, vram_gib):
    if arch == "nemotron_h_moe":
        pchunk = 2048 if n >= 524288 else 1024
        kv_gib = (n * 6144.0) / (1024.0 ** 3)
        scratch_gib = (pchunk * 338788.0) / (1024.0 ** 3) + 0.09
        free_gib = max(0.0, vram_gib - 4.10 - kv_gib - 0.05 - scratch_gib - 0.50)
        experts = min(2944, int((free_gib * 1024.0) / 5.35))
        pct = 100.0 * experts / 2944.0
        return f"Dynamic VRAM: KV ~{kv_gib:.2f} GiB, pp-chunk {pchunk} -> ~{experts}/2944 experts in VRAM ({pct:.0f}%), rest in RAM"
    if arch == "qwen4exp_q4_lite":
        return "Dynamic VRAM: elastic tiering (100% experts start in VRAM; chunks trade to KV automatically as context grows)"
    if arch == "nemochonk":
        return "Dynamic VRAM: engine auto-sizes hot experts in VRAM for chosen --ctx (rest in RAM)"
    return "Dynamic VRAM: --expert-cache auto fills all remaining VRAM with experts after KV allocation"


arch = cfg.get("arch") or ""
max_ctx = 1048576 if arch in ("nemotron_h_moe", "nemochonk", "qwen4exp", "qwen4exp_q4_lite") else 262144
vram_gib = _gpu_vram_gib()
print()
print(" Context length: how much text the model keeps in mind at once. Experts in VRAM adjust automatically.")
print(f" Now: {label(cur)}" if cur else " Now: not set (the engine's default)")
if cur:
    print(f" {_describe_vram_plan(arch, cur, vram_gib)}")
keep = label(cur) if cur else "it"
hint = "32k, 64k, 128k, 256k, 512k, 1m" if max_ctx >= 1048576 else "32k, 64k, 128k, 256k"
chosen = cur
while True:
    try:
        text = input(f" Type {hint} or tokens (Enter keeps {keep}, Q quits): ")
    except EOFError:
        sys.exit(10)
    t = text.strip().lower().replace(" ", "").replace(",", "").replace("_", "")
    if t == "q":
        sys.exit(10)
    if not t:
        break
    m = re.fullmatch(r"(\d+)([km]?)", t)
    if not m:
        print(f' "{text.strip()}" is not a context length.')
        continue
    mult = 1048576 if m.group(2) == "m" else (1024 if m.group(2) == "k" else 1)
    n = int(m.group(1)) * mult
    if not 8192 <= n <= max_ctx:
        print(f" Use 8k to {label(max_ctx)} ({max_ctx} tokens) for this model.")
        continue
    chosen = n
    break

if chosen and isinstance(cfg.get("args"), list):
    changed = (chosen != cur)
    _set_flag(args, flag, chosen)
    if arch == "nemotron_h_moe":
        if "--vram-experts-mb" in args:
            _del_flag(args, "--vram-experts-mb")
            changed = True
        target_pchunk = "2048" if chosen >= 524288 else "1024"
        pc_i = args.index("--prefill-chunk") if "--prefill-chunk" in args else -1
        if pc_i < 0 or pc_i + 1 >= len(args) or args[pc_i + 1] != target_pchunk:
            _set_flag(args, "--prefill-chunk", target_pchunk)
            changed = True
    elif arch not in ("qwen4exp_q4_lite", "nemochonk"):
        # strata.exe GGUF models: ensure --expert-cache auto and scale --kv-resident with context
        if "--expert-cache" in args:
            ec_i = args.index("--expert-cache")
            if ec_i + 1 < len(args) and args[ec_i + 1] != "auto":
                args[ec_i + 1] = "auto"
                changed = True
        if "--kv-resident" in args:
            # Keep KV resident <= chosen context; for >64k keep 32k-64k resident so experts maximize VRAM hit rate
            target_kvr = chosen if chosen <= 32768 else (65536 if chosen <= 131072 else 32768)
            kvr_i = args.index("--kv-resident")
            if kvr_i + 1 < len(args) and args[kvr_i + 1] != str(target_kvr):
                args[kvr_i + 1] = str(target_kvr)
                changed = True
    if changed:
        tmp = path + ".tmp"                     # written whole or not all, as setup writes it
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(json.dumps(cfg, indent=1))
        os.replace(tmp, path)
        print(f" Context: {label(chosen)} - saved. {_describe_vram_plan(arch, chosen, vram_gib)}")
