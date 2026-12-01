@echo off
chcp 65001 >nul
rem ============================================================
rem  Campus portal auto-login - single command entry
rem
rem    run.cmd            login once (same as: run.cmd login)
rem    run.cmd config     open the settings form (student id / password / carrier)
rem    run.cmd status     show status only, no login
rem    run.cmd logout     logout only (drops network), for self test
rem    run.cmd browser    probe portal page structure, no submit
rem    run.cmd test       self test: logout -> auto login
rem    run.cmd help       show help
rem
rem  This file is deliberately ASCII-only: cmd.exe decodes batch
rem  files with the active code page, and mixing UTF-8 Chinese
rem  with "chcp 65001" makes the parser lose its file offset
rem  (observed: comment lines executed as commands).
rem  All Chinese output comes from AutoLogin.ps1.
rem ============================================================
setlocal
set "ACTION=%~1"
if "%ACTION%"=="" set "ACTION=login"
set "PS1=%~dp0AutoLogin.ps1"

if not exist "%PS1%" goto :nofile
if /i "%ACTION%"=="login"   goto :login
if /i "%ACTION%"=="config"  goto :config
if /i "%ACTION%"=="status"  goto :status
if /i "%ACTION%"=="logout"  goto :logout
if /i "%ACTION%"=="browser" goto :browser
if /i "%ACTION%"=="test"    goto :test
goto :help

:login
title Portal AutoLogin - login
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS1%"
set "RC=%ERRORLEVEL%"
goto :done

:config
title Portal AutoLogin - settings
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Config-Form.ps1"
set "RC=%ERRORLEVEL%"
goto :done

:status
title Portal AutoLogin - status
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -StatusOnly
set "RC=%ERRORLEVEL%"
goto :done

:logout
title Portal AutoLogin - logout
echo  Logging out (network will drop) ...
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Logout -NoBrowser
set "RC=%ERRORLEVEL%"
goto :done

:browser
title Portal AutoLogin - browser probe
echo  Probing the portal page (read only, no submit) ...
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -TestBrowser
set "RC=%ERRORLEVEL%"
goto :done

:test
title Portal AutoLogin - self test
echo.
echo  ============================================================
echo   STEP 1/2 : logout  (network drops for a few seconds)
echo  ============================================================
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Logout -NoBrowser
echo.
echo  ============================================================
echo   STEP 2/2 : auto login  (what happens at boot)
echo  ============================================================
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS1%"
set "RC=%ERRORLEVEL%"
goto :done

:nofile
echo.
echo  [ERROR] AutoLogin.ps1 not found next to this file.
echo          Expected: %PS1%
set "RC=2"
goto :done

:help
echo.
echo  Usage: run.cmd [login^|config^|status^|logout^|browser^|test^|help]
echo.
echo    login    login once (default)
echo    config   open the settings form (student id / password / carrier)
echo    status   show status only, no login
echo    logout   logout only (drops network), for self test
echo    browser  probe portal page structure, no submit
echo    test     self test: logout then auto login
echo.
set "RC=0"
goto :done

:done
echo.
echo  ExitCode = %RC%   (0 = online/success, 1 = login failed, 2 = config error)
echo  Log file = %~dp0AutoLogin.log
echo.
rem Pause only when double-clicked (CMDCMDLINE contains run.cmd); stay silent when called from a script.
rem Pure cmd substring test on purpose: relying on find.exe breaks if a Unix find is earlier in PATH.
set "CL=%CMDCMDLINE%"
if /i not "%CL:run.cmd=%"=="%CL%" pause
exit /b %RC%
