param(
  [Parameter(Mandatory)] [string] $PackageRoot,
  [Parameter(Mandatory)] [string] $PackageLabel,
  [Parameter(Mandatory)] [ValidateSet("Fresh", "ExistingDocuments")] [string] $StorageCase,
  [string] $ManagerShortcut
)

$ErrorActionPreference = 'Stop'
$PackageRoot = (Resolve-Path -LiteralPath $PackageRoot).Path
# path_provider_windows derives this from RoamingAppData and the EXE version
# resources. GitHub-hosted runners have a fresh, disposable Windows profile.
$appData = [Environment]::GetFolderPath('ApplicationData')
if (-not $appData) { throw 'Cannot locate the Windows application data folder.' }
$log = Join-Path $appData 'ze-kal/KolHaShiurim/logs/app_log.txt'

# This check seeds a synthetic Documents fixture. Never run it on a workstation
# or a self-hosted runner. Refuse to touch existing Documents data.
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
  throw 'Storage smoke requires a disposable GitHub-hosted runner.'
}
$documents = [Environment]::GetFolderPath('MyDocuments')
if (-not $documents -or -not (Test-Path -LiteralPath $documents -PathType Container)) {
  throw 'Cannot locate the runner Documents directory.'
}
$names = @('kol_hashiurim.sqlite', 'torah_shiurim.sqlite')
$suffixes = @('', '-wal', '-shm', '-journal')
foreach ($name in $names) {
  foreach ($suffix in $suffixes) {
    if (Test-Path -LiteralPath (Join-Path $documents "$name$suffix")) {
      throw 'Refusing to use a Documents profile that already has app data.'
    }
  }
}
$fixtureRoot = Join-Path $env:RUNNER_TEMP 'khs-storage-smoke'
$freshAppData = Join-Path $fixtureRoot 'fresh'
$existingAppData = Join-Path $fixtureRoot 'existing'
$freshDb = Join-Path $freshAppData 'KolHaShiurim/data/kol_hashiurim.sqlite'
$dbProbe = Join-Path $PSScriptRoot 'smoke-sqlite.py'
$existingDb = Join-Path $documents 'torah_shiurim.sqlite'
$currentDocumentsDb = Join-Path $documents 'kol_hashiurim.sqlite'
$previousAppData = $env:LOCALAPPDATA
if ($StorageCase -eq 'Fresh') {
  if (Test-Path -LiteralPath $fixtureRoot) { throw 'Storage smoke fixture already exists.' }
  [void](New-Item -ItemType Directory -Path $freshAppData)
  $env:LOCALAPPDATA = $freshAppData
  $expectedDb = $freshDb
  $unexpectedDbs = @($existingDb, $currentDocumentsDb)
} else {
  if (-not (Test-Path -LiteralPath $freshDb -PathType Leaf)) { throw 'Fresh fixture missing.' }
  [void](New-Item -ItemType Directory -Path $existingAppData)
  $env:LOCALAPPDATA = $existingAppData
  $expectedDb = $existingDb
  $unexpectedDbs = @($currentDocumentsDb, (Join-Path $existingAppData 'KolHaShiurim/data/kol_hashiurim.sqlite'))
}

