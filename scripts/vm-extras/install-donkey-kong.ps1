# DonkeyBox: Donkey Kong in one click inside the Windows VM. Runs from the DonkeyBox Extras disc at logon
# (DonkeyBox-Logon.cmd) until it has worked once for this user. Downloads MAME (official Windows build from
# github.com/mamedev/mame), copies your dkong.zip from the disc, puts "Donkey Kong" on the desktop.
# Log: %LOCALAPPDATA%\DonkeyBox\donkey-kong.log   Done marker: %LOCALAPPDATA%\DonkeyBox\dk-ok
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Windows PowerShell 5.1 downloads crawl while drawing a progress bar
$dir  = Join-Path $env:LOCALAPPDATA 'DonkeyBox'
$mame = Join-Path $dir 'MAME'
$done = Join-Path $dir 'dk-ok'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
if (Test-Path $done) { exit 0 }
Start-Transcript -Path (Join-Path $dir 'donkey-kong.log') -Append | Out-Null
try {
  $rom = Join-Path $PSScriptRoot 'roms\dkong.zip'
  if (-not (Test-Path $rom)) { throw "No dkong.zip on the DonkeyBox Extras disc ($rom)" }
  if (-not (Test-Path (Join-Path $mame 'mame.exe'))) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/mamedev/mame/releases/latest' -Headers @{ 'User-Agent' = 'DonkeyBox' }
    $asset = $rel.assets | Where-Object { $_.name -match '^mame\d+b_x64\.exe$' } | Select-Object -First 1
    if (-not $asset) { throw "No 64-bit Windows MAME in release $($rel.tag_name)" }
    $sfx = Join-Path $env:TEMP $asset.name
    Write-Host "Downloading $($asset.name) ($([math]::Round($asset.size / 1MB)) MB)"
    Invoke-WebRequest -UseBasicParsing -Uri $asset.browser_download_url -OutFile $sfx
    # A dropped connection can end the download early without an error. A cut-off self-extractor then shows a
    # "Can not open the file" box and waits for a click forever (seen in the practice VM), so check the size first.
    $got = (Get-Item $sfx).Length
    if ($got -ne $asset.size) { Remove-Item $sfx -Force; throw "MAME download stopped early ($got of $($asset.size) bytes)" }
    New-Item -ItemType Directory -Force -Path $mame | Out-Null
    $p = Start-Process -FilePath $sfx -ArgumentList "-o`"$mame`"", '-y' -Wait -PassThru   # 7-Zip self-extractor
    if ($p.ExitCode -ne 0 -or -not (Test-Path (Join-Path $mame 'mame.exe'))) { throw "MAME didn't unpack (exit $($p.ExitCode))" }
    Remove-Item $sfx -Force
  }
  New-Item -ItemType Directory -Force -Path (Join-Path $mame 'roms') | Out-Null
  Copy-Item $rom (Join-Path $mame 'roms\dkong.zip') -Force
  $lnk = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path ([Environment]::GetFolderPath('Desktop')) 'Donkey Kong.lnk'))
  $lnk.TargetPath = Join-Path $mame 'mame.exe'
  $lnk.Arguments = 'dkong -skip_gameinfo'
  $lnk.WorkingDirectory = $mame
  $lnk.IconLocation = (Join-Path $mame 'mame.exe') + ',0'
  $lnk.Save()
  # Check step: MAME must accept the ROM.
  $v = & (Join-Path $mame 'mame.exe') -rompath (Join-Path $mame 'roms') -verifyroms dkong 2>&1 | Out-String
  if ($LASTEXITCODE -ne 0) { throw "MAME doesn't accept the ROM: $v" }
  Set-Content -Path $done -Value (Get-Date -Format s)
  Write-Host 'OK: Donkey Kong is on the desktop.'
} catch {
  Write-Warning "$_ (trying again at the next logon)"
} finally { Stop-Transcript | Out-Null }
