@echo off
rem DonkeyBox at logon: Donkey Kong and Claude for this user, each until it has worked once.
if not exist "%LOCALAPPDATA%\DonkeyBox\dk-ok" for %%d in (D E F G H I J K L) do if exist "%%d:\DBXEXTRAS.txt" start "DonkeyBox: Donkey Kong" /min powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%%d:\install-donkey-kong.ps1"
if exist "C:\ProgramData\DonkeyBox\install-claude.ps1" if not exist "%LOCALAPPDATA%\DonkeyBox\claude-ok" start "DonkeyBox: installing Claude" /min powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\DonkeyBox\install-claude.ps1"
