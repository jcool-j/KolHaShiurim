param(
  [Parameter(Mandatory)] [string] $Setup,
  [Parameter(Mandatory)] [string] $PackageRoot
)

$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
  throw 'Uninstall smoke requires a disposable GitHub-hosted runner.'
}

$Setup = (Resolve-Path -LiteralPath $Setup).Path
$PackageRoot = (Resolve-Path -LiteralPath $PackageRoot).Path
$tempPrefix = (Resolve-Path -LiteralPath $env:RUNNER_TEMP).Path.TrimEnd('\') + '\'
if (-not $PackageRoot.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase)) {
  throw 'Uninstall smoke needs an installation under RUNNER_TEMP.'
}

$roaming = [Environment]::GetFolderPath('ApplicationData')
$local = [Environment]::GetFolderPath('LocalApplicationData')
$documents = [Environment]::GetFolderPath('MyDocuments')
if (-not $roaming -or -not $local -or -not $documents) {
  throw 'Uninstall smoke could not locate all profile folders.'
}

# The preceding startup smoke has already written the real app log. Preserve its
# contents, plus synthetic files in current, legacy and out-of-scope locations.
$appLog = Join-Path $roaming 'ze-kal/KolHaShiurim/logs/app_log.txt'
$fixtures = @(
  (Join-Path $local 'KolHaShiurim/data/kol_hashiurim.sqlite'),
  (Join-Path $local 'KolHaShiurim/data/kol_hashiurim.sqlite-wal'),
  (Join-Path $local 'KolHaShiurim/waiting-room/smoke-recording.mp3'),
  (Join-Path $documents 'torah_shiurim.sqlite'),
  (Join-Path $documents 'KolHaShiurim/waiting-room/smoke-recording.mp3'),
  (Join-Path $documents 'khs-smoke-backup.json'),
  (Join-Path $env:RUNNER_TEMP 'khs-smoke-lessons/source.mp3')
)
foreach ($path in $fixtures) {
  if (Test-Path -LiteralPath $path) { throw "Refusing to overwrite $path" }
}
foreach ($path in $fixtures) {
  [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path))
  Set-Content -LiteralPath $path -Value 'disposable uninstall smoke fixture' -Encoding UTF8
}
$hashes = @{}
foreach ($path in ($fixtures + $appLog)) {
  $hashes[$path] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
}

function Assert-DataRetained([string] $Case) {
  foreach ($path in $hashes.Keys) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
        (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $hashes[$path]) {
      throw "$Case modified or removed $path"
    }
  }
}

function Get-Uninstaller {
  $items = @(Get-ChildItem -LiteralPath $PackageRoot -Filter 'unins*.exe' -File)
  if ($items.Count -ne 1) { throw 'Expected exactly one installed uninstaller.' }
  return $items[0].FullName
}

# Inno runs the actual confirmation in its temporary second-phase child.
# Send the native dialog a No command only if that child belongs to our process.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class UninstallSmokeDialog {
    public delegate bool EnumProc(IntPtr hwnd, IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr data);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetClassName(IntPtr hwnd, StringBuilder name, int size);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] static extern IntPtr GetDlgItem(IntPtr hwnd, int id);
    [DllImport("user32.dll", SetLastError = true)]
    static extern bool PostMessage(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);

    public static bool Decline(uint childPid) {
        bool clicked = false;
        EnumWindows((hwnd, data) => {
            uint pid;
            GetWindowThreadProcessId(hwnd, out pid);
            if (pid != childPid || !IsWindowVisible(hwnd)) return true;
            var name = new StringBuilder(64);
            GetClassName(hwnd, name, name.Capacity);
            if (name.ToString() != "#32770" || GetDlgItem(hwnd, 6) == IntPtr.Zero) return true;
            IntPtr no = GetDlgItem(hwnd, 7); // IDNO
            if (no == IntPtr.Zero) return true;
            clicked = PostMessage(hwnd, 0x0111, new IntPtr(7), no); // WM_COMMAND / BN_CLICKED
            return !clicked;
        }, IntPtr.Zero);
        return clicked;
    }
}
'@

