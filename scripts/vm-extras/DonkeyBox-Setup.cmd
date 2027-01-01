@echo off
rem DonkeyBox, run once by the Windows answer file (specialize pass) from the install disc's donkeybox folder:
rem keep a copy of that folder and start DonkeyBox-Logon.cmd at every logon (All Users Startup folder).
rem It lives in a file because an answer-file command may be at most 259 characters long.
mkdir "C:\ProgramData\DonkeyBox" 2>nul
copy /y "%~dp0*.*" "C:\ProgramData\DonkeyBox\" >nul
copy /y "%~dp0DonkeyBox-Logon.cmd" "C:\ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp\" >nul
rem Sleep and hibernation work inside the VM (the launcher asks for them at lid close and low battery): hibernation
rem on, Hibernate shown in the power menu. Fast Startup off: it only half shuts down, and a real shutdown is what lets
rem the launcher power the laptop off and give the GPU a clean start next time.
powercfg /hibernate on
reg add "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Power" /v HiberbootEnabled /t REG_DWORD /d 0 /f >nul
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\FlyoutMenuSettings" /v ShowHibernateOption /t REG_DWORD /d 1 /f >nul
exit /b 0
