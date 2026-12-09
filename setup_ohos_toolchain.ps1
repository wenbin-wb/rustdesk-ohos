# Recreate the HarmonyOS cross-compilation toolchain on a fresh Windows machine.
#
# Usage (from anywhere):
#   pwsh -File setup_ohos_toolchain.ps1
#
# Idempotent: every step checks for its result first, so re-running is safe and a partial
# run can be resumed. Run it once after cloning, then use build_bridge.ps1 to build.
#
# What this sets up, and why each piece is needed -- every one of these was hit as a
# blocker while getting the core to link, so they are not optional extras:
#
#   %USERPROFILE%\mingw-tools\mingw64   Host toolchain for the rustup windows-gnu target.
#                                       binutils gives dlltool (windows-sys needs it),
#                                       gcc builds host build scripts (ring needs it),
#                                       and crt/headers/winpthreads are needed to link.
#   C:\ohos-ndk                         Junction to the DevEco OHOS NDK. A junction exists
#                                       because the real path contains spaces and
#                                       --sysroot= cannot carry one.
#   %USERPROFILE%\ohos-openssl          Prebuilt OpenSSL for ohos. HarmonyOS has no system
#                                       OpenSSL and vendoring it needs perl.
#   %USERPROFILE%\ohos-libs\prefix      libopus cross-built for ohos (magnum-opus needs it).
#   C:\ohos-vcpkg-root                  VCPKG_ROOT layout pointing at that opus, because
#                                       magnum-opus selects pkg-config vs vcpkg with
#                                       cfg(target_os = "linux") -- the HOST in a build
#                                       script -- so on Windows only the vcpkg route works.
#
# Requires: DevEco Studio installed (the SDK path below), and network access to the TUNA
# MSYS2 mirror and crates.io.

param(
  # DevEco Studio installation root.
  [string]$DevEco = "D:\Program Files\Huawei\DevEco Studio",
  # Where the space-free junction to the OHOS NDK is created.
  [string]$NdkLink = "C:\ohos-ndk"
)

$ErrorActionPreference = "Stop"

$msysBase   = "https://mirrors.tuna.tsinghua.edu.cn/msys2/mingw/mingw64/"
$mingwRoot  = "$env:USERPROFILE\mingw-tools"
$mingwBin   = "$mingwRoot\mingw64\bin"
$ohosSdk    = "$DevEco\sdk\default\openharmony"
$opensslDir = "$env:USERPROFILE\ohos-openssl"
$libsDir    = "$env:USERPROFILE\ohos-libs"
$vcpkgRoot  = "C:\ohos-vcpkg-root"

function Step($msg) { Write-Host "== $msg" -ForegroundColor Cyan }
function Ok($msg)   { Write-Host "   $msg" -ForegroundColor Green }
function Skip($msg) { Write-Host "   already done: $msg" -ForegroundColor DarkGray }

# ---------------------------------------------------------------------------
# Run first: the source-side half of the port.
#
# The Rust core under core/ is a copy of the RustDesk tree the HarmonyOS port was developed
# against, and core/core/libs/hbb_common already carries the `target_env = "ohos"` gates it needs
# (no machine-uid or mac_address on the server path, no x11, APP_HOME_DIR, the config path).
# There is no submodule to initialise and no patch to apply here any more: patches/hbb_common
# keeps the four commits those changes came from, with their messages, for the record and for
# an upstream PR.
Step "Checking that the vendored core carries the HarmonyOS gates"
$hbb = Join-Path $PSScriptRoot "core\libs\hbb_common"
if (-not (Test-Path (Join-Path $hbb "Cargo.toml"))) {
  throw "core/core/libs/hbb_common is missing; the checkout is incomplete"
}
$gated = Select-String -Path (Join-Path $hbb "Cargo.toml") -Pattern 'target_env = "ohos"' -ErrorAction SilentlyContinue
if (-not $gated) {
  throw "core/core/libs/hbb_common has no ohos gates; this is not the HarmonyOS tree"
}
Ok "vendored hbb_common carries the ohos gates"

# ---------------------------------------------------------------------------
Step "Checking DevEco Studio"
if (-not (Test-Path $ohosSdk)) { throw "OHOS SDK not found at $ohosSdk. Pass -DevEco <path>." }
Ok "SDK: $ohosSdk"