$locations = @(
  '%LOCALAPPDATA%\KolHaShiurim\data',
  '%LOCALAPPDATA%\KolHaShiurim\waiting-room',
  '%APPDATA%\ze-kal\KolHaShiurim\logs',
  'Documents'
)
$interactiveLog = Join-Path $env:RUNNER_TEMP 'khs-uninstall-interactive.log'
$uninstaller = Get-Uninstaller
$manager = Join-Path $PackageRoot 'kol_hashiurim.exe'
$uploader = Join-Path $PackageRoot 'kol_hashiurim_uploader.exe'
$process = Start-Process -FilePath $uninstaller -ArgumentList "/NORESTART /NOSTYLE /LOG=`"$interactiveLog`"" -PassThru
try {
  $timer = [Diagnostics.Stopwatch]::StartNew()
  $dismissed = $false
  while ($timer.Elapsed.TotalSeconds -lt 20 -and -not $process.HasExited) {
    if (Test-Path -LiteralPath $interactiveLog -PathType Leaf) {
      $text = Get-Content -LiteralPath $interactiveLog -Raw -Encoding UTF8
      $found = @($locations | Where-Object { $text -and $text.Contains($_) })
      if ($found.Count -eq $locations.Count) {
        $child = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($process.Id) AND Name='_unins.tmp'"
        if ($child -and [UninstallSmokeDialog]::Decline($child.ProcessId)) {
          $dismissed = $true
          break
        }
      }
    }
    Start-Sleep -Milliseconds 250
  }
  if (-not $dismissed) { throw 'Could not find and decline the uninstall disclosure dialog.' }
  if (-not $process.WaitForExit(10000) -or $process.ExitCode -ne 1) {
    throw 'Declining uninstall did not report the expected cancellation.'
  }
  if (-not (Test-Path -LiteralPath $manager) -or -not (Test-Path -LiteralPath $uploader)) {
    throw 'Declining uninstall removed the installed package.'
  }
  Assert-DataRetained 'Declined uninstall'
  Write-Host 'PASS: interactive uninstall disclosed retained data and cancellation left the package and data intact.'
} finally {
  if (-not $process.HasExited) { $process.Kill($true) }
  $process.Dispose()
}

foreach ($mode in @('/SILENT', '/VERYSILENT')) {
  if ($mode -eq '/VERYSILENT') {
    $installArgs = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /TASKS="" /DIR="' + $PackageRoot + '"'
    $install = Start-Process -FilePath $Setup -ArgumentList $installArgs -Wait -PassThru
    if ($install.ExitCode -ne 0) { throw "Reinstall failed with exit $($install.ExitCode)." }
    $install.Dispose()
  }
  $uninstaller = Get-Uninstaller
  $log = Join-Path $env:RUNNER_TEMP ('khs-uninstall-' + $mode.TrimStart('/') + '.log')
  # Do not suppress message boxes: an unintended prompt must time out the test.
  $process = Start-Process -FilePath $uninstaller -ArgumentList "$mode /NORESTART /LOG=`"$log`"" -PassThru
  try {
    if (-not $process.WaitForExit(30000) -or $process.ExitCode -ne 0) {
      throw "$mode uninstall did not complete successfully without input."
    }
    $text = Get-Content -LiteralPath $log -Raw -Encoding UTF8
    foreach ($location in $locations) {
      if ($text.Contains($location)) { throw "$mode unexpectedly logged the interactive disclosure." }
    }
    if ((Test-Path -LiteralPath $manager) -or (Test-Path -LiteralPath $uploader)) {
      throw "$mode did not remove the installed package."
    }
    # The Inno bootstrap exits just before its child deletes unins*.exe.
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ((Test-Path -LiteralPath $uninstaller) -and $timer.Elapsed.TotalSeconds -lt 10) {
      Start-Sleep -Milliseconds 100
    }
    if (Test-Path -LiteralPath $uninstaller) { throw "$mode left the uninstaller behind." }
    Assert-DataRetained "$mode uninstall"
    Write-Host "PASS: $mode removed the installed package without a prompt or data changes."
  } finally {
    if (-not $process.HasExited) { $process.Kill($true) }
    $process.Dispose()
  }
}
