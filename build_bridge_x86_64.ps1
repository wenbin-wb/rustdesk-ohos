# Build the RustDesk core + Node-API bridge for the HarmonyOS **emulator** (x86_64-linux-ohos)
# and deploy the module into the HAP's native library directory.
#
# Why this exists next to build_bridge.ps1: the emulator images DevEco installs are x86_64 (their
# `hw.cpu.arch` is x86_64 and `param get const.product.cpu.abilist` answers x86_64), so an arm64
# module simply cannot load there -- the ArkTS import comes back undefined and every core-backed
# screen sits on its placeholder. Testing a UI change against a real peer therefore needs a second
# build of the same bridge for the second target.
#
# The difference from the aarch64 path is mechanical: the target triple, the three cross-built
# libraries (openssl / opus / libsodium, each built for x86_64 by hand -- see the notes below), the
# sysroot directory named in the checks, and the destination `entry/libs/x86_64/`. Everything the
# two share lives in rust_ohos_build.ps1 and .cargo/config.toml, where the two target blocks sit
# side by side.
#
# Prerequisites, all one-time and none of them shipped in the repository:
#   * rustup target add x86_64-unknown-linux-ohos
#   * C:\ohos-ndk                      junction to <DevEco>\sdk\default\openharmony\native
#   * omitting opus   -> C:\ohos-libs\prefix-opus-x86_64\lib\libopus.a   (cmake, OHOS_ARCH=x86_64)
#   * omitting sodium -> C:\ohos-libs\prefix-sodium-x86_64\lib\libsodium.a
#   * omitting openssl -> a prebuilt x86_64 prelude from ohos-rs/ohos-openssl
#   * C:\ohos-vcpkg-root\installed\x64-linux -> the x86_64 opus prefix (see below; the name is
#     x64-linux, not x86_64-linux -- magnum-opus renames the arch)
#
# The opus prefix is deliberately separate from the aarch64 one (`ohos-libs\prefix`): the two
# archives are different formats, and a shared directory means whichever target was built last wins
# -- an arm64 build then links x86_64 opus and fails at link time, which is exactly what happened
# on this machine before the split.
# Usage (from the repository root):
#   pwsh -File build_bridge_x86_64.ps1 [-DeployOnly] [-OpenSslDir <dir>]
#
# Produces entry/libs/x86_64/{librustdesk_ohos.so, libc++_shared.so}.

param(
  # Skip the cargo build and only re-deploy the last artifact.
  [switch]$DeployOnly,
  # Prebuilt OpenSSL for ohos, x86_64 flavour. openssl-sys looks it up through
  # <TRIPLE>_OPENSSL_DIR, and OPENSSL_STATIC keeps the .so names out of NEEDED.
  [string]$OpenSslDir = "$env:USERPROFILE\ohos-openssl\ohos-openssl-main\prelude\x86_64"
)

$ErrorActionPreference = "Stop"

$here   = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo   = $here
$target = "x86_64-unknown-linux-ohos"

# Same space-free junction the aarch64 path uses; --sysroot cannot carry the real path's spaces.
$NdkLink = "C:\ohos-ndk"
$llvm    = "$NdkLink\llvm\bin"
$sysroot = "$NdkLink\sysroot"
$mingw   = "$env:USERPROFILE\mingw-tools\mingw64\bin"
$ohosLibs = "C:\ohos-libs"
# The x86_64 opus prefix, kept apart from aarch64's `prefix`; see the note at the top.
$opusPrefix = "$ohosLibs\prefix-opus-x86_64"
# magnum-opus spells x86_64 as "x64" when it builds $VCPKG_ROOT/installed/<arch>-<os>, so the
# junction it actually looks for is x64-linux. Created here rather than assumed: a missing one
# fails inside that build script with an opus header not found, which reads like a missing package
# rather than a missing junction.
$vcpkgRoot = "C:\ohos-vcpkg-root"
$vcpkgLink = "$vcpkgRoot\installed\x64-linux"

if (-not (Test-Path "$llvm\clang.exe")) {
  Write-Host "Missing $NdkLink (junction to the DevEco OHOS NDK)." -ForegroundColor Red
  exit 1
}
if (-not (Test-Path "$OpenSslDir\lib\libcrypto.a")) {
  Write-Host "Missing the x86_64 OpenSSL prelude at $OpenSslDir" -ForegroundColor Red
  exit 1
}

# napi-build-ohos reads OHOS_NDK_HOME; without it the build script panics.
$env:OHOS_NDK_HOME = $NdkLink

