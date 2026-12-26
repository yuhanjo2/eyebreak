@echo off
rem Eye break reminder launcher (runs in background, tray icon only)
start "" "%SystemRoot%\System32\conhost.exe" --headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0EyeBreak.ps1"
