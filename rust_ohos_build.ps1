# Build/check the RustDesk Rust core for HarmonyOS.
#
# Two targets are supported: aarch64-unknown-linux-ohos for a device, and
# x86_64-unknown-linux-ohos for the DevEco emulator. Everything that differs between them is
# derived from -Target below; the rest of the wiring (mingw, NDK junction, bindgen, VCPKG_ROOT)
# is the same for both.
#
# Usage (from the repository root):
#   pwsh -File rust_ohos_build.ps1 -Check -Package hbb_common
#   pwsh -File rust_ohos_build.ps1 -Release -Features flutter
#   pwsh -File rust_ohos_build.ps1 -Release -Features "" -Target x86_64-unknown-linux-ohos
#
# Requires:
#   - rustup toolchain stable-x86_64-pc-windows-gnu with the target from -Target added
#   - DevEco Studio OHOS NDK (clang + sysroot)
#   - mingw-w64 binutils (dlltool) on PATH for the windows-gnu host
#   - prebuilt OpenSSL for ohos (ohos-rs/ohos-openssl prelude), arm64-v8a or x86_64

param(
  [switch]$Check,
  [switch]$Release,
  [string]$Package = "",
  [string]$Features = "flutter",
  # Which OHOS target to build for. The emulator images are x86_64; a phone is aarch64.
  [string]$Target = "aarch64-unknown-linux-ohos"
)

$ErrorActionPreference = "Stop"

# cargo comes from CARGO_HOME when it is set, and from the rustup default otherwise.
#
# It used to be spelled "$env:USERPROFILE\.cargo\bin\cargo.exe" outright, which is only right when
# the toolchain sits in its default place. Moving it -- CARGO_HOME/RUSTUP_HOME to another drive, as
# one machine here does -- left this script pointing at a directory that no longer exists, and the
# failure reads as "cargo is not installed" rather than as "the path is wrong".
$cargoHome = if ($env:CARGO_HOME) { $env:CARGO_HOME } else { "$env:USERPROFILE\.cargo" }
$cargo     = Join-Path $cargoHome "bin\cargo.exe"
if (-not (Test-Path $cargo)) {
  Write-Host "cargo not found at $cargo" -ForegroundColor Red
  Write-Host "Set CARGO_HOME to the directory holding bin\cargo.exe, or install Rust." -ForegroundColor Red
  exit 1
}
$target   = $Target
$isX64    = $target.StartsWith("x86_64")
# The clang spelling of the target, and the per-target variable suffix cargo/cc-rs use.
$clangTarget = if ($isX64) { "x86_64-linux-ohos" } else { "aarch64-linux-ohos" }
$targetEnv   = $target.Replace('-', '_')
# C:\ohos-ndk is a space-free junction to the DevEco OHOS native dir; CFLAGS cannot
# carry a --sysroot path containing spaces (clang would see it split into arguments).
$ndk      = "C:\ohos-ndk"
$llvm     = "$ndk\llvm\bin"
$sysroot  = "$ndk\sysroot"
$mingw    = "$env:USERPROFILE\mingw-tools\mingw64\bin"
# The prelude directory names its architectures the way the NDK does, not the way the Rust triple
# does: arm64-v8a and x86_64.
$opensslAbi = if ($isX64) { "x86_64" } else { "arm64-v8a" }
$openssl  = "$env:USERPROFILE\ohos-openssl\ohos-openssl-main\prelude\$opensslAbi"

# mingw-w64 binutils (dlltool) is needed by the windows-gnu host toolchain, and its
# headers/libs are needed to link the host build scripts.
if (Test-Path $mingw) { $env:PATH = "$mingw;$env:PATH" }

# bindgen (kcp-sys and friends) needs libclang; the OHOS NDK ships one.
if (Test-Path "$llvm\libclang.dll") { $env:LIBCLANG_PATH = $llvm }

# ...and it needs the target sysroot on its own command line, otherwise it cannot even
# find stddef.h. libclang does not reliably discover its own resource directory (the one
# holding stddef.h/stdarg.h) when loaded through clang-sys, so pass it explicitly too
# rather than depending on discovery. bindgen reads the per-target variable first.
$clangRes = Get-ChildItem "$ndk\llvm\lib\clang" -Directory -ErrorAction SilentlyContinue |
  Select-Object -First 1 -ExpandProperty FullName