# ---------------------------------------------------------------------------
Step "Rust toolchain"
$cargo  = "$env:USERPROFILE\.cargo\bin\cargo.exe"
$rustup = "$env:USERPROFILE\.cargo\bin\rustup.exe"
if (-not (Test-Path $cargo)) {
  throw "cargo not found. Install rustup first (the GNU host is what this project uses): " +
        "rustup-init.exe -y --default-host x86_64-pc-windows-gnu --profile minimal"
}
Ok (& $cargo --version)
# Both targets, because both are shipped: aarch64 is the phone, x86_64 is the DevEco emulator, and
# the package lists both in abiFilters. A missing target here does not fail the toolchain check --
# it fails the bridge build an hour later (and, once, shipped a HAP with no arm64 library at all,
# which made login and saving the server fail on a real phone).
if ((& $rustup target list --installed) -notmatch 'aarch64-unknown-linux-ohos') {
  & $rustup target add aarch64-unknown-linux-ohos
  Ok "added target aarch64-unknown-linux-ohos"
} else { Skip "target aarch64-unknown-linux-ohos" }
if ((& $rustup target list --installed) -notmatch 'x86_64-unknown-linux-ohos') {
  & $rustup target add x86_64-unknown-linux-ohos
  Ok "added target x86_64-unknown-linux-ohos"
} else { Skip "target x86_64-unknown-linux-ohos" }

# ---------------------------------------------------------------------------
Step "mingw-w64 host toolchain (dlltool, gcc, crt, headers, winpthreads)"
if (Test-Path "$mingwBin\gcc.exe") {
  Skip "mingw at $mingwBin"
} else {
  New-Item -ItemType Directory -Force -Path $mingwRoot | Out-Null
  Write-Host "   fetching package list..." -ForegroundColor DarkGray
  $listing = (Invoke-WebRequest -Uri $msysBase -TimeoutSec 60 -UseBasicParsing).Links |
    Select-Object -ExpandProperty href | Where-Object { $_ -notmatch '\.sig$' }

  # Exact names differ per build, so match by pattern and take the newest.
  #
  # The list is longer than "gcc plus binutils" because MSYS2 splits the compiler's runtime and
  # private dependencies into separate packages, and a missing one does not fail here -- it fails
  # later as a silent, message-less exit code when rustc first links a host build script:
  #
  #   * libwinpthread-1.dll, libgcc_s_seh-1.dll and libstdc++-6.dll used to be in gcc-libs. They
  #     moved to their own packages (libwinpthread-git, libgcc, libstdc++), and today's gcc-libs is
  #     a 2 KB metadata package -- installing it alone leaves gcc.exe failing with STATUS_DLL_NOT_FOUND
  #     (0xC0000135) and no output at all.
  #   * gcc builds cc1 against gmp/isl/mpc/mpfr, also separate packages.
  #   * default-manifest.o comes from windows-default-manifest; without it every link ends with
  #     "cannot find default-manifest.o".
  #
  # Checked on a clean Windows machine: with the old list, `gcc --version` already failed.
  $want = @(
    '^mingw-w64-x86_64-binutils-\d',
    '^mingw-w64-x86_64-gcc-\d',
    '^mingw-w64-x86_64-crt-\d',
    '^mingw-w64-x86_64-headers-\d',
    '^mingw-w64-x86_64-winpthreads-git-',
    '^mingw-w64-x86_64-libwinpthread-git-',
    '^mingw-w64-x86_64-libgcc-\d',
    '^mingw-w64-x86_64-libstdc%2B%2B-\d',
    '^mingw-w64-x86_64-gmp-\d',
    '^mingw-w64-x86_64-isl-\d',
    '^mingw-w64-x86_64-mpc-\d',
    '^mingw-w64-x86_64-mpfr-\d',
    '^mingw-w64-x86_64-windows-default-manifest-\d',
    '^mingw-w64-x86_64-gcc-libs-\d',
    '^mingw-w64-x86_64-libiconv-\d',
    '^mingw-w64-x86_64-gettext-runtime-\d',
    '^mingw-w64-x86_64-zlib-\d',
    '^mingw-w64-x86_64-zstd-\d',
    '^mingw-w64-x86_64-pkgconf-\d'
  )

  # .pkg.tar.zst is a zstd-compressed tar and Windows ships no zstd, so decompress with
  # Node (v22+ has zlib.zstdDecompressSync) and let tar handle the plain tar.
  $unzst = Join-Path $mingwRoot 'unzst.js'
  Set-Content -Path $unzst -Value @'
const fs = require('fs'), zlib = require('zlib');
const out = zlib.zstdDecompressSync(fs.readFileSync(process.argv[2]));
fs.writeFileSync(process.argv[3], out);
'@

  foreach ($pat in $want) {
    $pkg = $listing | Where-Object { $_ -match $pat } | Select-Object -Last 1
    if (-not $pkg) { Write-Host "   no match for $pat (skipping)" -ForegroundColor Yellow; continue }
    $zst = Join-Path $mingwRoot $pkg
    $tar = Join-Path $mingwRoot ($pkg -replace '\.zst$','')
    if (-not (Test-Path $tar)) {
      if (-not (Test-Path $zst)) {
        Write-Host "   downloading $pkg" -ForegroundColor DarkGray
        Invoke-WebRequest -Uri "$msysBase$pkg" -OutFile $zst -TimeoutSec 300 -UseBasicParsing
      }
      node $unzst $zst $tar
    }
    tar -xf $tar -C $mingwRoot
  }
  Ok "mingw installed"
}

