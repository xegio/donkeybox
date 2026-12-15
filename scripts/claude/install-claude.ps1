# DonkeyBox: install Claude Code and the Claude desktop app for the signed-in Windows user.
# Runs at every logon from the All Users Startup folder until it has worked once for this user,
# so a VM that is still offline at first logon just tries again next time.
# Log: %LOCALAPPDATA%\DonkeyBox\claude-install.log   Done marker: %LOCALAPPDATA%\DonkeyBox\claude-ok
param([switch]$NoDesktop)
$ErrorActionPreference = 'Continue'
$dir  = Join-Path $env:LOCALAPPDATA 'DonkeyBox'
$done = Join-Path $dir 'claude-ok'
$log  = Join-Path $dir 'claude-install.log'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
if (Test-Path $done) { exit 0 }
Start-Transcript -Path $log -Append | Out-Null
Write-Host "DonkeyBox: installing Claude Code and the Claude desktop app (log: $log)"

# Offline first: the DonkeyBox stick put Claude Code and the desktop installer on the Windows ISO
# (copied to C:\ProgramData\DonkeyBox\claude during setup). No network needed then.
$local = Join-Path $env:ProgramData 'DonkeyBox\claude'
$bin = Join-Path $env:USERPROFILE '.local\bin'
if (Test-Path (Join-Path $local 'claude.exe')) {
  New-Item -ItemType Directory -Force -Path $bin | Out-Null
  Copy-Item (Join-Path $local 'claude.exe') (Join-Path $bin 'claude.exe') -Force
  Write-Host "Claude Code copied from the stick (offline)"
  $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
  if (-not (($userPath -split ';') -contains $bin)) {
    [Environment]::SetEnvironmentVariable('Path', $(if ([string]::IsNullOrEmpty($userPath)) { $bin } else { $userPath.TrimEnd(';') + ';' + $bin }), 'User')
  }
  $desktopOk = $NoDesktop
  $setupLocal = Join-Path $local 'Claude-Setup.exe'
  if (-not $NoDesktop -and (Test-Path $setupLocal)) {
    $p = Start-Process -FilePath $setupLocal -ArgumentList '--silent' -PassThru -Wait
    $desktopOk = ($p.ExitCode -eq 0) -or (Test-Path (Join-Path $env:LOCALAPPDATA 'AnthropicClaude'))
  }
  $fresh = '$env:Path = [Environment]::GetEnvironmentVariable(''Path'',''Machine'') + '';'' + [Environment]::GetEnvironmentVariable(''Path'',''User''); claude --version'
  $version = (& powershell.exe -NoProfile -Command $fresh 2>$null | Select-Object -First 1)
  if ($version -and $desktopOk) {
    Write-Host "OK (offline): claude --version -> $version; desktop app: $(if ($NoDesktop) {'skipped'} else {'installed'})"
    Set-Content -Path $done -Value "$(Get-Date -Format s) $version offline"
    Stop-Transcript | Out-Null; exit 0
  }
  Write-Warning "Offline install incomplete (claude: '$version', desktop: $desktopOk): trying online."
}

# Wait for the network (up to 5 minutes).
$online = $false
foreach ($i in 1..60) {
  try { Invoke-WebRequest -UseBasicParsing -Method Head -Uri 'https://claude.ai/install.ps1' -TimeoutSec 10 | Out-Null; $online = $true; break }
  catch { Start-Sleep -Seconds 5 }
}
if (-not $online) { Write-Warning 'No internet yet: trying again at the next logon.'; Stop-Transcript | Out-Null; exit 1 }

# 1. Claude Code, official native installer (no admin; lands in %USERPROFILE%\.local\bin, updates itself).
# Own process: the installer may call exit.
& powershell.exe -NoProfile -ExecutionPolicy Bypass -Command 'irm https://claude.ai/install.ps1 | iex'

# 2. PATH: the installer doesn't always add its folder. Put it in the user PATH for every new shell.
$bin = Join-Path $env:USERPROFILE '.local\bin'
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (-not (($userPath -split ';') -contains $bin)) {
  $newPath = if ([string]::IsNullOrEmpty($userPath)) { $bin } else { $userPath.TrimEnd(';') + ';' + $bin }
  [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
  Write-Host "Added $bin to the user PATH"
}

# 3. Claude desktop app: winget if it's ready, else the official download.
$desktop = -not $NoDesktop
$desktopOk = -not $desktop
if ($desktop) {
  $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
  if ($winget) {
    & winget.exe install --id Anthropic.Claude --exact --silent --scope user --accept-package-agreements --accept-source-agreements --disable-interactivity
    $desktopOk = ($LASTEXITCODE -eq 0 -or $LASTEXITCODE -eq -1978335189)   # 0x8A15002B: already installed
  }
  if (-not $desktopOk) {
    $setup = Join-Path $env:TEMP 'Claude-Setup.exe'
    try {
      Invoke-WebRequest -UseBasicParsing -Uri 'https://claude.ai/claude-code/desktop-download?platform=win' -OutFile $setup
      $p = Start-Process -FilePath $setup -ArgumentList '--silent' -PassThru -Wait
      $desktopOk = ($p.ExitCode -eq 0)
    } catch { Write-Warning "Claude desktop download failed: $_" }
  }
  if (-not $desktopOk) {
    $desktopOk = [bool](Get-AppxPackage -Name '*Claude*' -ErrorAction SilentlyContinue) -or
                 (Test-Path (Join-Path $env:LOCALAPPDATA 'AnthropicClaude')) -or (Test-Path (Join-Path $env:LOCALAPPDATA 'Programs\Claude'))
  }
}

# 4. Check step: a new shell builds its PATH from the registry (machine + user), not from this process.
#    Do exactly that in a child process and ask it for claude --version.
$fresh = '$env:Path = [Environment]::GetEnvironmentVariable(''Path'',''Machine'') + '';'' + [Environment]::GetEnvironmentVariable(''Path'',''User''); claude --version'
$version = (& powershell.exe -NoProfile -Command $fresh 2>$null | Select-Object -First 1)
if ($version -and $desktopOk) {
  Write-Host "OK: claude --version -> $version; desktop app: $(if ($desktop) {'installed'} else {'skipped'})"
  Set-Content -Path $done -Value "$(Get-Date -Format s) $version"
  Stop-Transcript | Out-Null; exit 0
}
Write-Warning "Not finished (claude: '$version', desktop app: $desktopOk): trying again at the next logon."
Stop-Transcript | Out-Null; exit 1
