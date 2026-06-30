@echo off
REM One-click launcher for the toolcall-recover config UI.
REM Double-click this file (or make a desktop shortcut to it) to open the settings
REM page on localhost; adjust block limit / sensitivity and click Apply.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0open-config-ui.ps1" %*