# Checked on every run, not only when installing.
#
# The failure this catches is "gcc.exe is there but its runtime is not" -- exactly what the stale
# package list above produced -- and that state skipped the old in-place check entirely, then went
# on to fail as a silent 0xC0000135 from a host link. Asking gcc itself is the real assertion; the
# DLL names are there to say which package is missing when it fails. The compiler's private
# dependencies are versioned (libisl-23.dll today), so they are matched by pattern.
if (Test-Path "$mingwBin\gcc.exe") {
  $dllPatterns = @(
    'libwinpthread-1.dll', 'libgcc_s_seh-1.dll', 'libstdc++-6.dll',
    'libgmp-*.dll', 'libisl-*.dll', 'libmpc-*.dll', 'libmpfr-*.dll'
  )
  foreach ($pattern in $dllPatterns) {
    if (-not (Get-ChildItem "$mingwBin\$pattern" -ErrorAction SilentlyContinue)) {
      throw "mingw install incomplete: no $pattern in $mingwBin"
    }
  }
  if (-not (Test-Path "$mingwRoot\mingw64\lib\default-manifest.o")) {
    throw "mingw install incomplete: default-manifest.o missing (windows-default-manifest)"
  }
  & "$mingwBin\gcc.exe" --version > $null 2>&1
  if ($LASTEXITCODE -ne 0) { throw "mingw gcc does not run (exit $LASTEXITCODE); the runtime packages are missing" }
  Ok "mingw usable ($((& "$mingwBin\gcc.exe" -dumpversion)))"
}

# ---------------------------------------------------------------------------
Step "Space-free junction to the OHOS NDK"
if (Test-Path $NdkLink) {
  Skip "$NdkLink"
} else {
  New-Item -ItemType Junction -Path $NdkLink -Target "$ohosSdk\native" | Out-Null
  Ok "$NdkLink -> $ohosSdk\native"
}

