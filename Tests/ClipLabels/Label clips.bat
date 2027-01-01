@echo off
rem Drag one or more test clips onto this file.
setlocal
cd /d "%~dp0"
if "%~1"=="" (
  echo Drag one or more test clips onto this file to label them.
  goto end
)
if not exist ".venv\ready.txt" (
  echo Setting up. This happens only once and needs the internet.
  where py >nul 2>nul && (py -3 -m venv .venv) || (python -m venv .venv)
  if not exist ".venv\Scripts\python.exe" (
    echo Python is missing. Install it from https://www.python.org/downloads/ and try again.
    goto end
  )
  ".venv\Scripts\python.exe" -m pip install --disable-pip-version-check -r requirements.txt
  if errorlevel 1 (
    echo The set-up didn't work. Please send a screenshot of this window.
    goto end
  )
  echo ready> ".venv\ready.txt"
)
".venv\Scripts\python.exe" label_clips.py %*
:end
echo.
pause