function Assert-DatabaseLocation {
  param([string] $Case)
  if (-not (Test-Path -LiteralPath $expectedDb -PathType Leaf) -or
      (Get-Item -LiteralPath $expectedDb).Length -le 0) {
    throw "$Case did not have its expected database."
  }
  & python $dbProbe $expectedDb check
  if ($LASTEXITCODE -ne 0) { throw "$Case could not read the expected SQLite data." }
  foreach ($path in $unexpectedDbs) {
    foreach ($suffix in $suffixes) {
      if (Test-Path -LiteralPath "$path$suffix") { throw "$Case created a database at an unexpected location." }
    }
  }
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;
public static class SmokeWindow {
    [DllImport("user32.dll", EntryPoint = "PostMessageW", ExactSpelling = true, SetLastError = true)]
    public static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    public static extern uint GetLongPathNameW(string path, StringBuilder buffer, uint capacity);
}

public sealed class SmokeShortcut {
    private const int ReadOnly = 0;
    private const uint RawPath = 4;
    private const int BufferSize = 32768;

    // IShellLinkW vtable prefix, through GetArguments. Keep the unused slots
    // in order so reads dispatch to the corresponding Windows API methods.
    [ComImport, Guid("000214F9-0000-0000-C000-000000000046")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellLinkW {
        [PreserveSig] int GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder output,
                                  int count, IntPtr findData, uint flags);
        [PreserveSig] int GetIDList(out IntPtr pidl);
        [PreserveSig] int SetIDList(IntPtr pidl);
        [PreserveSig] int GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder output,
                                         int count);
        [PreserveSig] int SetDescription([MarshalAs(UnmanagedType.LPWStr)] string description);
        [PreserveSig] int GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder output,
                                              int count);
        [PreserveSig] int SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string directory);
        [PreserveSig] int GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder output,
                                       int count);
    }

    private SmokeShortcut(string target, string arguments, string workingDirectory) {
        TargetPath = target;
        Arguments = arguments;
        WorkingDirectory = workingDirectory;
    }

    public string TargetPath { get; private set; }
    public string Arguments { get; private set; }
    public string WorkingDirectory { get; private set; }

    public static SmokeShortcut Read(string path) {
        var clsid = new Guid("00021401-0000-0000-C000-000000000046");
        object instance = Activator.CreateInstance(Type.GetTypeFromCLSID(clsid, true));
        try {
            // Load this existing file explicitly. Do not ask the shell to
            // resolve, repair, or save the shortcut as part of inspection.
            ((IPersistFile)instance).Load(path, ReadOnly);
            var link = (IShellLinkW)instance;
            var target = new StringBuilder(BufferSize);
            var arguments = new StringBuilder(BufferSize);
            var directory = new StringBuilder(BufferSize);
            int targetResult = link.GetPath(target, target.Capacity, IntPtr.Zero, RawPath);
            int argumentsResult = link.GetArguments(arguments, arguments.Capacity);
            int directoryResult = link.GetWorkingDirectory(directory, directory.Capacity);
            if (targetResult != 0 || argumentsResult < 0 || directoryResult < 0) {
                throw new InvalidOperationException(string.Format(
                    "Shell link getters: GetPath=0x{0:X8}, GetArguments=0x{1:X8}, GetWorkingDirectory=0x{2:X8}.",
                    targetResult, argumentsResult, directoryResult));
            }
            return new SmokeShortcut(target.ToString(), arguments.ToString(), directory.ToString());
        } finally {
            Marshal.FinalReleaseComObject(instance);
        }
    }
}
'@

function Get-ComparableShortcutPath {
  param([string] $Path)
  if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
  # Shell link getters and the install command can name the same path using
  # different casing, environment variables, or DOS short names.
  $expanded = [Environment]::ExpandEnvironmentVariables($Path)
  if (-not [IO.Path]::IsPathFullyQualified($expanded)) { return '' }
  $full = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($expanded))
  $size = [SmokeWindow]::GetLongPathNameW($full, $null, 0)
  if ($size -eq 0) { return $full }
  $long = [Text.StringBuilder]::new([int]$size)
  $length = [SmokeWindow]::GetLongPathNameW($full, $long, $size)
  if ($length -eq 0 -or $length -ge $size) { return $full }
  return [IO.Path]::TrimEndingDirectorySeparator($long.ToString())
}

if ($ManagerShortcut) {
  $shortcutFile = Get-Item -LiteralPath $ManagerShortcut
  if ($shortcutFile.PSIsContainer -or $shortcutFile.Extension -ne '.lnk' -or
      $shortcutFile.Length -eq 0) {
    throw "Expected a nonempty installed Manager .lnk file at [$ManagerShortcut]."
  }
  $ManagerShortcut = $shortcutFile.FullName
  try {
    $shortcut = [SmokeShortcut]::Read($ManagerShortcut)
  } catch {
    throw "Could not read installed Manager shortcut [$ManagerShortcut] ($($shortcutFile.Length) bytes): $($_.Exception.GetBaseException().Message)"
  }
  $expectedTarget = Join-Path $PackageRoot 'kol_hashiurim.exe'
  $target = [string]$shortcut.TargetPath
  $arguments = [string]$shortcut.Arguments
  $workingDirectory = [string]$shortcut.WorkingDirectory
  $targetMatches = [string]::Equals(
    (Get-ComparableShortcutPath $target), (Get-ComparableShortcutPath $expectedTarget),
    [StringComparison]::OrdinalIgnoreCase)
  $workingDirectoryMatches = [string]::Equals(
    (Get-ComparableShortcutPath $workingDirectory), (Get-ComparableShortcutPath $PackageRoot),
    [StringComparison]::OrdinalIgnoreCase)
  $hasArguments = -not [string]::IsNullOrEmpty($arguments)
  if (-not $targetMatches -or $hasArguments -or -not $workingDirectoryMatches) {
    throw "Installed Manager shortcut [$ManagerShortcut] mismatch: targetMatches=$targetMatches, hasArguments=$hasArguments, workingDirectoryMatches=$workingDirectoryMatches. Target=[$target] (expected [$expectedTarget]); arguments=[$arguments]; working directory=[$workingDirectory] (expected [$PackageRoot])."
  }
}

