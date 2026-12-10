param(
  [Parameter(Mandatory)] [string] $PackageRoot,
  [Parameter(Mandatory)] [string] $PackageLabel
)

$ErrorActionPreference = 'Stop'
$PackageRoot = (Resolve-Path -LiteralPath $PackageRoot).Path
# path_provider_windows derives this from RoamingAppData and the EXE version
# resources. GitHub-hosted runners have a fresh, disposable Windows profile.
$appData = [Environment]::GetFolderPath('ApplicationData')
if (-not $appData) { throw 'Cannot locate the Windows application data folder.' }
$log = Join-Path $appData 'ze-kal/KolHaShiurim/logs/app_log.txt'

function Test-PackagedStartup {
  param([string] $Exe, [string] $Mode, [switch] $Silent)
  $file = Join-Path $PackageRoot $Exe
  if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing $file" }
  # Require fresh evidence for every PID, even when packages share a log path.
  if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log -Force }
  $start = @{ FilePath = $file; WorkingDirectory = $PackageRoot; PassThru = $true }
  if ($Silent) { $start.ArgumentList = '--silent' }
  $process = Start-Process @start
  $case = "$PackageLabel / $Exe (silent=$($Silent.IsPresent), PID=$($process.Id))"
  try {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $healthySince = $null
    $sawLog = $false
    $visible = $false
    while ($timer.Elapsed.TotalSeconds -lt 60) {
      $process.Refresh()
      if ($process.HasExited) { throw "$case exited during startup: $($process.ExitCode)" }
      $visible = $process.MainWindowHandle -ne [IntPtr]::Zero
      if (-not $sawLog -and (Test-Path -LiteralPath $log)) {
        # A write may be in progress. Retry sharing violations within this deadline.
        try {
          $content = Get-Content -LiteralPath $log -Raw -Encoding UTF8
          $sawLog = $content -match "(?m)\[INFO\] Startup ready: $Mode\r?$"
        } catch [System.IO.IOException] {}
      }
      if ($sawLog -and ($visible -ne $Silent.IsPresent)) {
        if ($null -eq $healthySince) { $healthySince = $timer.Elapsed }
        if (($timer.Elapsed - $healthySince).TotalSeconds -ge 3) {
          Write-Host "PASS: $case wrote its first-frame marker and remained alive with expected visibility."
          return
        }
      } else { $healthySince = $null }
      Start-Sleep -Milliseconds 250
    }
    throw "$case did not stabilize within 60s (ready log=$sawLog; visible window=$visible)."
  } catch {
    if (Test-Path -LiteralPath $log) {
      [Console]::OutputEncoding = [Text.UTF8Encoding]::new()
      Get-Content -LiteralPath $log -Tail 40 -Encoding UTF8 | Write-Host
    }
    throw
  } finally {
    if (-not $process.HasExited) {
      $process.Kill()
      if (-not $process.WaitForExit(5000)) { throw "Cannot clean up $case" }
    }
    $process.Dispose()
  }
}

Test-PackagedStartup -Exe 'kol_hashiurim.exe' -Mode 'manager'
Test-PackagedStartup -Exe 'kol_hashiurim.exe' -Mode 'manager' -Silent
Test-PackagedStartup -Exe 'kol_hashiurim_uploader.exe' -Mode 'uploader'
