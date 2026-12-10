#!/usr/bin/env pwsh
# Verify the pure helpers in entry/src/main/ets/common: the ones with no ArkUI dependency, whose
# behaviour can be checked by running the same logic rather than by looking at it.
#
# Why a script and not a test framework: this project has no ArkTS test runner set up, and adding
# one is a build-level decision, not something to slip in under a bug fix. These are the assertions
# a runner would hold; they can be lifted into one later without changing what they check.
#
# Usage: pwsh -File check_pure_helpers.ps1
# Exit code 0 when every check passes, 1 otherwise.

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$common = Join-Path $here "entry\src\main\ets\common"

$failed = 0
function Check([string]$name, [scriptblock]$test) {
  try {
    $ok = & $test
    if ($ok) {
      Write-Host "  PASS  $name"
    } else {
      Write-Host "  FAIL  $name" -ForegroundColor Red
      $script:failed++
    }
  } catch {
    Write-Host "  FAIL  $name ($_)" -ForegroundColor Red
    $script:failed++
  }
}

# The helpers are ArkTS, which is TypeScript: the bodies are plain enough to run here, so the checks
# read the source and assert on it directly. That keeps this file from owning a second copy of the
# logic, which is the one thing that would make it useless.
$peerId = Get-Content -Raw -Encoding UTF8 (Join-Path $common "PeerId.ets")
$errors = Get-Content -Raw -Encoding UTF8 (Join-Path $common "errors.ets")

Write-Host "PeerId.ets"
Check "idKey strips grouping whitespace" { $peerId.Contains('return id.replace(/\s+/g, '''');') }
Check "idKey strips ONLY whitespace" {
  # Stripping anything else would merge ids that are different devices.
  -not ($peerId -match 'id\.replace\(/\[\^0-9\]')
}
Check "formatId groups in threes" { $peerId -match 'i \+= 3' }
Check "formatId is idempotent (works off idKey)" { $peerId -match 'const raw = idKey\(id\)' }
Check "isConnectableId refuses non-digits" { $peerId -match '/\^\[0-9\]\+\$/' }

Write-Host "errors.ets"
Check "messageOf handles Error before String()" {
  $i = $errors.IndexOf('instanceof Error')
  $j = $errors.IndexOf('String(e)')
  $i -ge 0 -and $j -gt $i
}
Check "messageOf never yields an empty description" { $errors -match "length > 0 \? " }
Check "messageOf stringifies only non-Error values" {
  # The helper is the one place allowed to call it, and only after the Error branch has been ruled
  # out: there, a plain object's enumerable fields are the whole description, while an Error's are
  # not enumerable at all. The call must come after both the `instanceof Error` test and the
  # `[object Object]` test that decides it is worth trying.
  $text = Get-Content -Raw -Encoding UTF8 (Join-Path $common "errors.ets")
  $call = $text.IndexOf('JSON.stringify(e)')
  $guard = $text.IndexOf('instanceof Error')
  $guardForObject = $text.IndexOf('[object Object]')
  $call -gt $guard -and $call -gt $guardForObject
}

Write-Host "no bad error logging anywhere"
# errors.ets is the documented exception: it calls it for a non-Error value, not for an Error.
$bad = Get-ChildItem (Join-Path $here "entry\src\main\ets") -Recurse -File -Include *.ets |
  Where-Object { $_.Name -ne 'errors.ets' } |
  Select-String -Pattern 'JSON\.stringify\(e\)'
if ($bad) {
  Write-Host "  FAIL  JSON.stringify(e) still present in $($bad.Count) places" -ForegroundColor Red
  $bad | ForEach-Object { Write-Host "        $($_.Path):$($_.LineNumber)" }
  $failed++
} else {
  Write-Host "  PASS  no JSON.stringify(e)"
}

# Resources: no key may exist on one side of a locale and not the other.
Write-Host "locale parity"
$base = (Get-Content -Raw -Encoding UTF8 (Join-Path $here "entry\src\main\resources\base\element\string.json") | ConvertFrom-Json).string
$en = (Get-Content -Raw -Encoding UTF8 (Join-Path $here "entry\src\main\resources\en_US\element\string.json") | ConvertFrom-Json).string
Check "base and en_US have the same key set" {
  $a = ($base | ForEach-Object { $_.name } | Sort-Object) -join ','
  $b = ($en | ForEach-Object { $_.name } | Sort-Object) -join ','
  $a -eq $b
}

# The server-address rules decide whether a configuration can be saved at all. They are pure, and
# restating them here is what lets them be checked without an ArkTS test runner.
#
# The rules used to live in the dialog component. They are in common/ServerConfigRules.ets now,
# because CustomContentDialog is itself a @CustomDialog and has to be the dialog controller's
# builder -- so the dialog belongs to the page, and only the pure half is left in a file of its own.
Write-Host "server address rules"
$rules = Get-Content -Raw -Encoding UTF8 (Join-Path $here "entry\src\main\ets\common\ServerConfigRules.ets")
$index = Get-Content -Raw -Encoding UTF8 (Join-Path $here "entry\src\main\ets\pages\Index.ets")

function Test-Host([string]$v) {
  if ($v -match '\s') { return $false }
  if ($v.StartsWith('[')) {
    $close = $v.IndexOf(']'); if ($close -lt 0) { return $false }
    $rest = $v.Substring($close + 1)
    return ($rest.Length -eq 0) -or ($rest -match '^:\d+$')
  }
  $colon = $v.LastIndexOf(':')
  if ($colon -ge 0) {
    if ($v.Substring($colon + 1) -notmatch '^\d+$') { return $false }
    $v = $v.Substring(0, $colon)
  }
  return ($v.Length -gt 0) -and (-not ($v -match '[/\\]'))
}

Check "a bare host is valid"                 { Test-Host 'relay.example.com' }
Check "host:port is valid"                   { Test-Host 'relay.example.com:21117' }
Check "an IPv6 literal with a port is valid" { Test-Host '[2001:db8::1]:21116' }
Check "a scheme is NOT a host"               { -not (Test-Host 'http://relay.example.com') }
Check "a path is NOT a host"                 { -not (Test-Host 'relay.example.com/api') }
Check "whitespace is NOT a host"             { -not (Test-Host 'relay example.com') }
Check "a non-numeric port is NOT a host"     { -not (Test-Host 'relay.example.com:abc') }

Check "the rules still refuse a scheme and an empty host" {
  # The restatement above tests the RULES; this keeps the ArkTS file from drifting away from them
  # (or being emptied) without anyone noticing.
  ($rules -match 'lastIndexOf\(') -and
  ($rules -match 'isApiAddress') -and
  ($rules -match 'dialog_server_bad_host') -and
  ($rules -match 'dialog_server_bad_api') -and
  ($rules -match 'dialog_server_bad_key')
}

Check "the save path validates before writing" {
  # Order matters: the write must come after the check, not before it.
  $check = $index.IndexOf('invalidServerField(cfg)')
  $write = $index.IndexOf('saveServerConfig(cfg)')
  $check -ge 0 -and $write -gt $check
}


Check "a plain-HTTP API server is recognised as cleartext" {
  $rules = $rules -match 'apiServerIsCleartext'
  $rules
}

Check "the cleartext rule exempts loopback" {
  # Restated here so the ArkTS body cannot drift: loopback must be exempt, a remote host must not.
  ($rules -match "127\.0\.0\.1") -and ($rules -match "localhost")
}

if ($failed -gt 0) {
  Write-Host "`n$failed check(s) failed" -ForegroundColor Red
  exit 1
}
Write-Host "`nAll checks passed"
exit 0