$bindgenArgs = "--target=$clangTarget --sysroot=$sysroot"
if ($clangRes) { $bindgenArgs += " -resource-dir `"$clangRes`" -isystem `"$clangRes\include`"" }
# The clang driver turns --sysroot into -internal-externc-isystem entries for the libc
# headers, but libclang parses in-process and does not do that, so stdlib.h and friends
# are not found unless they are named here.
foreach ($inc in @("$sysroot\usr\include", "$sysroot\usr\include\$clangTarget")) {
  if (Test-Path $inc) { $bindgenArgs += " -isystem `"$inc`"" }
}
Set-Item -Path "env:BINDGEN_EXTRA_CLANG_ARGS_$targetEnv" -Value $bindgenArgs
$env:BINDGEN_EXTRA_CLANG_ARGS = $bindgenArgs

# magnum-opus (Opus audio) locates libopus through VCPKG_ROOT. Its build.rs keys the
# pkg-config alternative on cfg(target_os = "linux"), and in a build script that is the
# HOST, not the target -- so on a Windows host that branch is not even compiled and the
# pkg-config feature cannot help. It wants $VCPKG_ROOT/installed/<arch>-<os>/{lib,include},
# so C:\ohos-vcpkg-root/installed/arm64-linux is a junction to the cross-built opus.
$env:VCPKG_ROOT = "C:\ohos-vcpkg-root"

# pkgconf is shipped from MSYS2 in the mingw bin directory added to PATH above; keep it
# available for any dependency that does consult pkg-config.
if (Test-Path "$mingw\pkgconf.exe") { $env:PKG_CONFIG = "$mingw\pkgconf.exe" }
$ohosLibs = "$env:USERPROFILE\ohos-libs\prefix"
if (Test-Path "$ohosLibs\lib\pkgconfig") { $env:PKG_CONFIG_PATH = "$ohosLibs\lib\pkgconfig" }
$env:PKG_CONFIG_ALLOW_CROSS = "1"

# C/C++ cross compiler + archiver for the ohos target (used by build scripts).
Set-Item -Path "env:CC_$targetEnv"  -Value "$llvm\clang.exe"
Set-Item -Path "env:CXX_$targetEnv" -Value "$llvm\clang++.exe"
Set-Item -Path "env:AR_$targetEnv"  -Value "$llvm\llvm-ar.exe"
Set-Item -Path "env:CFLAGS_$targetEnv"   -Value "--target=$clangTarget --sysroot=$sysroot -D__MUSL__"
Set-Item -Path "env:CXXFLAGS_$targetEnv" -Value "--target=$clangTarget --sysroot=$sysroot -D__MUSL__"

# Prebuilt OpenSSL for ohos (openssl-sys looks up <TRIPLE>_OPENSSL_DIR).
#
# OPENSSL_STATIC matters as much as the directory. The prebuilt ships both .a and .so, and
# openssl-sys prefers the shared ones, which stamps NEEDED: libssl.so / libcrypto.so into the
# module. HarmonyOS has no such libraries, so the module fails to load with
# "Error loading shared library libssl.so". Harmless while nothing referenced OpenSSL, and it
# only surfaced once the rendezvous code was linked in.
#
# OPENSSL_STATIC is a global variable, but nothing on the HOST side needs OpenSSL --
# hbb_common, which is the only build-dependency involved, has no OpenSSL dependency -- so
# setting it here cannot redirect a host link the way SODIUM_LIB_DIR did.
if (Test-Path $openssl) {
  Set-Item -Path "env:$($target.ToUpper().Replace('-', '_'))_OPENSSL_DIR" -Value $openssl
  $env:OPENSSL_STATIC = "1"
}

# libsodium for ohos is attached through [target.<triple>] rustflags in .cargo/config.toml, NOT
# through SODIUM_LIB_DIR.
#
# SODIUM_LIB_DIR is global, so setting it here would also redirect the HOST build, which
# needs the libsodium-sys bundled mingw archive -- build.rs calls hbb_common::gen_version()
# and hbb_common depends on sodiumoxide, so the host build script links libsodium too. The
# host link then fails with undefined sodium_* symbols. See config.toml for the full note.
#
# The x86_64 archive lives under its own prefix so building for the emulator cannot overwrite
# the one a phone build links.
$sodium = if ($isX64) { "C:\ohos-libs\prefix-sodium-x86_64\lib\libsodium.a" }
          else { "C:\ohos-libs\prefix-sodium\lib\libsodium.a" }
#
# This check only exists so a missing archive fails loudly here instead of at load time on
# device, where it shows up as "sodium_base642bin: symbol not found" and a dead module.
if (-not (Test-Path $sodium)) {
  Write-Host "WARNING: cross-built libsodium not found at $sodium" -ForegroundColor Yellow
  Write-Host "         Run build_libsodium_ohos.ps1 (and setup_ohos_toolchain.ps1" -ForegroundColor Yellow
  Write-Host "         creates the C:\ohos-libs junction it is reached through)." -ForegroundColor Yellow
}

$cargoArgs = @()
if ($Check)   { $cargoArgs += "check" } else { $cargoArgs += "build" }
if ($Release) { $cargoArgs += "--release" }
$cargoArgs += @("--target", $target, "--lib")
if ($Package) { $cargoArgs += @("-p", $Package) }
if ($Features) { $cargoArgs += @("--features", $Features) }

Write-Host "cargo $($cargoArgs -join ' ')" -ForegroundColor Cyan
# Run cargo through cmd.exe so its stderr does not become a terminating error.
#
# Windows PowerShell 5.1 turns every native command's stderr write into an ErrorRecord, and this
# script runs with $ErrorActionPreference = Stop -- so a single cargo warning (they are emitted on
# a good build) aborted the build before it started. cmd's own 2>&1 folds stderr into stdout,
# where PowerShell only sees text. pwsh behaves either way; the detour costs nothing there.
$quotedArgs = ($cargoArgs | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
& cmd.exe /c "`"$cargo`" $quotedArgs 2>&1"
exit $LASTEXITCODE

