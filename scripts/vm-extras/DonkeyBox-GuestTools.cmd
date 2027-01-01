@echo off
rem DonkeyBox, run once as SYSTEM at the first Windows start (task "DonkeyBox guest tools", made by DonkeyBox-Setup.cmd):
rem install the VirtIO guest tools (the QEMU guest agent among them) unless they are in already, then remove the task.
rem The launcher's log says "guest agent answered" once this has worked.
sc query QEMU-GA >nul 2>&1 && goto done
"C:\ProgramData\DonkeyBox\virtio-win-guest-tools.exe" /install /quiet /norestart > "C:\ProgramData\DonkeyBox\guest-tools.log" 2>&1
sc query QEMU-GA >nul 2>&1 || exit /b 1
:done
schtasks /delete /f /tn "DonkeyBox guest tools" >nul 2>&1
del /q "C:\ProgramData\DonkeyBox\virtio-win-guest-tools.exe" >nul 2>&1
exit /b 0
