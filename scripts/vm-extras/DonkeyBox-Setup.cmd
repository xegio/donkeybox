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
rem Hibernate is NOT in the power menu: DonkeyBox hibernates Windows itself (lid closed with the Radeon, low battery)
rem and notes how it was running, so it only wakes on the same virtual hardware. A hibernate from the Start menu would
rem skip that note. Waking from sleep always asks for the password (the launcher also locks Windows before sleep).
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\FlyoutMenuSettings" /v ShowHibernateOption /t REG_DWORD /d 0 /f >nul
powercfg /setacvalueindex SCHEME_CURRENT SUB_NONE CONSOLELOCK 1
powercfg /setdcvalueindex SCHEME_CURRENT SUB_NONE CONSOLELOCK 1
rem The VirtIO guest tools (the guest agent the launcher talks to for sleep, hibernate, the black-screen check and the
rem battery warning), whatever the answer file says (gap list item 10): copied now from the VirtIO disc, installed at
rem the first start by a one-time task that runs as SYSTEM and removes itself. Skipped when the agent is already there.
for %%d in (D E F G H I J K L) do if exist "%%d:\virtio-win-guest-tools.exe" if not exist "C:\ProgramData\DonkeyBox\virtio-win-guest-tools.exe" copy /y "%%d:\virtio-win-guest-tools.exe" "C:\ProgramData\DonkeyBox\" >nul
if exist "C:\ProgramData\DonkeyBox\virtio-win-guest-tools.exe" schtasks /create /f /ru SYSTEM /sc onstart /tn "DonkeyBox guest tools" /tr "C:\ProgramData\DonkeyBox\DonkeyBox-GuestTools.cmd" >nul
rem This laptop's own drivers (exported from its factory Windows when the stick was built): Wi-Fi, Radeon,
rem fingerprint reader, cameras, audio. Installed now, so each works the moment the launcher hands it over.
if exist "%~dp0drivers" pnputil /add-driver "%~dp0drivers\*.inf" /subdirs /install > "C:\ProgramData\DonkeyBox\drivers.log" 2>&1
exit /b 0
