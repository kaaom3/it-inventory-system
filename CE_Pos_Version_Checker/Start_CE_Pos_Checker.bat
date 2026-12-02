@echo off
title CE_Pos Version Checker
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0CE_Pos_Version_Checker.ps1"
