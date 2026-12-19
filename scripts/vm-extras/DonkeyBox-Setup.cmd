@echo off
rem DonkeyBox, run once by the Windows answer file (specialize pass) from the install disc's donkeybox folder:
rem keep a copy of that folder and start DonkeyBox-Logon.cmd at every logon (All Users Startup folder).
rem It lives in a file because an answer-file command may be at most 259 characters long.
mkdir "C:\ProgramData\DonkeyBox" 2>nul
copy /y "%~dp0*.*" "C:\ProgramData\DonkeyBox\" >nul
copy /y "%~dp0DonkeyBox-Logon.cmd" "C:\ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp\" >nul
exit /b 0