if (-not $DeployOnly) {
  Write-Host "Building the core + bridge for $target..." -ForegroundColor Cyan

  if (Test-Path $mingw) { $env:PATH = "$mingw;$env:PATH" }
  if (Test-Path "$llvm\libclang.dll") { $env:LIBCLANG_PATH = $llvm }

  # bindgen (kcp-sys and friends) parses in-process and does not inherit the clang driver's
  # sysroot handling, so the target, the sysroot and the libc include directories are all named
  # here. Per-target variable first: bindgen reads it before the shared one.
  $clangRes = Get-ChildItem "$NdkLink\llvm\lib\clang" -Directory -ErrorAction SilentlyContinue |
    Select-Object -First 1 -ExpandProperty FullName
  $bindgenArgs = "--target=x86_64-linux-ohos --sysroot=$sysroot"
  if ($clangRes) { $bindgenArgs += " -resource-dir `"$clangRes`" -isystem `"$clangRes\include`"" }
  foreach ($inc in @("$sysroot\usr\include", "$sysroot\usr\include\x86_64-linux-ohos")) {
    if (Test-Path $inc) { $bindgenArgs += " -isystem `"$inc`"" }
  }
  $env:BINDGEN_EXTRA_CLANG_ARGS_x86_64_unknown_linux_ohos = $bindgenArgs
  $env:BINDGEN_EXTRA_CLANG_ARGS = $bindgenArgs

  # magnum-opus resolves libopus through $VCPKG_ROOT/installed/<arch>-<os>; for this target the
  # arch is written x64, so the junction it needs is installed\x64-linux (created above the build).
  if (-not (Test-Path "$opusPrefix\lib\libopus.a")) {
    Write-Host "Missing the x86_64 libopus archive at $opusPrefix\lib\libopus.a" -ForegroundColor Red
    Write-Host "Build it with cmake -DOHOS_ARCH=x86_64 and install to that prefix." -ForegroundColor Red
    exit 1
  }
  New-Item -ItemType Directory -Force -Path "$vcpkgRoot\installed" | Out-Null
  if (-not (Test-Path $vcpkgLink)) {
    New-Item -ItemType Junction -Path $vcpkgLink -Target $opusPrefix | Out-Null
  }
  $env:VCPKG_ROOT = $vcpkgRoot
  if (Test-Path "$mingw\pkgconf.exe") { $env:PKG_CONFIG = "$mingw\pkgconf.exe" }
  if (Test-Path "$opusPrefix\lib\pkgconfig") { $env:PKG_CONFIG_PATH = "$opusPrefix\lib\pkgconfig" }
  $env:PKG_CONFIG_ALLOW_CROSS = "1"

  # C/C++ cross compiler and archiver for the target (build scripts pick these up through cc-rs).
  $env:CC_x86_64_unknown_linux_ohos  = "$llvm\clang.exe"
  $env:CXX_x86_64_unknown_linux_ohos = "$llvm\clang++.exe"
  $env:AR_x86_64_unknown_linux_ohos  = "$llvm\llvm-ar.exe"
  $env:CFLAGS_x86_64_unknown_linux_ohos   = "--target=x86_64-linux-ohos --sysroot=$sysroot -D__MUSL__"
  $env:CXXFLAGS_x86_64_unknown_linux_ohos = "--target=x86_64-linux-ohos --sysroot=$sysroot -D__MUSL__"

  # openssl-sys, static so the module does not stamp NEEDED: libssl.so / libcrypto.so -- HarmonyOS
  # has neither. Same reasoning as the aarch64 block.
  $env:X86_64_UNKNOWN_LINUX_OHOS_OPENSSL_DIR = $OpenSslDir
  $env:OPENSSL_STATIC = "1"

  if (-not (Test-Path "$ohosLibs\prefix-sodium-x86_64\lib\libsodium.a")) {
    Write-Host "Missing the x86_64 libsodium archive; .cargo/config.toml links it by path." -ForegroundColor Red
    exit 1
  }

  # libsodium is attached by absolute path in .cargo/config.toml, and cargo does not fingerprint
  # the CONTENT of a link-arg -- so a rebuilt libsodium does not trigger a relink. Touching the
  # final crate's source forces one. (Same trap the aarch64 script documents.)
  $stamp = Get-Item (Join-Path $repo "native\src\lib.rs") -ErrorAction SilentlyContinue
  if ($stamp) { $stamp.LastWriteTime = Get-Date }

  & (Join-Path $here "rust_ohos_build.ps1") -Release -Package rustdesk-ohos-bridge -Features "" -Target $target
  if ($LASTEXITCODE -ne 0) {
    Write-Host "Bridge build failed; not deploying." -ForegroundColor Red
    exit $LASTEXITCODE
  }
}

$built = Join-Path $repo "target\$target\release\librustdesk_ohos.so"
if (-not (Test-Path $built)) {
  Write-Host "Missing build artifact: $built" -ForegroundColor Red
  exit 1
}

$destDir = Join-Path $here "entry\libs\x86_64"
New-Item -ItemType Directory -Force -Path $destDir | Out-Null
$dest = Join-Path $destDir "librustdesk_ohos.so"
Copy-Item $built $dest -Force

# The matching libc++, for the reason build_bridge.ps1 gives: a newer libc++ references symbols
# the emulator's own copy does not export, and dlopen then fails with nothing in hilog.
$libcxx = Join-Path $NdkLink "llvm\lib\x86_64-linux-ohos\libc++_shared.so"
if (Test-Path $libcxx) {
  Copy-Item $libcxx (Join-Path $destDir "libc++_shared.so") -Force
  $lc = [math]::Round((Get-Item (Join-Path $destDir "libc++_shared.so")).Length / 1KB, 0)
  Write-Host "Bundled libc++_shared.so ($lc KB)" -ForegroundColor Green
} else {
  Write-Host "WARNING: no libc++_shared.so under $NdkLink\llvm\lib\x86_64-linux-ohos" -ForegroundColor Yellow
}

$mb = [math]::Round((Get-Item $dest).Length / 1MB, 2)
Write-Host "Deployed $mb MB -> $dest" -ForegroundColor Green

# ---------------------------------------------------------------------------
# The same two dependency checks build_bridge.ps1 runs, against the x86_64 sysroot. A missing
# NEEDED entry or an unresolved symbol does not fail the build or the install -- it fails at
# dlopen, where ArkTS only reports the imported module as undefined.
$systemLibs = @(
  'libc.so', 'libc++_shared.so', 'libm.so', 'libdl.so', 'libz.so',
  'libace_napi.z.so', 'libace_compatible.z.so', 'libhilog.so', 'libhitrace.so',
  'libnative_window.so', 'libnative_vsync.so', 'libnative_buffer.so',
  'libnative_image.so', 'libpixelmap.so', 'libimage_source.so',
  'libnative_window_manager.so', 'libnative_window_buffer.so', 'libnative_media_core.so',
  'libnative_media_vdec.so', 'libnative_media_codecbase.so',
  'libjnigraphics.so', 'libEGL.so', 'libGLESv3.so', 'libvulkan.so',
  'libhidumper.so', 'libparameter.so', 'libbegetutil.so'
)

$readelf = Join-Path $llvm "llvm-readelf.exe"
if (Test-Path $readelf) {
  $needed = & $readelf -d $dest 2>$null |
    Select-String -Pattern '\(NEEDED\)' |
    ForEach-Object { if ($_.Line -match '\[([^\]]+)\]') { $Matches[1] } }

  $bundled = @{}
  Get-ChildItem $destDir -Filter '*.so' | ForEach-Object { $bundled[$_.Name] = $true }

  $missing = @($needed | Where-Object { $systemLibs -notcontains $_ -and -not $bundled.ContainsKey($_) })
  if ($missing.Count -gt 0) {
    Write-Host "UNRESOLVABLE DEPENDENCY -- the module will fail to load:" -ForegroundColor Red
    $missing | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    exit 1
  }

  $resolverProvided = @(
    'napi_', '__', '_Unwind', '_Z', 'abort', 'bcmp', 'mem', 'str', 'dl', 'environ',
    'malloc', 'free', 'calloc', 'realloc', 'posix_memalign', 'pthread_',
    'je_', '_exit', 'chdir', 'chroot', 'dup2', 'execvp', 'fchmod', 'fcntl', 'fork',
    'lseek', 'mkdir', 'mmap', 'munmap', 'pause', 'pipe2', 'poll', 'puts', 'realpath',
    'recv', 'recvmsg', 'rename', 'sendmsg', 'socketpair', 'stat', 'syscall', 'waitid',
    'waitpid', 'close', 'open', 'read', 'write', 'ioctl', 'fstat', 'sched_', 'get',
    'set', 'sig', 'sysconf', 'clock_', 'nanosleep', 'time', 'localtime', 'gmtime',
    'strftime'
  )

  $sysrootLibDir = Join-Path $sysroot "usr\lib\x86_64-linux-ohos"
  $exported = New-Object System.Collections.Generic.HashSet[string]
  foreach ($lib in $needed) {
    $path = Join-Path $sysrootLibDir $lib
    if (Test-Path $path) {
      & $readelf --dyn-syms $path 2>$null |
        Select-String -Pattern 'FUNC|OBJECT' |
        ForEach-Object { if ($_.Line -match '([A-Za-z_][A-Za-z0-9_]*)\s*$') { [void]$exported.Add($Matches[1]) } }
    }
  }

  $undefined = & $readelf --dyn-syms $dest 2>$null |
    Select-String -Pattern '\bUND\b' |
    Where-Object { $_.Line -notmatch '\bWEAK\b' } |
    ForEach-Object { if ($_.Line -match '([A-Za-z_][A-Za-z0-9_.]*)\s*$') { $Matches[1] } } |
    Where-Object { $_ -ne 'UND' } |
    Sort-Object -Unique |
    Where-Object {
      $s = $_
      -not $exported.Contains($s) -and
      -not ($resolverProvided | Where-Object { $s.StartsWith($_) })
    }

  if ($undefined.Count -gt 0) {
    Write-Host "UNDEFINED SYMBOLS -- no NEEDED library exports these:" -ForegroundColor Red
    $undefined | Select-Object -First 20 | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    exit 1
  }

  Write-Host "Dependencies OK: $($needed.Count) NEEDED, $($exported.Count) resolvable symbols" -ForegroundColor Green
}

& (Join-Path $here "check_bridge_surface.ps1")
if ($LASTEXITCODE -ne 0) {
  Write-Host "Bridge surface check failed; not deploying." -ForegroundColor Red
  exit $LASTEXITCODE
}
