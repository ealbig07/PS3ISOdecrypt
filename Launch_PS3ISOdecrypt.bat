@echo off
start "" conhost.exe --headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0PS3Dec_GUI.ps1"