function Wait-ForWindowVisibility {
  param([Diagnostics.Process] $AppProcess, [bool] $Visible, [string] $Case)
  $deadline = [Diagnostics.Stopwatch]::StartNew()
  while ($deadline.Elapsed.TotalSeconds -lt 12) {
    $AppProcess.Refresh()
    if ($AppProcess.HasExited) { throw "$Case exited instead of reusing its window." }
    if (($AppProcess.MainWindowHandle -ne [IntPtr]::Zero) -eq $Visible) { return }
    Start-Sleep -Milliseconds 100
  }
  throw "$Case did not switch to expected window visibility ($Visible)."
}

function Invoke-ManagerDuplicate {
  param([string] $File, [switch] $Silent, [switch] $ShortSilent)
  $start = @{ FilePath = $File; PassThru = $true }
  if ([IO.Path]::GetExtension($File) -ne '.lnk') {
    $start.WorkingDirectory = $PackageRoot
  }
  if ($Silent) { $start.ArgumentList = '--silent' }
  if ($ShortSilent) { $start.ArgumentList = '-s' }
  $duplicate = Start-Process @start
  if (-not $duplicate) { throw 'Shell did not return a process for the second launch.' }
  try {
    if (-not $duplicate.WaitForExit(6000)) { throw 'Second manager did not exit.' }
    if ($duplicate.ExitCode -ne 0) { throw "Second manager failed: $($duplicate.ExitCode)." }
  } finally {
    if (-not $duplicate.HasExited) { $duplicate.Kill() }
    $duplicate.Dispose()
  }
}

function Get-ManagerRestoreCount {
  if (Test-Path -LiteralPath $log) {
    try {
      return @(Select-String -LiteralPath $log -Encoding UTF8 -SimpleMatch 'Manager restored by second launch.').Count
    } catch [System.IO.IOException] {}
  }
  return 0
}

function Assert-ManagerRestore {
  param([string] $File, [Diagnostics.Process] $AppProcess, [string] $Case)
  $previousCount = Get-ManagerRestoreCount
  Invoke-ManagerDuplicate -File $File
  Wait-ForWindowVisibility -AppProcess $AppProcess -Visible $true -Case $Case
  $timer = [Diagnostics.Stopwatch]::StartNew()
  while ((Get-ManagerRestoreCount) -le $previousCount) {
    if ($timer.Elapsed.TotalSeconds -ge 12) {
      throw "$Case revealed the window without going through the manager's restore handler."
    }
    Start-Sleep -Milliseconds 100
  }
  $managers = @(Get-Process -Name 'kol_hashiurim' -ErrorAction SilentlyContinue)
  if ($managers.Count -ne 1 -or $managers[0].Id -ne $AppProcess.Id) {
    throw "$Case did not keep exactly the original manager process."
  }
}

function Test-ManagerReactivation {
  param([string] $File, [Diagnostics.Process] $AppProcess, [string] $Case)
  # A second Startup entry must not reveal the manager.
  Invoke-ManagerDuplicate -File $File -Silent
  Invoke-ManagerDuplicate -File $File -ShortSilent
  $quiet = [Diagnostics.Stopwatch]::StartNew()
  do {
    $AppProcess.Refresh()
    if ($AppProcess.HasExited -or $AppProcess.MainWindowHandle -ne [IntPtr]::Zero -or
        (Get-ManagerRestoreCount) -ne 0) {
      throw "$Case did not remain alive and hidden after silent duplicates."
    }
    Start-Sleep -Milliseconds 100
  } while ($quiet.Elapsed.TotalSeconds -lt 1)
  $launchPaths = @($File)
  if ($ManagerShortcut) { $launchPaths += $ManagerShortcut }
  $previousLaunch = $null
  foreach ($launch in $launchPaths) {
    $launchCase = "$Case via $([IO.Path]::GetFileName($launch))"
    if ($previousLaunch) {
      if (-not [SmokeWindow]::PostMessage($AppProcess.MainWindowHandle, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)) {
        throw "$launchCase could not send WM_CLOSE to the original window."
      }
      Wait-ForWindowVisibility -AppProcess $AppProcess -Visible $false -Case $launchCase
    }
    Assert-ManagerRestore -File $launch -AppProcess $AppProcess -Case $launchCase
    if (-not [SmokeWindow]::PostMessage($AppProcess.MainWindowHandle, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)) {
      throw "$launchCase could not send WM_CLOSE to the original window."
    }
    Wait-ForWindowVisibility -AppProcess $AppProcess -Visible $false -Case $launchCase
    Assert-ManagerRestore -File $launch -AppProcess $AppProcess -Case $launchCase
    Write-Host "PASS: $launchCase restored the original manager through its sign-in path."
    $previousLaunch = $launch
  }
}

