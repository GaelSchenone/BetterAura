@echo off
rem BetterAura - port pessoal baseado em AURA v1.1.5 / VODKA 0.8.0 (GPL-3.0-or-later)
rem Perfil: GTX 1660 6 GB + Ryzen 3 4100 (4C/8T) + 16 GB de RAM
title BetterAura
if not exist "%~dp0game-dir.txt" (
  echo ================================================================
  echo  BetterAura - primeira vez / first time
  echo  Indique a pasta do jogo ^(a que tem game_scarlett_master.exe^).
  echo  Pick your game folder ^(the one with game_scarlett_master.exe^).
  echo ================================================================
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0bin\configure.ps1"
  if errorlevel 1 (
    echo.
    echo Nao foi possivel configurar a pasta do jogo. / Could not set the game folder.
    pause
    exit /b 1
  )
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0bin\launch-betteraura.ps1" -SeriesS %*
pause
