param([Parameter(Mandatory)] [string] $FFmpeg)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new()
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or -not $env:RUNNER_TEMP) {
  throw 'Managed playback smoke requires a disposable GitHub-hosted Windows runner.'
}
$root = Join-Path $env:RUNNER_TEMP ('khs-managed-audio-' + [Guid]::NewGuid().ToString('N'))
$allowed = Join-Path $root 'סדרה מורשית'
try {
  New-Item -ItemType Directory -Path $allowed -Force | Out-Null
  $mp3 = Join-Path $allowed 'שיעור + # %23 (א).MP3'
  $wav = Join-Path $allowed 'שיעור + # %23 (ב).wav'
  $wizard = Join-Path $root 'Wizard.wav'
  # Generate synthetic tones without reading any recordings or user data.
  # Generate with simple ASCII output names, then use literal Unicode moves.
  & $FFmpeg -hide_banner -loglevel error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame (Join-Path $root 'fixture.mp3')
  if ($LASTEXITCODE -ne 0) { throw 'MP3 fixture generation failed.' }
  Move-Item -LiteralPath (Join-Path $root 'fixture.mp3') -Destination $mp3
  & $FFmpeg -hide_banner -loglevel error -f lavfi -i 'sine=frequency=660:duration=30' -c:a pcm_s16le $wizard
  if ($LASTEXITCODE -ne 0) { throw 'WAV fixture generation failed.' }
  Copy-Item -LiteralPath $wizard -Destination $wav
  Copy-Item -LiteralPath $mp3 -Destination (Join-Path $root 'Outside.mp3')
  [IO.File]::WriteAllText((Join-Path $allowed 'לא ניתן לפענח.mp3'), 'Invalid audio fixture')

  foreach ($name in @('AudioEndpointBuilder', 'Audiosrv')) {
    Set-Service -Name $name -StartupType Manual
    Start-Service -Name $name
  }
  Push-Location (Join-Path $PSScriptRoot '../../src')
  try {
    flutter test --no-pub -d windows integration_test/managed_playback_test.dart "--dart-define=KHS_PLAYBACK_FIXTURE=$root"
    if ($LASTEXITCODE -ne 0) { throw 'Native managed playback failed.' }
  } finally {
    Pop-Location
  }
} finally {
  if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
