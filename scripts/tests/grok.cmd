@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0fake-grok.ps1" %*
