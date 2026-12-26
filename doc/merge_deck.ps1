# Merge the concept slides of an existing deck (slides 2-4 of the base: Scenarios, Pareto
# frontier, Why fractional; its slide 1 title is dropped in favour of the generated one)
# with freshly generated region/summary slides, via PowerPoint COM. Operates on a COPY of the base deck and never calls
# Quit (COM may attach to a running PowerPoint where the base deck is open).
#
#   powershell -File merge_deck.ps1 [-Base lambda_sweep4.pptx] [-Insert region_summary.pptx]
#                                   [-Out lambda_sweep6.1.pptx] [-KeepFirst 4]
param(
  [string]$Base    = "$PSScriptRoot\lambda_sweep4.pptx",
  [string]$Insert  = "$PSScriptRoot\region_summary.pptx",
  [string]$Out     = "$PSScriptRoot\lambda_sweep6.1.pptx",
  [int]   $KeepFirst = 4,
  [int]   $MapsSlide = 0   # 0 = skip (default since 15 Sep 2026: build_deck.mjs generates the NL maps slide from the S1/S2 arrows); 6 = the hand-made GeoDMS screenshot of 21 May 2026 in $Base, carried over after the NL results slide
)
$ErrorActionPreference = "Stop"
# PowerPoint resolves a relative SaveAs path against its own folder (Documents), not ours
if (-not [IO.Path]::IsPathRooted($Out)) { $Out = Join-Path (Get-Location) $Out }
$copy = Join-Path $env:TEMP ("deck_merge_{0}.pptx" -f ([guid]::NewGuid().ToString("N").Substring(0,8)))
Copy-Item $Base $copy -Force

$pp  = New-Object -ComObject PowerPoint.Application
$mso = [Microsoft.Office.Core.MsoTriState]
$deck = $pp.Presentations.Open($copy, $mso::msoFalse, $mso::msoFalse, $mso::msoFalse)
Write-Host "opened base copy: $($deck.Slides.Count) slides; keeping first $KeepFirst"

# drop the old result slides (everything after KeepFirst), back-to-front
for ($i = $deck.Slides.Count; $i -gt $KeepFirst; $i--) { $deck.Slides.Item($i).Delete() }

# append the new slides after the kept concept slides
$n = $deck.Slides.InsertFromFile($Insert, $KeepFirst)
Write-Host "inserted $n slides -> total $($deck.Slides.Count)"

# InsertFromFile gives the inserted slides the base deck's master background and drops their
# own, so the dark summary slide came out with white text on white (slide 64 of deck 5, 81 of
# deck 6). Copy each generated slide's own solid background back from a read-only copy of $Insert.
$insCopy = Join-Path $env:TEMP ("insert_{0}.pptx" -f ([guid]::NewGuid().ToString("N").Substring(0,8)))
Copy-Item $Insert $insCopy -Force
$src = $pp.Presentations.Open($insCopy, $mso::msoTrue, $mso::msoFalse, $mso::msoFalse)
$nbg = 0
for ($i = 1; $i -le $n; $i++) {
  $s = $src.Slides.Item($i)
  if ($s.FollowMasterBackground -ne 0 -or $s.Background.Fill.Type -ne 1) { continue }   # 1 = msoFillSolid
  $d = $deck.Slides.Item($KeepFirst + $i)
  $d.FollowMasterBackground = $mso::msoFalse
  $d.Background.Fill.Solid()
  $d.Background.Fill.ForeColor.RGB = $s.Background.Fill.ForeColor.RGB
  $nbg++
}
$src.Close()
Remove-Item $insCopy -Force -ErrorAction SilentlyContinue
Write-Host "restored the own background of $nbg inserted slides"

# drop the base deck's hand-written title slide (May 2026, never updated); the generator's
# title slide replaces it and is moved to position 1 below. Found by marker so the base
# file itself need not change.
foreach ($sl in $deck.Slides) {
  $txt = ""
  foreach ($sh in $sl.Shapes) { if ($sh.HasTextFrame) { $txt += $sh.TextFrame.TextRange.Text } }
  if ($txt -cmatch "what the Netherlands sweep tells us") { $sl.Delete(); Write-Host "dropped the base title slide"; break }
}

