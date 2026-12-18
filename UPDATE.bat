@echo off
rem Syncs this fork (origin) with upstream (Niko1221/Strata), pushes main, then runs START-HERE.bat --update.
setlocal
where git >nul 2>nul
if errorlevel 1 goto :run
if not exist "%~dp0.git" goto :run
git -C "%~dp0." remote get-url upstream >nul 2>nul
if errorlevel 1 goto :run
set "BRANCH="
for /f "delims=" %%B in ('git -C "%~dp0." symbolic-ref --short -q HEAD 2^>nul') do set "BRANCH=%%B"
if /i not "%BRANCH%"=="main" (
  echo  Not on branch main ^(on "%BRANCH%"^); skipping upstream fork sync.
  goto :run
)
for /f "delims=" %%S in ('git -C "%~dp0." status --porcelain --untracked-files=no 2^>nul') do (
  echo  Uncommitted changes in tracked files: commit or stash them first.
  goto :syncfail
)
echo  Syncing fork with origin and upstream ...
git -C "%~dp0." fetch origin main
if errorlevel 1 goto :syncfail
git -C "%~dp0." pull -q --ff-only origin main
if errorlevel 1 goto :syncfail
git -C "%~dp0." fetch upstream main
if errorlevel 1 goto :syncfail
git -C "%~dp0." merge-base --is-ancestor upstream/main HEAD >nul 2>nul
if errorlevel 1 (
  echo  Merging upstream/main into main ...
  git -C "%~dp0." merge --no-edit upstream/main
  if errorlevel 1 (
    git -C "%~dp0." merge --abort >nul 2>nul
    echo  Merge conflict with upstream/main ^(aborted; your repo is unchanged^).
    goto :syncfail
  )
) else (
  echo  Already up to date with upstream/main.
)
git -C "%~dp0." merge-base --is-ancestor HEAD origin/main >nul 2>nul
if errorlevel 1 (
  echo  Pushing updated main to origin ...
  git -C "%~dp0." push origin main
  if errorlevel 1 goto :syncfail
)
goto :run
:syncfail
echo  Fork sync failed. Nothing in Strata was updated.
if not defined STRATA_NO_PAUSE pause
exit /b 1
:run
endlocal
call "%~dp0START-HERE.bat" --update %*
exit /b %errorlevel%