function Test-PackagedStartup {
  param([string] $Exe, [string] $Mode, [switch] $Silent, [switch] $ActivateImmediately)
  $file = Join-Path $PackageRoot $Exe
  if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing $file" }
  # Require fresh evidence for every PID, even when packages share a log path.
  if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log -Force }
  $start = @{ FilePath = $file; WorkingDirectory = $PackageRoot; PassThru = $true }
  if ($Silent) { $start.ArgumentList = '--silent' }
  $process = Start-Process @start
  $case = "$PackageLabel / $Exe (silent=$($Silent.IsPresent), PID=$($process.Id))"
  try {
    if ($ActivateImmediately) {
      # Let the first process claim the instance before launching the second.
      # Do not wait for a Dart frame or for silent initialization to complete.
      $mutexWait = [Diagnostics.Stopwatch]::StartNew()
      do {
        $mutex = $null
        if ([Threading.Mutex]::TryOpenExisting('KolHaShiurim.single.instance.mutex', [ref] $mutex)) {
          $mutex.Dispose()
          break
        }
        if ($mutexWait.Elapsed.TotalSeconds -ge 5) { throw "$case did not claim the manager mutex." }
        Start-Sleep -Milliseconds 20
      } while ($true)
      Invoke-ManagerDuplicate -File $file
    }
    $expectVisible = -not $Silent -or $ActivateImmediately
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
      if ($sawLog -and ($visible -eq $expectVisible)) {
        if ($null -eq $healthySince) { $healthySince = $timer.Elapsed }
        if (($timer.Elapsed - $healthySince).TotalSeconds -ge 3) {
          Write-Host "PASS: $case wrote its first-frame marker and remained alive with expected visibility."
          Assert-DatabaseLocation -Case $case
          if ($ActivateImmediately -and (Get-ManagerRestoreCount) -lt 1) {
            throw "$case did not handle the early restore request in Dart."
          }
          if ($Mode -eq 'manager' -and $Silent -and -not $ActivateImmediately) {
            Test-ManagerReactivation -File $file -AppProcess $process -Case $case
          }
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

$seededPaths = [System.Collections.Generic.List[string]]::new()
try {
  if ($StorageCase -eq 'ExistingDocuments') {
    # Copy only the disposable fixture created by the preceding ZIP smoke.
    # Include any WAL left by process cleanup so SQLite can replay it normally.
    foreach ($suffix in $suffixes) {
      if (Test-Path -LiteralPath "$freshDb$suffix" -PathType Leaf) {
        Copy-Item -LiteralPath "$freshDb$suffix" -Destination "$existingDb$suffix"
        $seededPaths.Add("$existingDb$suffix")
      }
    }
  }
  if ($StorageCase -eq 'ExistingDocuments') {
    & python $dbProbe $expectedDb seed
    if ($LASTEXITCODE -ne 0) { throw 'Could not seed the synthetic legacy database.' }
  }
  Test-PackagedStartup -Exe 'kol_hashiurim.exe' -Mode 'manager'
  Test-PackagedStartup -Exe 'kol_hashiurim.exe' -Mode 'manager' -Silent
  Test-PackagedStartup -Exe 'kol_hashiurim.exe' -Mode 'manager' -Silent -ActivateImmediately
  Test-PackagedStartup -Exe 'kol_hashiurim_uploader.exe' -Mode 'uploader'
  if ($StorageCase -eq 'ExistingDocuments') {
    & python $dbProbe $expectedDb check-marker
    if ($LASTEXITCODE -ne 0) { throw 'Legacy fixture did not retain its marker.' }
  }
  Write-Host "PASS: $PackageLabel both executables started using the expected $StorageCase database location without creating a competing database."
} finally {
  $env:LOCALAPPDATA = $previousAppData
  if ($seededPaths.Count -gt 0) {
    # SQLite may create new sidecars during the test; this profile was checked
    # above and the only files removed are the synthetic fixture and its sidecars.
    foreach ($suffix in $suffixes) {
      if (Test-Path -LiteralPath "$existingDb$suffix") { Remove-Item -LiteralPath "$existingDb$suffix" -Force }
    }
  }
}
