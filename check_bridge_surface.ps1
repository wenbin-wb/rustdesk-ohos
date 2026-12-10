# Verify that the three layers describing the native module agree.
#
# The bridge's exports are declared three times, and all three have to match:
#
#   native/src/lib.rs                              what Rust actually exports
#   entry/src/main/types/librustdesk_ohos/index.d.ts   what ArkTS is told exists
#   entry/src/main/ets/platform/RustDeskBridge.ets     what the app calls through
#
# Nothing else checks this. ArkTS type-checks calls against RustDeskBridge's own interface, so a
# member declared there and missing from the native module compiles, loads, and throws only when
# the user reaches that code path -- which is how sessionLogin reached a device missing and
# surfaced as "could not submit the password" on a password prompt.
#
# Usage: pwsh -File check_bridge_surface.ps1

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$lib  = Join-Path $here "native\src\lib.rs"
$dts  = Join-Path $here "entry\src\main\types\librustdesk_ohos\index.d.ts"
$facade = Join-Path $here "entry\src\main\ets\platform\RustDeskBridge.ets"

$libText = Get-Content -Raw $lib

# Exports come from two places: a bare #[napi] attribute, whose name is the function's own in
# camelCase, and #[napi(js_name = "...")], including the ones the macros expand.
$exported = New-Object System.Collections.Generic.HashSet[string]
foreach ($m in [regex]::Matches($libText, '#\[napi\(js_name\s*=\s*"([A-Za-z0-9_]+)"\)\]')) {
  [void]$exported.Add($m.Groups[1].Value)
}
foreach ($m in [regex]::Matches($libText, '=>\s*"([A-Za-z0-9_]+)"')) {
  [void]$exported.Add($m.Groups[1].Value)
}
foreach ($m in [regex]::Matches($libText, '#\[napi\]\s*(?:\r?\n\s*)*pub fn ([a-z0-9_]+)')) {
  $snake = $m.Groups[1].Value
  $parts = $snake.Split('_')
  $camel = $parts[0] + (($parts[1..($parts.Count - 1)] | ForEach-Object {
    if ($_.Length -gt 0) { $_.Substring(0,1).ToUpper() + $_.Substring(1) } else { $_ }
  }) -join '')
  [void]$exported.Add($camel)
}

$declared = New-Object System.Collections.Generic.HashSet[string]
foreach ($m in [regex]::Matches((Get-Content -Raw $dts), 'export (?:declare )?const ([A-Za-z0-9_]+)')) {
  [void]$declared.Add($m.Groups[1].Value)
}

# The facade's interface members are the names the app is allowed to call.
$facadeText = Get-Content -Raw $facade
$ifaceBlock = [regex]::Match($facadeText, 'interface RustDeskNative\s*\{(?<body>[\s\S]*?)\r?\n\}')
$called = New-Object System.Collections.Generic.HashSet[string]
if ($ifaceBlock.Success) {
  foreach ($m in [regex]::Matches($ifaceBlock.Groups['body'].Value, '^\s{2}([A-Za-z0-9_]+)\s*[(:]', 'Multiline')) {
    [void]$called.Add($m.Groups[1].Value)
  }
}

$fail = $false

# Everything the facade calls must exist natively, or the call is undefined at runtime.
$missingNative = $called | Where-Object { -not $exported.Contains($_) } | Sort-Object
if ($missingNative) {
  $fail = $true
  Write-Host "DECLARED IN RustDeskBridge BUT NOT EXPORTED BY lib.rs:" -ForegroundColor Red
  $missingNative | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
}

# Everything lib.rs exports must be declared in index.d.ts. This direction was missing at first,
# and it let nine exports sit in Rust and in neither of the other two layers: ArkTS could not see
# them, the app could not call them, and the check reported success because nothing called them.
$undeclared = $exported | Where-Object { -not $declared.Contains($_) } | Sort-Object
if ($undeclared) {
  $fail = $true
  Write-Host "EXPORTED BY lib.rs BUT NOT DECLARED IN index.d.ts:" -ForegroundColor Red
  $undeclared | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
}

# Everything the facade calls must be declared in index.d.ts, or ArkTS's own view of the module
# disagrees with the interface it is checked against.
$missingDecl = $called | Where-Object { -not $declared.Contains($_) } | Sort-Object
if ($missingDecl) {
  $fail = $true
  Write-Host "DECLARED IN RustDeskBridge BUT NOT IN index.d.ts:" -ForegroundColor Red
  $missingDecl | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
}

if ($fail) {
  Write-Host ""
  Write-Host "A member that exists in one layer and not the others compiles and then fails on device." -ForegroundColor Yellow
  exit 1
}

Write-Host "Bridge surface OK: $($exported.Count) exported, $($declared.Count) declared, $($called.Count) called" -ForegroundColor Green

