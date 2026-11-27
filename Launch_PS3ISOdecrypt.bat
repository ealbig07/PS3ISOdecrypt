@echo off
cd /d "%~dp0"
start "" powershell.exe -WindowStyle Hidden -STA -ExecutionPolicy Bypass -File "PS3Dec_GUI.ps1"