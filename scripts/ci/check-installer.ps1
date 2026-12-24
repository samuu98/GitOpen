# Checks that a built Windows installer updates the latest published release:
# the new version starts and still has the repository the old one had.
# It installs GitOpen for the current user, so it runs only in CI.
#
# Usage: scripts/ci/check-installer.ps1 INSTALLER.exe VERSION
param(
  [Parameter(Mandatory)] [string] $Installer,
  [Parameter(Mandatory)] [string] $Version
)
$ErrorActionPreference = 'Stop'
if (-not $env:CI) { throw 'This installs GitOpen over the one in use: run it only in CI.' }

$exe = "$env:LOCALAPPDATA\Programs\GitOpen\gitopen.exe"
$data = "$env:APPDATA\GitOpen\GitOpen"
$log = "$data\gitopen.log"
$database = "$data\GitOpen\state.db"

function Install-GitOpen([string] $Path) {
  $setup = Start-Process $Path -PassThru -ArgumentList `
    '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER'
  # Not `-Wait`: it also waits for the app the installer starts.
  $null = $setup.Handle
  $setup.WaitForExit()
  if ($setup.ExitCode -ne 0) { throw "$Path ended with exit code $($setup.ExitCode)" }
}

function Get-InstalledVersion {
  ((Get-Item $exe).VersionInfo.ProductVersion -split '\+')[0]
}

# The installer starts the app by itself, as an update does.
function Wait-Log([string] $Text) {
  for ($i = 0; $i -lt 60; $i++) {
    if ((Test-Path $log) -and (Select-String $log -Pattern $Text -SimpleMatch -Quiet)) { return }
    Start-Sleep 1
  }
  if (Test-Path $log) { Get-Content $log -Tail 80 }
  throw "The app did not log '$Text'"
}

function Stop-GitOpen {
  Get-Process gitopen | Stop-Process -Force
  while (Get-Process gitopen -ErrorAction SilentlyContinue) { Start-Sleep -Milliseconds 200 }
}

$old = Join-Path $env:RUNNER_TEMP 'published'
gh release download --repo samuu98/GitOpen --pattern 'GitOpen-Setup-*.exe' --dir $old
if ($LASTEXITCODE -ne 0) { throw 'The published installer could not be downloaded' }
Install-GitOpen (Get-ChildItem "$old\*.exe").FullName
Wait-Log 'GitOpen starting'
for ($i = 0; $i -lt 30 -and -not (Test-Path $database); $i++) { Start-Sleep 1 }
Start-Sleep 5
$before = Get-InstalledVersion
Stop-GitOpen
Write-Host "Published version $before started"

# A repository opened in the old version.
@'
import json, sqlite3, sys
now = '2026-01-01T00:00:00.000Z'
with sqlite3.connect(sys.argv[1]) as db:
    db.execute(
        'INSERT INTO repositories (id, path, display_name, last_opened_utc,'
        ' tab_order, created_utc) VALUES (?, ?, ?, ?, 0, ?)',
        ('ci', sys.argv[2], 'kept-by-the-update', now, now))
    db.execute(
        'INSERT OR REPLACE INTO settings VALUES (?, ?)',
        ('last_active_repo', json.dumps('ci')))
'@ | python - $database (Get-Location).Path
if ($LASTEXITCODE -ne 0) { throw 'The repository could not be added' }
Remove-Item $log

Install-GitOpen (Resolve-Path $Installer).Path
if ((Get-InstalledVersion) -ne $Version) {
  throw "The installed version is $(Get-InstalledVersion), not $Version"
}
Wait-Log 'GitOpen starting'
Wait-Log 'loading all sections for kept-by-the-update'
Start-Sleep 10
$app = Get-Process gitopen -ErrorAction SilentlyContinue
if (-not $app -or -not $app.Responding -or $app.MainWindowHandle -eq 0) {
  throw 'The updated app has no window that responds'
}
Stop-GitOpen
Write-Host "Updated from $before to $Version, with the repository kept"
