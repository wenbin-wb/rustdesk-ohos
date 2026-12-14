# Build the package AppGallery actually accepts: an .app (App Pack), not a .hap.
#
# AppGallery's upload rejects a HAP with "您所上传的软件包不是HarmonyOS应用后缀.app" -- the store takes
# the App Pack, which is the container of the module HAPs, produced by `assembleApp`. A HAP is for
# installing straight onto a device.
#
# Same narrowing as build_store.ps1: arm64 only, release signing, clean first, verify, restore.
param(
  [string]$Product = 'default'
)

$ErrorActionPreference = 'Stop'
$root = (Get-Location).Path
$hvigorLog = Join-Path $root 'out\hvigor.log'
$env:DEVECO_SDK_HOME = if ($env:DEVECO_SDK_HOME) { $env:DEVECO_SDK_HOME } else { 'D:\Program Files\Huawei\DevEco Studio\sdk' }

$profilePath = Join-Path $root 'entry\build-profile.json5'
$profileBackup = Join-Path $root 'out\entry-build-profile.json5.bak'
$x86 = Join-Path $root 'entry\libs\x86_64'
$x86Hidden = Join-Path $root 'out\store-build\x86_64-hidden'

New-Item -ItemType Directory -Force (Join-Path $root 'out\release') | Out-Null
Copy-Item $profilePath $profileBackup -Force

try {
  # arm64 only: abiFilters, and the prebuilt emulator library moved aside.
  $profile = Get-Content $profilePath -Raw
  $narrowed = [regex]::Replace($profile, '"abiFilters"\s*:\s*\[[^\]]*\]', "`"abiFilters`": [`n        `"arm64-v8a`"`n      ]")
  if ($narrowed -eq $profile) { throw 'could not find abiFilters in entry/build-profile.json5' }
  Set-Content -Path $profilePath -Value $narrowed -NoNewline
  if (Test-Path $x86) {
    New-Item -ItemType Directory -Force (Split-Path $x86Hidden) | Out-Null
    if (Test-Path $x86Hidden) { Remove-Item $x86Hidden -Recurse -Force }
    Move-Item $x86 $x86Hidden
    Write-Host 'x86_64 libs moved aside'
  }

  Write-Host '== hvigor clean' -ForegroundColor Cyan
  & .\hvigorw.bat clean --no-daemon *> $hvigorLog
  if ($LASTEXITCODE -ne 0) { throw "hvigor clean failed with exit code $LASTEXITCODE (see $hvigorLog)" }
  Select-String -Path $hvigorLog -Pattern 'BUILD SUCCESSFUL|BUILD FAILED' | ForEach-Object { $_.Line }

  Write-Host '== hvigor assembleApp (release)' -ForegroundColor Cyan
  & .\hvigorw.bat assembleApp --no-daemon --mode project -p product=$Product -p buildMode=release *> $hvigorLog
  Select-String -Path $hvigorLog -Pattern 'BUILD SUCCESSFUL|BUILD FAILED|Error Message' | ForEach-Object { $_.Line }
  if ($LASTEXITCODE -ne 0) { throw "hvigor assembleApp failed with exit code $LASTEXITCODE" }

  # assembleApp writes the pack at project level, not under entry/build.
  $app = Get-ChildItem -Path (Join-Path $root "build\outputs\$Product") -Filter '*-signed.app' -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if (-not $app) { throw "no signed .app produced under build\outputs\$Product" }

  $appJson = Get-Content (Join-Path $root 'AppScope\app.json5') -Raw
  $version = [regex]::Match($appJson, '"versionName"\s*:\s*"([^"]+)"').Groups[1].Value
  $out = Join-Path $root "out\release\rdremote-$version-arm64.app"
  Copy-Item $app.FullName $out -Force
  $hash = (Get-FileHash $out -Algorithm SHA256).Hash
  Set-Content -Path ($out + '.sha256') -Value "$hash  rddremote-$version-arm64.app" -NoNewline

  $sizeMb = [math]::Round((Get-Item $out).Length / 1MB, 1)
  Write-Host ''
  Write-Host ("store package : {0}" -f $out) -ForegroundColor Green
  Write-Host ("size          : {0} MB" -f $sizeMb)
  Write-Host ("sha256        : {0}" -f $hash)
  Write-Host ''
  Write-Host 'contents:' -ForegroundColor Cyan
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $zip = [System.IO.Compression.ZipFile]::OpenRead($out)
  $zip.Entries | Select-Object -First 10 | ForEach-Object { '  ' + $_.FullName + '  ' + $_.Length }
  $zip.Dispose()
} finally {
  Copy-Item $profileBackup $profilePath -Force
  if ((-not (Test-Path $x86)) -and (Test-Path $x86Hidden)) { Move-Item $x86Hidden $x86 }
  Write-Host 'entry/build-profile.json5 and entry/libs/x86_64 restored.'
}
