$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new()

# Never install a driver on a workstation or a self-hosted runner. Nothing
# from the vendor is copied into the checkout or the released app packages.
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or
    $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:RUNNER_OS -ne 'Windows' -or $env:RUNNER_ARCH -ne 'X64' -or
    -not $env:RUNNER_TEMP) {
  throw 'VB-CABLE setup is limited to disposable x64 GitHub-hosted Windows runners.'
}

# Official vanilla VB-CABLE (donationware), Pack46 x64 3.5.2.0.
# https://vb-audio.com/Cable/ and https://vb-audio.com/Services/licensing.htm
$uri = 'https://download.vb-audio.com/Download_CABLE/VBCABLE_Driver_Pack46.zip'
$sha256 = 'bc44e8974191a5a2427d6c979e2dab08dbb09925f3f435dfa2f0ba3e45b6eb90'
$setupSignerSha256 = '6C37D5DDA6B7E880B38339E233689C302E7D26CCFDAC019B3C3F4BD16330A794'
$work = Join-Path $env:RUNNER_TEMP ('khs-vbcable-' + [Guid]::NewGuid().ToString('N'))
try {
  New-Item -ItemType Directory -Path $work | Out-Null
  $zip = Join-Path $work 'VBCABLE_Driver_Pack46.zip'
  Invoke-WebRequest -Uri $uri -MaximumRedirection 0 -TimeoutSec 60 -OutFile $zip
  $actual = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
  if ($actual -ne $sha256) { throw "VB-CABLE Pack46 SHA-256 mismatch: $actual" }
  $expanded = Join-Path $work 'Pack46'
  Expand-Archive -LiteralPath $zip -DestinationPath $expanded
  $setup = Join-Path $expanded 'VBCABLE_Setup_x64.exe'
  $catalog = Join-Path $expanded 'vbaudio_cable64_win10.cat'
  $signature = Get-AuthenticodeSignature -LiteralPath $setup
  if ($signature.Status -ne 'Valid' -or
      $signature.SignerCertificate.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256) -ne $setupSignerSha256) {
    throw "VB-CABLE setup signature did not match the pinned valid publisher: $($signature.Status)."
  }
  $signature = Get-AuthenticodeSignature -LiteralPath $catalog
  if ($signature.Status -ne 'Valid' -or
      $signature.SignerCertificate.Subject -notmatch 'CN=Microsoft Windows Hardware Compatibility Publisher(?:,|$)') {
    throw "VB-CABLE x64 catalog does not have the expected valid Microsoft signature: $($signature.Status)."
  }

  foreach ($name in @('AudioEndpointBuilder', 'Audiosrv')) {
    Set-Service -Name $name -StartupType Manual
    Start-Service -Name $name
  }
  $installer = Start-Process -FilePath $setup -ArgumentList '-i', '-h' -WorkingDirectory $expanded -PassThru
  if (-not $installer.WaitForExit(90000)) {
    Stop-Process -Id $installer.Id -Force -ErrorAction SilentlyContinue
    throw 'VB-CABLE silent setup timed out.'
  }
  if ($installer.ExitCode -ne 0) { throw "VB-CABLE silent setup quit with exit $($installer.ExitCode)." }

  # Refresh endpoint registration without rebooting the runner. A driver or
  # capture-only device is not sufficient: require a healthy render endpoint.
  Stop-Service -Name Audiosrv
  Restart-Service -Name AudioEndpointBuilder -Force
  Start-Service -Name Audiosrv
  $clock = [Diagnostics.Stopwatch]::StartNew()
  do {
    $endpoint = Get-PnpDevice -PresentOnly -Class AudioEndpoint -ErrorAction SilentlyContinue |
      Where-Object { $_.Status -eq 'OK' -and $_.FriendlyName -like 'CABLE Input*VB-Audio*' } |
      Select-Object -First 1
    if ($endpoint) {
      Write-Host "VB-CABLE render endpoint present: $($endpoint.FriendlyName)"
      return
    }
    Start-Sleep -Seconds 2
  } while ($clock.Elapsed.TotalSeconds -lt 35)
  throw 'No healthy VB-CABLE render endpoint registered without reboot. Native playback acceptance cannot run on this runner.'
} finally {
  if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
