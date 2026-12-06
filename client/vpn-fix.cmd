@echo off
title VPN-FIX (emergency off for ai-vps)
echo This opens a UAC prompt - press "Yes".
echo The result will be shown in a new black window (it stays open).
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0VPN-fix.ps1"
echo.
echo If UAC was cancelled - just run this file again.
echo All messages in Russian are shown in that black window.
pause
