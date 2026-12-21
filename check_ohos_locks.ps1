#!/usr/bin/env pwsh
# The ohos path into the Rust core must not unwrap a poisoned mutex.
#
# panic = "abort": a poisoned lock on these call paths (the UI event queue, the per-session
# connection round state, the online-query channel) aborts the whole app. lock_recovering() takes
# the guard anyway because every one of these locks protects only recoverable state. Upstream
# core has many lock().unwrap() calls outside this path; those are tracked separately.
#
# Usage: pwsh -File check_ohos_locks.ps1
# Exit 0 when the ohos bridge files contain none.

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$files = @(
  (Join-Path $here "core\src\flutter.rs"),
  (Join-Path $here "core\src\flutter_ffi.rs")
)
# Match the whole file, not one line at a time: a chain spread over three lines
# (`config::...`, `.lock()`, `.unwrap()` -- main_get_new_stored_peers used to be one) is the same
# unsafe call and a per-line search reported it as clean.
$pattern = '\.\s*lock\s*\(\s*\)\s*\.\s*unwrap\s*\(\s*\)'
$hits = 0
foreach ($file in $files) {
  $text = Get-Content -Raw -Encoding UTF8 $file
  foreach ($m in [regex]::Matches($text, $pattern)) {
    $line = ($text.Substring(0, $m.Index) -split "`n").Count
    Write-Host "  FAIL  $([System.IO.Path]::GetFileName($file)):$line has lock().unwrap()" -ForegroundColor Red
    $hits++
  }
}
if ($hits -gt 0) {
  Write-Host "  $hits lock().unwrap() on the ohos bridge path" -ForegroundColor Red
  exit 1
}
Write-Host "  PASS  no lock().unwrap() in flutter.rs / flutter_ffi.rs"
exit 0