# carry over the manually-authored NL maps slide from the base deck, placing it
# right after the Netherlands results slide. Rather than count the (now variable)
# number of leading descriptives / cap slides, find the NL results slide by its
# subtitle marker — robust to slide additions/removals. InsertFromFile reads a
# fresh copy so a locked/open $Base is not a problem.
if ($MapsSlide -gt 0) {
  $mapsCopy = Join-Path $env:TEMP ("maps_{0}.pptx" -f ([guid]::NewGuid().ToString("N").Substring(0,8)))
  Copy-Item $Base $mapsCopy -Force
  $nlPos = 0
  foreach ($sl in $deck.Slides) {
    $txt = ""
    foreach ($sh in $sl.Shapes) { if ($sh.HasTextFrame) { $txt += $sh.TextFrame.TextRange.Text } }
    if ($txt -match "multistart vs the LP-relax frontier") { $nlPos = $sl.SlideIndex; break }
  }
  if ($nlPos -eq 0) { $nlPos = $KeepFirst + 5 }   # fallback if the marker isn't found
  $m = $deck.Slides.InsertFromFile($mapsCopy, $nlPos, $MapsSlide, $MapsSlide)
  Write-Host "carried over $m maps slide(s) after NL results (slide $nlPos) -> total $($deck.Slides.Count)"
  Remove-Item $mapsCopy -Force -ErrorAction SilentlyContinue
}

# Move the generated concept slides into their positions among the kept slides:
#   title -> 1, agenda -> 2, descriptives -> 3..6, optimization-problem -> 7, scope -> 8, choice set -> 9,
#   tangent diagram -> 10, multistart summary -> 12.
# Each is generated at the head of $Insert and located by a marker phrase. Done
# last (after all index-based inserts) and in ascending target order; re-scan
# after every move because MoveTo shifts the indices.
function Move-ByMarker([string]$pattern, [int]$target) {
  $pos = 0
  foreach ($sl in $deck.Slides) {
    $txt = ""
    foreach ($sh in $sl.Shapes) { if ($sh.HasTextFrame) { $txt += $sh.TextFrame.TextRange.Text } }
    if ($txt -cmatch $pattern) { $pos = $sl.SlideIndex; break }   # case-sensitive: the agenda names the descriptives in lower case
  }
  if ($pos -gt 0 -and $pos -ne $target) { $deck.Slides.Item($pos).MoveTo($target); Write-Host "moved '$pattern' slide $pos -> $target" }
}
# Order (REGIO review, BN comment 4): what EXISTS before what we OPTIMISE, so the four
# descriptives slides go straight after the agenda. The two slides sharing a title are
# told apart by their subtitle. Then the model block, then (BN 41/42) the tangent
# diagram right before the kept "Scenarios" slide, and multistart after it.
# The targets come from build_deck.mjs (deck_pages.json): the number of descriptive tables, and
# so every page after them, follows the data. Moved in increasing page order, the base deck's
# scenario, Pareto and integrality slides end up between the model slides by themselves.
$pagesFile = Join-Path (Split-Path $Insert) "deck_pages.json"
$pages = Get-Content $pagesFile -Raw -Encoding UTF8 | ConvertFrom-Json
foreach ($mv in $pages.moves) { Move-ByMarker $mv.marker ([int]$mv.page) }
# page references the base deck's slides carry as fixed text
foreach ($pt in $pages.patches) {
  $hit = $false
  foreach ($sl in $deck.Slides) {
    $txt = ""
    foreach ($sh in $sl.Shapes) { if ($sh.HasTextFrame) { $txt += $sh.TextFrame.TextRange.Text } }
    if (-not $txt.Contains($pt.marker)) { continue }
    foreach ($sh in $sl.Shapes) {
      if ($sh.HasTextFrame -and $sh.TextFrame.TextRange.Text.Contains($pt.find)) {
        $null = $sh.TextFrame.TextRange.Replace($pt.find, $pt.repl); $hit = $true
      }
    }
  }
  if ($hit) { Write-Host "page reference $($pt.find) -> $($pt.repl) on '$($pt.marker)'" } else { Write-Warning "page reference $($pt.find) not found on '$($pt.marker)'" }
}

# ppSaveAsOpenXMLPresentation = 24
$deck.SaveAs($Out, 24)
$deck.Close()
Remove-Item $copy -Force -ErrorAction SilentlyContinue
Write-Host "saved $Out"
# NOTE: deliberately no `$pp.Quit()` so a user's open PowerPoint session is untouched.
