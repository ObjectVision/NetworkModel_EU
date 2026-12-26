# (Re)build the status-quo<->frontier ANALYSIS slide section at the end of a deck.
# Idempotent: first DELETES any existing analysis slides (matched by title prefix),
# then appends the current doc\charts\*.png set. Safe to re-run after regenerating
# the charts (e.g. interp1 -> interp2) without duplicating slides.
#   powershell -File doc\rebuild_analysis_slides.ps1 [-Deck doc\lambda_sweep6.2.pptx]
# The notes name pages of the deck and the number of areas as {P_...} and {AREAS}, filled in from
# doc\deck_pages.json and doc\agg_data.json (build_deck.mjs, build_charts.py); the Netherlands figures {NL_...}
# come from doc\deck_data.json.
param([string]$Deck = "doc\lambda_sweep6.2.pptx")
$ErrorActionPreference = "Stop"
Set-Location (Split-Path -Parent $PSScriptRoot)   # repo root

$RANK = 0.9130      # rank charts  1680x1840
$CLOUD = 1.4516     # point clouds 1800x1240
$LAXIS = 2.8333     # lambda-axis charts 2380x840 (doc\lambda_axis_chart.py)
$XMAP = 1.7616      # cross-lambda maps 1175x667 (doc\cross_lambda_map_figure.py, slide version: GeoDMS viewport + legend)
$charts = @(
  @{f='doc\charts\lambda_axis_AGGREGATE.png';    t='The sweep read along lambda  -  all {AREAS} areas: travel-cost bounds (left) and facility count (right)'; r=$LAXIS; n='x = lambda, the price per location (log scale). Left axis: LP relaxation (lower bound) and multistart integer solution (upper bound) on travel cost. Right axis: the LP-relaxed count sum_y and the integer count n_open = round(sum_y); they coincide by construction - the certified gap is on TOTAL cost only ({P_MULTISTART}). Dotted = baseline: S2 is where travel crosses its baseline, S1 where the count does; the guides are interpolated crossings, each labelled with the quantity that defines it - S1 with its facility count (today''s) and the facility cost lambda x N at that lambda, S2 with its travel cost (today''s) - so S1 reads the same count under LINEAR and LOGISTIC. The count axis is logarithmic and shared by both panels: same height = same count.'},
  @{f='doc\charts\lambda_axis_Netherlands.png';  t='The sweep read along lambda  -  Netherlands: travel-cost bounds (left) and facility count (right)'; r=$LAXIS; n='Same reading as the aggregate. The count falls over two decades of lambda before the travel bounds separate; under LINEAR they open only above ~EUR 50,000 per location, beyond S2, so the S1/S2 figures sit where lower and upper bound agree. S1 is {NL_CELLS} facilities under both cost functions by construction; the S1 rows on the Netherlands slide ({NL_S1_LIN} LINEAR, {NL_S1_LOG} LOGISTIC) are the integer solutions at the lambda pinned by bisection, within 1% of that count (#52, {P_CHOICE}).'},
  @{f='doc\charts\pointcloud_LINEAR.png';        t='Baselines and their frontier projections  -  LINEAR';   r=$CLOUD},
  @{f='doc\charts\pointcloud_LOGISTIC.png';      t='Baselines and their frontier projections  -  LOGISTIC'; r=$CLOUD},
  @{f='doc\charts\rank_lambda_LINEAR.png';       t='Cross-lambda: lambda at the balanced-improvement crossing, ranked  -  LINEAR';   r=$RANK; n='Cross-lambda (Lewis''s p21) = the lambda at the balanced-improvement crossing, read there as a revealed network preference. For one geography it falls as today''s pharmacy count rises, so across areas it moves with residents per pharmacy (p3) as well as with policy. EUR only via the placeholder EUR 100,000 per location (REGIO review, Brons/BN): the ranking does not depend on it.'},
  @{f='doc\charts\rank_lambda_LOGISTIC.png';     t='Cross-lambda: lambda at the balanced-improvement crossing, ranked  -  LOGISTIC'; r=$RANK; n='Cross-lambda (Lewis''s p21) = the lambda at the balanced-improvement crossing, read there as a revealed network preference. For one geography it falls as today''s pharmacy count rises, so across areas it moves with residents per pharmacy (p3) as well as with policy. EUR only via the placeholder EUR 100,000 per location (REGIO review, Brons/BN): the ranking does not depend on it.'},
  @{f='doc\charts\cross_lambda_map_LINEAR_slide.png';   t='Cross-lambda per study area on the map  -  LINEAR';   r=$XMAP; n='Green = low cross-lambda (a location buys little travel), red = high; EUR per location via the placeholder EUR 100,000 (= w x 100,000), so read the ranking, not the amounts. FR/IT/SE/PL/RO/ES are drawn as their NUTS-1 regions, Portugal as its mainland; grey = not in the study. Rendered by GeoDMS 20.19 from cfg\cross_lambda_map.dms on the NUTS 2021 boundaries (EPSG:3035); the same classes as the ranked list two slides back.'},
  @{f='doc\charts\cross_lambda_map_LOGISTIC_slide.png'; t='Cross-lambda per study area on the map  -  LOGISTIC'; r=$XMAP; n='Same map for the logistic cost: its lambda is on its own scale (the cost c(t) is dimensionless, so lambda per location is about 1/100 of the linear one), hence classes at one hundredth of the linear breaks; compare areas, not functions. The picture is the one of the linear cost with moves at the class edges: Belgium, the north of Italy and four of the six Spanish regions stay lowest, the Nordic areas highest, and Austria and Finland join the top class.'},
  @{f='doc\charts\xlambda_scatter_LINEAR.png'; t='Cross-lambda against residents per location, by OECD archetype  -  LINEAR'; r=$CLOUD; n='x = residents per 1 km2 pharmacy location today (the count the frontier uses), y = cross-lambda, both on log scales. The dotted line is the log-log least-squares fit over all areas - the part of cross-lambda that today''s density predicts; the distance to it is what is left for geography and policy. Archetype colours as on the map of Lewis''s benchmarking deck (p22-23). Residuals per area: doc\cross_lambda_residuals_<FN>.csv (doc\cross_lambda_scatter.py).'},
  @{f='doc\charts\xlambda_scatter_LOGISTIC.png'; t='Cross-lambda against residents per location, by OECD archetype  -  LOGISTIC'; r=$CLOUD; n='x = residents per 1 km2 pharmacy location today (the count the frontier uses), y = cross-lambda, both on log scales. The dotted line is the log-log least-squares fit over all areas - the part of cross-lambda that today''s density predicts; the distance to it is what is left for geography and policy. Archetype colours as on the map of Lewis''s benchmarking deck (p22-23). Residuals per area: doc\cross_lambda_residuals_<FN>.csv (doc\cross_lambda_scatter.py).'},
  @{f='doc\charts\rank_area_LINEAR.png';         t='Improvement-potential rectangle area (raw), ranked  -  LINEAR';   r=$RANK},
  @{f='doc\charts\rank_area_LOGISTIC.png';       t='Improvement-potential rectangle area (raw), ranked  -  LOGISTIC'; r=$RANK},
  @{f='doc\charts\rank_area_rel_LINEAR.png';     t='Improvement potential relative to baseline facility x travel cost  -  LINEAR';   r=$RANK},
  @{f='doc\charts\rank_area_rel_LOGISTIC.png';   t='Improvement potential relative to baseline facility x travel cost  -  LOGISTIC'; r=$RANK}
)
$pg = (Get-Content 'doc\deck_pages.json' -Raw -Encoding UTF8 | ConvertFrom-Json).pages
$nAreas = (Get-Content 'doc\agg_data.json' -Raw -Encoding UTF8 | ConvertFrom-Json).LINEAR.n_regions
$nl = (Get-Content 'doc\deck_data.json' -Raw -Encoding UTF8 | ConvertFrom-Json) | Where-Object { $_.region -eq 'Netherlands' }
$inv = [Globalization.CultureInfo]::InvariantCulture
$nlTok = @{ '{NL_CELLS}' = $nl.func.LINEAR.baseline.cells; '{NL_S1_LIN}' = $nl.func.LINEAR.scen.S1.n_open; '{NL_S1_LOG}' = $nl.func.LOGISTIC.scen.S1.n_open }
foreach ($c in $charts) {
  foreach ($k in @('t', 'n')) {
    if ($c.ContainsKey($k)) { $c[$k] = $c[$k].Replace('{AREAS}', "$nAreas").Replace('{P_MULTISTART}', "p$($pg.multistart)").Replace('{P_CHOICE}', "p$($pg.choice)"); foreach ($t in $nlTok.Keys) { $c[$k] = $c[$k].Replace($t, [string]::Format($inv, '{0:N0}', [double]$nlTok[$t])) } }
  }
}
# PGEU, the source of the Spanish pharmacy data, requires this disclaimer, verbatim, with every result
# that uses them (OECD mail of 18 Dec 2026): under the title of every analysis slide that includes the
# Spanish areas, i.e. all but the Netherlands one
$pgeu = 'Spanish pharmacy data (PGEU): "Although this information is based on public sources, it is the result of cross-referencing various databases at a specific point in time and therefore represents a snapshot; as such, we cannot guarantee that it is fully up to date."'
# any slide whose title starts with one of these is a previously-built analysis slide
$prefixes = @('The sweep read along lambda',
              'Baselines and their frontier projections',
              'Lambda at the balanced-improvement',
              'Cross-lambda',
              'Improvement-potential rectangle',
              'Improvement potential relative')

