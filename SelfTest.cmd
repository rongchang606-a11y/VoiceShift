@echo off
setlocal
cd /d "%~dp0"
chcp 65001 >nul
set "PYTHONUTF8=1"
set "PYTHONNOUSERSITE=1"
if exist "..\.ai\Scripts\python.exe" (
    "..\.ai\Scripts\python.exe" launcher.py --test
) else (
    py -3.12 launcher.py --test
)
if errorlevel 1 echo See README.md for Python 3.12 setup.
pause
