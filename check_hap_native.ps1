# Asserts that a packaged HAP actually carries the native libraries it needs.
#
# The HAP is assembled from `entry/libs/<abi>/`, and that directory is not in git: the native core
# is built by build_bridge.ps1 and copied in. Build the HAP before running that and the package is
# still a valid, installable, launchable app -- it just fails to find its core at run time, on the
# device, after install. That is a whole release cycle to find out the hard way, so the presence,
# the size and the digest of the libraries are checked here instead.
#
# Usage:
#   pwsh -File check_hap_native.ps1 [-Hap <path-to-hap>]
# Exits 0 when every expected library is inside the package.

param(
    [string]$Hap = "entry\build\default\outputs\default\entry-default-unsigned.hap",
    [string]$Abi = "arm64-v8a",
    # The core is ~21 MB; anything far below that is a stub, not a build of librustdesk.
    [int]$MinCoreBytes = 8MB
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.IO.Compression.FileSystem

if (-not (Test-Path $Hap)) {
    Write-Error "No HAP at $Hap. Build one first: hvigorw assembleHap --mode module -p product=default -p module=entry@default"
    exit 1
}

$expected = @(
    @{ Name = "librustdesk_ohos.so"; Min = $MinCoreBytes },
    @{ Name = "libc++_shared.so"; Min = 100KB }
)

$zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $Hap))
try {
    $entries = @{}
    foreach ($e in $zip.Entries) { $entries[$e.FullName] = $e }

    $failed = 0
    foreach ($want in $expected) {
        $path = "libs/$Abi/$($want.Name)"
        if (-not $entries.ContainsKey($path)) {
            Write-Host ("MISSING  {0}" -f $path) -ForegroundColor Red
            $failed++
            continue
        }
        $entry = $entries[$path]
        if ($entry.Length -lt $want.Min) {
            Write-Host ("TOO SMALL {0}: {1} bytes, expected at least {2}" -f $path, $entry.Length, $want.Min) -ForegroundColor Red
            $failed++
            continue
        }
        $stream = $entry.Open()
        try {
            $sha = [System.Security.Cryptography.SHA256]::Create()
            $digest = $sha.ComputeHash($stream)
            $hex = ($digest | ForEach-Object { $_.ToString("x2") }) -join ""
        } finally { $stream.Dispose() }
        Write-Host ("OK       {0}  {1:N0} bytes  sha256 {2}" -f $path, $entry.Length, $hex) -ForegroundColor Green
    }

    $abis = $entries.Keys | Where-Object { $_ -match '^libs/[^/]+/' } |
        ForEach-Object { ($_ -split '/')[1] } | Sort-Object -Unique
    Write-Host ("ABIs in package: {0}" -f ($abis -join ", "))

    if ($failed -gt 0) {
        Write-Host "HAP native libraries: FAILED ($failed problem(s))" -ForegroundColor Red
        exit 1
    }
    Write-Host "HAP native libraries: OK" -ForegroundColor Green
} finally {
    $zip.Dispose()
}