# ---------------------------------------------------------------------------
Step "Prebuilt OpenSSL for ohos"
$opensslPre = "$opensslDir\ohos-openssl-main\prelude\arm64-v8a"
if (Test-Path "$opensslPre\lib\libcrypto.a") {
  Skip "openssl at $opensslPre"
} else {
  New-Item -ItemType Directory -Force -Path $opensslDir | Out-Null
  $zip = "$opensslDir\ohos-openssl.zip"
  Write-Host "   downloading ohos-rs/ohos-openssl (~40 MB, this is the slow step)" -ForegroundColor DarkGray
  Invoke-WebRequest -Uri "https://codeload.github.com/ohos-rs/ohos-openssl/zip/refs/heads/main" `
    -OutFile $zip -TimeoutSec 900 -UseBasicParsing
  Expand-Archive -Path $zip -DestinationPath $opensslDir -Force
  if (-not (Test-Path "$opensslPre\lib\libcrypto.a")) { throw "openssl extract incomplete" }
  Ok "openssl installed"
}

# ---------------------------------------------------------------------------
Step "libopus cross-compiled for ohos"
$opusPrefix = "$libsDir\prefix"
if (Test-Path "$opusPrefix\lib\libopus.a") {
  Skip "opus at $opusPrefix"
} else {
  $cmake  = "$NdkLink\build-tools\cmake\bin\cmake.exe"
  $ninja  = "$NdkLink\build-tools\cmake\bin\ninja.exe"
  $opusSrc = "$libsDir\opus-1.5.2"
  New-Item -ItemType Directory -Force -Path $libsDir | Out-Null

  if (-not (Test-Path "$opusSrc\CMakeLists.txt")) {
    $tgz = "$libsDir\opus.tar.gz"
    Write-Host "   downloading opus source" -ForegroundColor DarkGray
    Invoke-WebRequest -Uri "https://downloads.xiph.org/releases/opus/opus-1.5.2.tar.gz" `
      -OutFile $tgz -TimeoutSec 300 -UseBasicParsing
    tar -xzf $tgz -C $libsDir
  }

  # CMAKE_MAKE_PROGRAM must be given explicitly: the bundled cmake does not find the
  # bundled ninja on its own.
  & $cmake -G Ninja -DCMAKE_MAKE_PROGRAM="$ninja" `
      -DCMAKE_TOOLCHAIN_FILE="$($NdkLink -replace '\\','/')/build/cmake/ohos.toolchain.cmake" `
      -DOHOS_ARCH=arm64-v8a -DCMAKE_BUILD_TYPE=Release `
      -DOPUS_BUILD_SHARED_LIBRARY=OFF -DOPUS_BUILD_TESTING=OFF -DOPUS_BUILD_PROGRAMS=OFF `
      -DCMAKE_INSTALL_PREFIX="$opusPrefix" `
      -S "$opusSrc" -B "$libsDir\build-opus" | Out-Null
  & $cmake --build "$libsDir\build-opus" --target install | Out-Null
  if (-not (Test-Path "$opusPrefix\lib\libopus.a")) { throw "opus build incomplete" }
  Ok "opus installed"
}

# ---------------------------------------------------------------------------
Step "libsodium cross-compiled for ohos"
# Required, not optional: hbb_common -> sodiumoxide -> libsodium-sys, and libsodium is the
# protocol's crypto (secretbox/sign/base64) so it cannot be gated off. libsodium-sys has no
# prebuilt archive for this triple and falls back to its bundled mingw/win64 build, whose
# x86 objects lld cannot use; the module then fails to load on device with
# "sodium_base642bin: symbol not found".
$sodiumSrc = "$libsDir\libsodium-1.0.20"
if (Test-Path "$libsDir\prefix-sodium\lib\libsodium.a") {
  Skip "libsodium already built"
} else {
  if (-not (Test-Path "$sodiumSrc\src\libsodium\Makefile.am")) {
    New-Item -ItemType Directory -Force -Path $libsDir | Out-Null
    $stgz = "$libsDir\libsodium.tar.gz"
    Write-Host "   downloading libsodium source" -ForegroundColor DarkGray
    # The GitHub release asset is used rather than downloads.libsodium.org, which truncated
    # the archive in testing.
    Invoke-WebRequest -Uri "https://github.com/jedisct1/libsodium/releases/download/1.0.20-RELEASE/libsodium-1.0.20.tar.gz" `
      -OutFile $stgz -TimeoutSec 300 -UseBasicParsing
    Remove-Item $sodiumSrc -Recurse -Force -ErrorAction SilentlyContinue
    tar -xzf $stgz -C $libsDir
    if (-not (Test-Path "$sodiumSrc\src\libsodium\Makefile.am")) { throw "libsodium extract failed" }
  }
  & pwsh -File (Join-Path $PSScriptRoot "build_libsodium_ohos.ps1") -NdkLink $NdkLink -WorkDir $libsDir
  if ($LASTEXITCODE -ne 0) { throw "libsodium build failed" }
}

# ---------------------------------------------------------------------------
Step "Stable junction for the cross-built libraries"
# .cargo/config.toml attaches libsodium by absolute path, so it needs a location that does
# not depend on the user profile name. Same reason the C:\ohos-ndk junction exists.
if (Test-Path "C:\ohos-libs") {
  Skip "C:\ohos-libs"
} else {
  New-Item -ItemType Junction -Path "C:\ohos-libs" -Target $libsDir | Out-Null
  Ok "C:\ohos-libs -> $libsDir"
}

# ---------------------------------------------------------------------------
Step "VCPKG_ROOT layout for opus"
# magnum-opus builds the path as $VCPKG_ROOT/installed/<arch>-<os>, so arm64-linux must
# exist and contain lib/ and include/.
$vcpkgLink = "$vcpkgRoot\installed\arm64-linux"
if (Test-Path $vcpkgLink) {
  Skip $vcpkgLink
} else {
  New-Item -ItemType Directory -Force -Path "$vcpkgRoot\installed" | Out-Null
  New-Item -ItemType Junction -Path $vcpkgLink -Target $opusPrefix | Out-Null
  Ok "$vcpkgLink -> $opusPrefix"
}

# ---------------------------------------------------------------------------
Step "Verifying by building the core"
& pwsh -File (Join-Path $PSScriptRoot "rust_ohos_build.ps1") -Check -Features flutter
if ($LASTEXITCODE -ne 0) { throw "core check failed; see output above" }

Write-Host ""
Write-Host "Toolchain ready. Next: pwsh -File build_bridge.ps1" -ForegroundColor Green

