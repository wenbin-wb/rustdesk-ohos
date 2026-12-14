# Build the store package: release-signed, arm64 only.
#
# The project builds both ABIs by default because the DevEco emulator is x86_64. A store package has
# no use for the emulator library and it is the larger of the two (24 MB of a 48 MB package), so the
# store build narrows abiFilters to arm64-v8a for the duration of one build and restores the file
# afterwards -- an emulator build made later still gets its x86_64 core.
#
# Usage:  pwsh -File build_store.ps1
# Output: out/release/rdremote-<versionName>-arm64.hap (+ .sha256)
param(
  [string]$Product = 'default',
  [string]$Module = 'entry@default'
)

$ErrorActionPreference = 'Stop'
$root = (Get-Location).Path
$hvigorLog = Join-Path $root 'out\hvigor.log'
$profilePath = Join-Path $root 'entry\build-profile.json5'
$backupPath = Join-Path $root 'out\entry-build-profile.json5.bak'
$env:DEVECO_SDK_HOME = $env:DEVECO_SDK_HOME
if (-not $env:DEVECO_SDK_HOME) { $env:DEVECO_SDK_HOME = 'D:\Program Files\Huawei\DevEco Studio\sdk' }

New-Item -ItemType Directory -Force (Join-Path $root 'out\release') | Out-Null
Copy-Item $profilePath $backupPath -Force

try {
  # 1. Narrow the packaged ABIs.
  $profile = Get-Content $profilePath -Raw
  $narrowed = [regex]::Replace($profile, '"abiFilters"\s*:\s*\[[^\]]*\]', "`"abiFilters`": [`n        `"arm64-v8a`"`n      ]")
  if ($narrowed -eq $profile) { throw 'could not find abiFilters in entry/build-profile.json5' }
  Set-Content -Path $profilePath -Value $narrowed -NoNewline

  # 2. Hide the emulator library: abiFilters does not exclude prebuilt libs from entry/libs/.
  $x86 = Join-Path $root 'entry\libs\x86_64'
  $x86Hidden = Join-Path $root 'out\store-build\x86_64-hidden'
  if (Test-Path $x86) {
    New-Item -ItemType Directory -Force (Split-Path $x86Hidden) | Out-Null
    if (Test-Path $x86Hidden) { Remove-Item $x86Hidden -Recurse -Force }
    Move-Item $x86 $x86Hidden
    Write-Host 'x86_64 libs moved aside for the store build'
  }
  # 2. Release build with the release signing config (see build-profile.json5 products).
  Write-Host '== hvigor assembleHap (release, arm64 only)' -ForegroundColor Cyan
  # Narrowing abiFilters does not invalidate the packaging task by itself: hvigor reported the
  # package up to date and handed back the previous, both-ABI HAP (measured: same sha256, 48.5 MB).
  # Clean first, then build.
  & .\hvigorw.bat clean --no-daemon *> $hvigorLog
  if ($LASTEXITCODE -ne 0) { throw "hvigor clean failed with exit code $LASTEXITCODE (see $hvigorLog)" }
  Select-String -Path $hvigorLog -Pattern 'BUILD SUCCESSFUL|BUILD FAILED' | ForEach-Object { $_.Line }
  & .\hvigorw.bat assembleHap --no-daemon --mode module -p product=$Product -p module=$Module -p buildMode=release *> $hvigorLog
  Select-String -Path $hvigorLog -Pattern 'BUILD SUCCESSFUL|BUILD FAILED|Error Message' | ForEach-Object { $_.Line }
  if ($LASTEXITCODE -ne 0) { throw "hvigor failed with exit code $LASTEXITCODE" }

  # 3. Collect the package under a name that says what it is.
  $hap = Join-Path $root 'entry\build\default\outputs\default\entry-default-signed.hap'
  if (-not (Test-Path $hap)) { throw "signed HAP not found at $hap" }
  $appJson = Get-Content (Join-Path $root 'AppScope\app.json5') -Raw
  $version = [regex]::Match($appJson, '"versionName"\s*:\s*"([^"]+)"').Groups[1].Value
  $out = Join-Path $root "out\release\rdremote-$version-arm64.hap"
  Copy-Item $hap $out -Force
  $hash = (Get-FileHash $out -Algorithm SHA256).Hash
  Set-Content -Path ($out + '.sha256') -Value "$hash  rddremote-$version-arm64.hap" -NoNewline

  # 4. Verify: packaged ABIs, then the signature and profile type.
  Write-Host '== check_hap_native' -ForegroundColor Cyan
  & 'C:\ohos-setup\pwsh\pwsh.exe' -NoProfile -File (Join-Path $root 'check_hap_native.ps1') -Hap $out 2>&1 |
    Select-Object -Last 6 | ForEach-Object { $_ }

  $jar = Join-Path $env:DEVECO_SDK_HOME 'default\openharmony\toolchains\lib\hap-sign-tool.jar'
  $java = (Get-Command java -ErrorAction SilentlyContinue).Source
  if ($java -and (Test-Path $jar)) {
    Write-Host '== hap-sign-tool verify-app' -ForegroundColor Cyan
    & $java -jar $jar verify-app -inFile $out -outCertChain (Join-Path $root 'out\verify\cert.cer') `
      -outProfile (Join-Path $root 'out\verify\profile.p7b') 2>&1 |
      Select-String -Pattern 'profile type is|Verify success|verify-app success|Error' | ForEach-Object { $_.Line }
  } else {
    Write-Host 'hap-sign-tool or java not found; signature not verified' -ForegroundColor Yellow
  }

  $sizeMb = [math]::Round((Get-Item $out).Length / 1MB, 1)
  Write-Host ""
  Write-Host ("store package : {0}" -f $out) -ForegroundColor Green
  Write-Host ("size          : {0} MB" -f $sizeMb)
  Write-Host ("sha256        : {0}" -f $hash)
} finally {
  # Always put both ABIs back, even if the build failed midway.
  Copy-Item $backupPath $profilePath -Force
  Write-Host 'entry/build-profile.json5 restored (both ABIs).'
  $x86 = Join-Path $root 'entry\libs\x86_64'
  $x86Hidden = Join-Path $root 'out\store-build\x86_64-hidden'
  if ((-not (Test-Path $x86)) -and (Test-Path $x86Hidden)) {
    Move-Item $x86Hidden $x86
    Write-Host 'entry/libs/x86_64 restored (emulator builds work again).'
  }
}
