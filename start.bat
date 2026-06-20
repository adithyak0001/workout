@echo off
title SUPERHUMAN LAB Workout Tracker
echo ==============================================
echo   STARTING WORKOUT TRACKER DATABASE SERVER
echo ==============================================
echo.
start powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1
echo Waiting 2 seconds for server boot...
timeout /t 2 >nul
echo Opening dashboard at http://localhost:8080...
start http://localhost:8080
echo.
echo ==============================================
echo   SUCCESS: Server is running in the background.
echo   To shut down, close the PowerShell window.
echo ==============================================
pause