$deckPath = (Resolve-Path $Deck).Path
$pp = New-Object -ComObject PowerPoint.Application
$d = $pp.Presentations.Open($deckPath, $false, $false, $false)
$before = $d.Slides.Count

# --- delete existing analysis slides (walk backwards; indices shift on delete) ---
$removed = 0
for ($i = $d.Slides.Count; $i -ge 1; $i--) {
  $s = $d.Slides.Item($i)
  if ($s.Shapes.Count -lt 1) { continue }
  $txt = ""
  try { if ($s.Shapes.Item(1).HasTextFrame) { $txt = $s.Shapes.Item(1).TextFrame.TextRange.Text } } catch { $txt = "" }
  foreach ($p in $prefixes) {
    if ($txt -and $txt.StartsWith($p)) { $s.Delete(); $removed++; break }
  }
}

# --- append the current chart set ---
$SW = 960.0; $SH = 540.0; $availTop = 70.0; $availH = 450.0
foreach ($c in $charts) {
  if (-not (Test-Path $c.f)) { Write-Warning "missing chart: $($c.f)"; continue }
  $slide = $d.Slides.Add($d.Slides.Count + 1, 12)   # 12 = ppLayoutBlank
  $tb = $slide.Shapes.AddTextbox(1, 30, 15, 900, 45)
  $tb.TextFrame.TextRange.Text = $c.t
  $tb.TextFrame.TextRange.Font.Size = 20
  $tb.TextFrame.TextRange.Font.Bold = $true
  $tb.TextFrame.TextRange.Font.Name = 'Calibri'
  $tb.TextFrame.TextRange.Font.Color.RGB = 0x503010
  if ($c.f -notlike '*Netherlands*') {
    $pb = $slide.Shapes.AddTextbox(1, 30, 47, 900, 20)
    $pb.TextFrame.TextRange.Text = $pgeu
    $pb.TextFrame.TextRange.Font.Size = 7
    $pb.TextFrame.TextRange.Font.Italic = $true
    $pb.TextFrame.TextRange.Font.Name = 'Calibri'
    $pb.TextFrame.TextRange.Font.Color.RGB = 0x948779
  }
  $h = $availH; if ($c.n) { $h = $availH - 35 }   # a tall chart with a note leaves room for two note lines
  $w = $h * $c.r
  if ($w -gt 920) { $w = 920; $h = $w / $c.r }
  $picTop = $availTop + ($availH - $h) / 2
  [void]$slide.Shapes.AddPicture((Resolve-Path $c.f).Path, $false, $true, ($SW - $w) / 2, $picTop, $w, $h)
  if ($c.n) {   # caveat under the chart (ASCII only: this file has no BOM, PS 5.1 would read UTF-8 as ANSI).
                # Placed just below the picture, so a wide chart (which is short) leaves room for a
                # two-line note; a tall chart keeps the old fixed position at the slide's foot.
    $noteTop = [Math]::Min(508.0, $picTop + $h + 6)
    $nb = $slide.Shapes.AddTextbox(1, 30, $noteTop, 900, 20)
    $nb.TextFrame.TextRange.Text = $c.n
    $nb.TextFrame.TextRange.Font.Size = 8.5
    $nb.TextFrame.TextRange.Font.Italic = $true
    $nb.TextFrame.TextRange.Font.Name = 'Calibri'
    $nb.TextFrame.TextRange.Font.Color.RGB = 0x7B6B5B
  }
}
$d.Save()
"deck: $deckPath"
"  slides before=$before  removed=$removed  added=$($charts.Count)  after=$($d.Slides.Count)"
$d.Close(); $pp.Quit(); [System.Runtime.Interopservices.Marshal]::ReleaseComObject($pp) | Out-Null

# The file properties name the organisation. The base deck brings its own author along, and PowerPoint
# writes the Windows user as the last editor on every save, so both are set in the closed file.
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::Open($deckPath, 'Update')
$entry = $zip.GetEntry('docProps/core.xml')
$rd = New-Object IO.StreamReader($entry.Open(), [Text.Encoding]::UTF8); $xml = $rd.ReadToEnd(); $rd.Close()
$xml = $xml -replace '(<dc:creator>)[^<]*(</dc:creator>)', '${1}Object Vision${2}' -replace '(<cp:lastModifiedBy>)[^<]*(</cp:lastModifiedBy>)', '${1}Object Vision${2}'
$entry.Delete()
$wr = New-Object IO.StreamWriter($zip.CreateEntry('docProps/core.xml').Open(), (New-Object Text.UTF8Encoding($false))); $wr.Write($xml); $wr.Close()
$zip.Dispose()
"author and last editor: Object Vision"
