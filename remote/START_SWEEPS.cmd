@echo off
rem Starts the lambda sweeps that jobs.csv in this folder gives to this machine.
rem See README_START_SWEEPS.txt. Leave the window open while the sweeps run.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0code\remote\start_worker.ps1"
echo.
pause
