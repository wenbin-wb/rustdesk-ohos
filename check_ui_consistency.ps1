#!/usr/bin/env pwsh
# Assert that the UI's style values come from tokens rather than from literals.
#
# This is #61's "归零断言": the point is not that every number is bad, but that a page cannot drift
# by someone typing 14 where 16 was meant. The checks below have a whitelist because a handful of
# values are geometry rather than style -- a status dot's radius, an avatar's diameter -- and
# replacing those with a control-height token would be worse than leaving them.
#
# Usage: pwsh -File check_ui_consistency.ps1
# Exit 0 when clean.

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Join-Path $here "entry\src\main\ets"
$files = Get-ChildItem $root -Recurse -File -Include *.ets

$failed = 0
function Report([string]$name, [object[]]$hits) {
  if ($hits.Count -eq 0) {
    Write-Host "  PASS  $name"
    return
  }
  Write-Host "  FAIL  $name ($($hits.Count))" -ForegroundColor Red
  $hits | Select-Object -First 12 | ForEach-Object {
    Write-Host "        $($_.Filename):$($_.LineNumber): $($_.Line.Trim())"
  }
  if ($hits.Count -gt 12) { Write-Host "        … and $($hits.Count - 12) more" }
  $script:failed++
}

Write-Host "style literals"

# space: <n> — the five that remain are values with no exact token (3, 5) or List space:0, which
# means "no gap" and reads better as a literal. Everything else must be a token.
$spaceAllowed = @(
  'PeerCard.ets',     # space: 3, name to subtitle
  'SessionToolbar.ets' # space: 5, icon to label
)
$space = $files | Select-String -Pattern 'space: [1-9]' |
  Where-Object { $spaceAllowed -notcontains $_.Filename }
Report "space: <number>" @($space)

# .height()/.width() with a bare number. Tokenised: 40/44/48. Geometry: dots, avatars, the key
# chip, and the tag cap.
# Each entry is "file:value" — a flat list, because nesting a Where-Object inside one changes what
# $_ refers to and silently matches nothing.
$sizeAllowed = @(
  'AddressBookTab.ets:10',   # tag dot
  'AddressBookTab.ets:76',   # tag chip max width
  'PeerCard.ets:7',          # tag dot on a device card
  'RemoteSessionPage.ets:96', # modifier key height
  'RemoteSessionPage.ets:0',  # the 0x0 field that only exists to raise the system keyboard
  'SessionBar.ets:0'          # the toolbar's divider height: 0 means "no divider", not a style value
)
$size = $files | Select-String -Pattern '\.(height|width)\(\d+\)' | Where-Object {
  $value = [int]([regex]::Match($_.Line, '\.(height|width)\((\d+)\)').Groups[2].Value)
  $sizeAllowed -notcontains "$($_.Filename):$value"
}
Report ".height()/.width() literal" @($size)

# borderRadius(<n>) — a round control is allowed (radius = half the side, which is geometry).
$radiusAllowed = @(
  'SectionCard.ets:4',        # half of the 8vp status dot
  'SettingsTab.ets:22',       # half of the 44vp avatar
  'RemoteSessionPage.ets:16'  # capsule hint
)
$radius = $files | Select-String -Pattern 'borderRadius\(\d+\)' | Where-Object {
  $value = [int]([regex]::Match($_.Line, 'borderRadius\((\d+)\)').Groups[1].Value)
  $radiusAllowed -notcontains "$($_.Filename):$value"
}
Report "borderRadius(<number>)" @($radius)

Write-Host "logging"

# An Error's message is not enumerable, so this logs "{}".
#
# `errors.ets` is the one place allowed to call it: messageOf() uses it for a *non-Error* object,
# which is the opposite case -- a plain object's fields are enumerable and are the whole
# description. Everywhere else must go through messageOf.
$logs = $files | Select-String -Pattern 'JSON\.stringify\(e\)' |
  Where-Object { $_.Filename -ne 'errors.ets' }
Report "JSON.stringify(e)" @($logs)

Write-Host "resources"

$bad = $files | Select-String -Pattern 'Text\(''[A-Za-z][^'']{2,}'''
Report "literal English in Text()" @($bad)

if ($failed -gt 0) {
  Write-Host "`n$failed check(s) failed" -ForegroundColor Red
  exit 1
}
Write-Host "`nAll checks passed"
exit 0
