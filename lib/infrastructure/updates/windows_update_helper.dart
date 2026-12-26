/// Runs the downloaded installer once GitOpen has exited (it refuses to run
/// before). Every value arrives through the environment, so no path is ever
/// parsed as script. On failure the reason goes to a file and GitOpen starts
/// again; on success the installer itself starts the new version.
const windowsUpdateHelperScript = r"""
$ErrorActionPreference = 'Stop'
$app = Get-Process -Id $env:GITOPEN_UPDATE_PID
[void]$app.Handle
[IO.File]::WriteAllText($env:GITOPEN_UPDATE_READY, '')
try {
  # As long as it takes: GitOpen stays open while git works.
  $app.WaitForExit()
  $setup = [Diagnostics.Process]::Start(
    $env:GITOPEN_UPDATE_SETUP, $env:GITOPEN_UPDATE_FLAGS)
  $setup.WaitForExit()
  if ($setup.ExitCode -ne 0) {
    throw ('The installer stopped with code ' + $setup.ExitCode + '.')
  }
} catch {
  $reason = $_.Exception.GetBaseException().Message
  [IO.File]::WriteAllText($env:GITOPEN_UPDATE_FAILURE, $reason)
  if ($app.HasExited) {
    [void][Diagnostics.Process]::Start($env:GITOPEN_UPDATE_APP)
  }
}
# An antivirus may hold the installer for a moment after it exits.
for ($i = 0; $i -lt 20 -and (Test-Path $env:GITOPEN_UPDATE_DIR); $i++) {
  Remove-Item $env:GITOPEN_UPDATE_DIR -Recurse -Force -ErrorAction Ignore
  Start-Sleep -Milliseconds 250
}
""";
