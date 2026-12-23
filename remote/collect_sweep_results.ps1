# collect_sweep_results.ps1 [-Dest <transfer folder>] [-StatusOnly]
#                           [-RepoDir <this repo>] [-LocalDataProjDir C:\LocalData\networkmodel_eu]
# Runs on the machine that built the inputs (transfer folder: common.ps1). Shows for each row
# of jobs.csv whether its sweep is done, running, failed or still pending, with the last line
# each runner wrote. Then, unless -StatusOnly, copies every finished sweep from
# results\<machine>\ to where this machine's own sweeps write, so build_deck_data.py and the
# other scripts find it: the log to <repo>\logs\, the arrow folders to <LocalDataProjDir>,
# the excluded-regions file to <repo>\scratch\. logs\ is not under version control, so an
# existing log that differs is first moved to logs\superseded\. A log that is already there
# unchanged is skipped, with its data. Pin jobs (pin_cross.jl) are collected the same way: their
# run log pinrun_*.log, the pin_<area>_<func>.log and pingroup_<country>_<func>.log of their
# areas, and the arrow folders of the pinned rows.
param(
  [string]$Dest = '',
  [switch]$StatusOnly,
  [string]$RepoDir = (Split-Path $PSScriptRoot -Parent),
  [string]$LocalDataProjDir = 'C:\LocalData\networkmodel_eu'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
$Dest = Resolve-TransferDir $Dest
$resRoot = Join-Path $Dest 'results'
$machines = @(Get-ChildItem -LiteralPath $resRoot -Directory -ErrorAction SilentlyContinue)

$rows = @()
$listed = @()   # the rows of jobs.csv (sweeps by default) and pin\jobs.csv (pin jobs by default)
foreach ($f in @(@{ Path = (Join-Path $Dest 'jobs.csv'); Kind = 'sweep' }, @{ Path = (Join-Path $Dest 'pin\jobs.csv'); Kind = 'pin' })) {
  if (-not (Test-Path -LiteralPath $f.Path)) { continue }
  foreach ($r in Import-Csv -LiteralPath $f.Path) {
    if (-not ($r.PSObject.Properties['kind'] -and $r.kind)) { $r | Add-Member -NotePropertyName kind -NotePropertyValue $f.Kind -Force }
    $listed += $r
  }
}
if ($listed.Count) {
  foreach ($j in $listed | Sort-Object machine, { [int]$_.order }) {
    $kind = $j.kind.ToLower()
    $name = switch ($kind) {
      'pin'      { "pinrun_$($j.area)_$($j.func.ToUpper()).log" }
      'pingroup' { "pinrun_group_$($j.area)_$($j.func.ToUpper()).log" }
      default    { "sweep_$($j.area)_$($j.func.ToUpper()).log" }
    }
    $state = 'pending'; $where = ''; $info = ''
    foreach ($m in $machines) {
      $done = Join-Path $m.FullName "logs\$name"
      $run  = Join-Path $m.FullName "running\$name"
      $fail = Join-Path $m.FullName "failed\$name"
      $complete = if ($kind -eq 'sweep') { Test-SweepLogComplete $done } else {
        (Test-Path -LiteralPath $done) -and [bool]((Get-Content -LiteralPath $done -Tail 3) -match 'pin run complete') }
      if ($complete) { $state = 'done'; $where = $m.Name; $info = (Get-Item -LiteralPath $done).LastWriteTime.ToString('dd MMM HH:mm'); break }
      if (Test-Path -LiteralPath $run) {
        $solves = @(Select-String -LiteralPath $run -Pattern 'HiGHS run time|solved w=').Count
        $state = 'running'; $where = $m.Name; $info = "$solves solves by $((Get-Item -LiteralPath $run).LastWriteTime.ToString('dd MMM HH:mm'))"
      } elseif ($state -eq 'pending' -and (Test-Path -LiteralPath $fail)) { $state = 'failed'; $where = $m.Name }
    }
    $rows += [pscustomobject]@{ assigned = $j.machine; kind = $kind; area = $j.area; func = $j.func.ToUpper(); state = $state; on = $where; info = $info }
  }
  $rows | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
  $rows | Group-Object state | ForEach-Object { Write-Host ("{0,-8} {1}" -f $_.Name, $_.Count) }
}
foreach ($s in Get-ChildItem -LiteralPath (Join-Path $Dest 'status') -Filter '*.log' -ErrorAction SilentlyContinue) {
  Write-Host ("{0,-10} {1}" -f $s.BaseName, (Get-Content -LiteralPath $s.FullName -Tail 1))
}
if ($StatusOnly) { return }

$logs = Join-Path $RepoDir 'logs'
$collected = 0
foreach ($m in $machines) {
  foreach ($log in Get-ChildItem -LiteralPath (Join-Path $m.FullName 'logs') -Filter 'sweep_*.log' -ErrorAction SilentlyContinue) {
    if (-not (Test-SweepLogComplete $log.FullName)) { continue }
    if ($log.Name -notmatch '^sweep_(.+)_(LINEAR|LOGISTIC|QUADRATIC|PIECEWISE)\.log$') { continue }
    $a = $Matches[1]; $f = $Matches[2]
    $target = Join-Path $logs $log.Name
    if (Test-Path -LiteralPath $target) {
      if ((Get-FileHash -LiteralPath $target).Hash -eq (Get-FileHash -LiteralPath $log.FullName).Hash) { continue }
      $sup = Join-Path $logs 'superseded'
      New-Item -ItemType Directory -Force -Path $sup | Out-Null
      Move-Item -LiteralPath $target -Destination (Join-Path $sup ("{0}.{1}.log" -f $log.BaseName, (Get-Item -LiteralPath $target).LastWriteTime.ToString('yyyyMMdd-HHmmss')))
    }
    foreach ($kind in 'NewPharmacies', 'ExistingPharmacies') {
      $from = Join-Path $m.FullName "data\$kind\$a\lambda_sweep\$f"
      if (Test-Path -LiteralPath $from) {
        & robocopy $from (Join-Path $LocalDataProjDir "$kind\$a\lambda_sweep\$f") /E /R:3 /W:10 /NP /NJH /NJS /NFL /NDL | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy of $from failed ($LASTEXITCODE)" }
      }
    }
    $csv = Join-Path $m.FullName "scratch\excluded_regions_$a.csv"
    if (Test-Path -LiteralPath $csv) { Copy-Item -LiteralPath $csv -Destination (Join-Path $RepoDir 'scratch') -Force }
    Copy-Item -LiteralPath $log.FullName -Destination $target
    Write-Host "collected $a $f from $($m.Name)"
    $collected++
  }
}
Write-Host "$collected sweep(s) collected"

# Pin jobs: a finished run log (ends in 'pin run complete') brings the area and group logs it
# wrote, which end in 'pin status: done', and the arrow folders of their areas.
function Copy-LogSuperseding([string]$from, [string]$target) {
  if (Test-Path -LiteralPath $target) {
    if ((Get-FileHash -LiteralPath $target).Hash -eq (Get-FileHash -LiteralPath $from).Hash) { return $false }
    $sup = Join-Path $logs 'superseded'
    New-Item -ItemType Directory -Force -Path $sup | Out-Null
    Move-Item -LiteralPath $target -Destination (Join-Path $sup ("{0}.{1}.log" -f [IO.Path]::GetFileNameWithoutExtension($target), (Get-Item -LiteralPath $target).LastWriteTime.ToString('yyyyMMdd-HHmmss')))
  }
  Copy-Item -LiteralPath $from -Destination $target
  return $true
}
$pins = 0
foreach ($m in $machines) {
  $mlogs = Join-Path $m.FullName 'logs'
  $runs = @(Get-ChildItem -LiteralPath $mlogs -Filter 'pinrun_*.log' -ErrorAction SilentlyContinue |
            Where-Object { (Get-Content -LiteralPath $_.FullName -Tail 3) -match 'pin run complete' })
  if (-not $runs.Count) { continue }
  foreach ($log in Get-ChildItem -LiteralPath $mlogs -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(pin|pingroup)_(.+)_(LINEAR|LOGISTIC)\.log$' }) {
    if (-not ((Get-Content -LiteralPath $log.FullName -Tail 2) -match 'pin status: done')) { continue }
    $null = $log.Name -match '^(pin|pingroup)_(.+)_(LINEAR|LOGISTIC)\.log$'
    $kind = $Matches[1]; $a = $Matches[2]; $f = $Matches[3]
    if (-not (Copy-LogSuperseding $log.FullName (Join-Path $logs $log.Name))) { continue }
    if ($kind -eq 'pin') {
      $from = Join-Path $m.FullName "data\NewPharmacies\$a\lambda_sweep\$f"
      if (Test-Path -LiteralPath $from) {
        & robocopy $from (Join-Path $LocalDataProjDir "NewPharmacies\$a\lambda_sweep\$f") /E /XC /XN /XO /R:3 /W:10 /NP /NJH /NJS /NFL /NDL | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy of $from failed ($LASTEXITCODE)" }
      }
    }
    Write-Host "collected $($log.Name) from $($m.Name)"
    $pins++
  }
  foreach ($r in $runs) { $null = Copy-LogSuperseding $r.FullName (Join-Path $logs $r.Name) }
}
Write-Host "$pins pin log(s) collected"
