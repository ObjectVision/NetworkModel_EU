# setup_worker.ps1 [-Dest <transfer folder>] [-WorkDir C:\LocalData\networkmodel_eu_sweeps]
#                  [-SmokeTest] [-SmokeArea Luxembourg]
# Prepares a machine to run lambda sweeps for run_sweep_jobs.ps1 (transfer folder: common.ps1):
#   1. adds the Julia version of the pinned environment through juliaup when the default
#      julia is another version (juliaup itself must be there: winget install Julialang.Juliaup);
#   2. copies the code snapshot to the work folder and installs the pinned packages;
#   3. writes the machine's cores, memory, free disk and package versions to
#      machines\<machine>.txt in the transfer folder;
#   4. with -SmokeTest: sweeps -SmokeArea with both travel-cost functions (minutes for
#      Luxembourg) and compares the scenario summaries with reference\<commit>\ in the
#      transfer folder. The first machine that runs the smoke test of a commit writes that
#      reference, so run it first on the machine that built the inputs. When the transfer
#      folder holds pin\cross_pin_tasks.tsv, it also runs pin_cross.jl for -SmokeArea with both
#      functions (without arrows) and compares the new rows and the pin summary likewise.
param(
  [string]$Dest = '',
  [string]$WorkDir = 'C:\LocalData\networkmodel_eu_sweeps',
  [switch]$SmokeTest,
  [string]$SmokeArea = 'Luxembourg',
  [string]$Machine = $env:COMPUTERNAME
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
$Dest = Resolve-TransferDir $Dest
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

# 1. the pinned Julia
$want = Get-PinnedJuliaVersion (Join-Path $Dest 'code')
$ErrorActionPreference = 'Continue'
$default = ((& julia --version 2>$null) -join ' ').Trim()
if ($default -notmatch [regex]::Escape("version $want")) {
  if (-not (Get-Command juliaup -ErrorAction SilentlyContinue)) {
    throw "Julia $want is needed and juliaup is not installed. Install it with: winget install --id Julialang.Juliaup -e"
  }
  & juliaup add $want
}
$ErrorActionPreference = 'Stop'

# 2. code and packages
$code = Sync-SweepCode -Dest $Dest -WorkDir $WorkDir
$commit = (Get-Content -LiteralPath (Join-Path $code 'COMMIT.txt') -Raw).Trim()
$prefix = @(Get-JuliaPrefix $want)
$ErrorActionPreference = 'Continue'
$out = @(& julia @prefix --startup-file=no "--project=$code\julia_env" (Join-Path $code 'remote\instantiate.jl') 2>&1 | ForEach-Object { "$_" })
$ErrorActionPreference = 'Stop'
$versions = ($out | Where-Object { $_ -like 'Julia *' } | Select-Object -Last 1)
if (-not $versions) { throw "the pinned packages did not load:`n$($out -join "`n")" }

# 3. inventory
$cap = Get-MachineCapacity
$cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
$drive = (Split-Path -Qualifier (Resolve-Path $WorkDir).Path).TrimEnd(':')
$freeGB = [math]::Round((Get-PSDrive $drive).Free / 1GB)
$lines = @(
  "machine:   $Machine",
  "checked:   $(Get-Date -Format 'yyyy-MM-dd HH:mm')",
  "cpu:       $cpu, $($cap.Cores) cores, $($cap.Logical) logical processors",
  "memory:    $($cap.RamGB) GB",
  "work dir:  $WorkDir, $freeGB GB free on ${drive}:",
  "julia:     default '$default'; sweeps run Julia $want$(if ($prefix.Count) { " through juliaup (+$want)" } else { '' })",
  "packages:  $versions",
  "code:      $commit"
)

# 4. smoke test
# The part of a pin log that must match between machines: the new rows and the pin summary
# (the walk lines before it carry solve times).
function Get-PinBlock([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return @() }
  $t = @(Get-Content -LiteralPath $Path -Encoding UTF8)
  $i = ($t | Select-String -Pattern '^Combined sweep' | Select-Object -Last 1).LineNumber
  if (-not $i) { return @() }
  return @($t[($i - 1)..($t.Count - 1)])
}
function Get-SummaryBlock([string]$Path) {
  $t = @(Get-Content -LiteralPath $Path -Encoding UTF8)
  $i = ($t | Select-String -Pattern 'scenario summary' | Select-Object -Last 1).LineNumber
  if (-not $i) { return @() }
  $block = @()
  foreach ($l in $t[($i - 1)..($t.Count - 1)]) { if ($l -match '^\s*S1 arrows') { break }; $block += $l }
  return $block
}
if ($SmokeTest) {
  $src = Join-Path $Dest "inputs\$SmokeArea"
  if (-not (Test-AreaInputs $src)) { throw "the inputs of $SmokeArea are not (yet) complete in $src" }
  $smoke = Join-Path $WorkDir 'smoke'
  if (Test-Path -LiteralPath $smoke) { Remove-Item -LiteralPath $smoke -Recurse -Force }
  New-Item -ItemType Directory -Force -Path (Join-Path $smoke 'scratch') | Out-Null
  foreach ($r in Import-Csv -LiteralPath (Join-Path $src 'manifest.csv')) {
    $to = Join-Path $smoke "data\$($r.file)"
    New-Item -ItemType Directory -Force -Path (Split-Path $to) | Out-Null
    Copy-Item -LiteralPath (Join-Path $src $r.file) -Destination $to
  }
  Copy-Item -Path (Join-Path $code '*.jl') -Destination $smoke
  $refDir = Join-Path $Dest "reference\$commit"
  $makeRef = -not (Test-Path -LiteralPath (Join-Path $refDir 'MACHINE.txt'))
  foreach ($f in 'LINEAR', 'LOGISTIC') {
    $log = Join-Path $smoke "sweep_${SmokeArea}_$f.log"
    $env:ROUNDING = 'multistart'; $env:MAX_PARALLEL = '2'; $env:COUNTRIES = $SmokeArea; $env:TRAVEL_FUNC = $f
    $env:NM_LOCALDATA_PROJ_DIR = Join-Path $smoke 'data'
    foreach ($v in 'SWEEP_STOP_AFTER_REFINE', 'SWEEP_TAIL_ONLY', 'SWEEP_WMIN', 'SWEEP_WMAX', 'LP_TIME_LIMIT') { Remove-Item "Env:$v" -ErrorAction SilentlyContinue }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Push-Location $smoke
    & $env:ComSpec /c "julia $($prefix -join ' ') --startup-file=no --threads=2 `"--project=$code\julia_env`" lambda_sweep_simplex.jl > `"$log`" 2>&1"
    Pop-Location
    $secs = [int]$sw.Elapsed.TotalSeconds
    if (-not (Test-SweepLogComplete $log)) { $lines += "smoke:     $SmokeArea $f FAILED after $secs s (no scenario summary; log $log)"; continue }
    $mine = Get-SummaryBlock $log
    if ($makeRef) {
      New-Item -ItemType Directory -Force -Path $refDir | Out-Null
      Copy-Item -LiteralPath $log -Destination $refDir -Force
      $lines += "smoke:     $SmokeArea $f finished in $secs s; written as the reference of commit $commit"
    } else {
      $ref = Get-SummaryBlock (Join-Path $refDir "sweep_${SmokeArea}_$f.log")
      $refMachine = (Get-Content -LiteralPath (Join-Path $refDir 'MACHINE.txt') -Raw).Trim()
      $diff = @(Compare-Object -ReferenceObject $ref -DifferenceObject $mine -SyncWindow 0)
      if ($diff.Count -eq 0) {
        $lines += "smoke:     $SmokeArea $f finished in $secs s; scenario summary identical to that of $refMachine"
      } else {
        $lines += "smoke:     $SmokeArea $f finished in $secs s; scenario summary DIFFERS from that of $refMachine in $($diff.Count / 2) line(s), e.g. '$(($diff | Select-Object -First 1).InputObject.Trim())'"
      }
    }
    # the pin job (pin_cross.jl) on the same area, when the transfer folder has its task file
    $tasks = Join-Path $Dest 'pin\cross_pin_tasks.tsv'
    if (-not (Test-Path -LiteralPath $tasks)) { continue }
    Copy-Item -LiteralPath $tasks -Destination (Join-Path $smoke 'cross_pin_tasks.tsv') -Force
    New-Item -ItemType Directory -Force -Path (Join-Path $smoke 'out') | Out-Null
    $env:COUNTRIES = ''; $env:PIN_AREA = $SmokeArea; $env:PIN_TASKS = Join-Path $smoke 'cross_pin_tasks.tsv'
    $env:PIN_OUT_DIR = Join-Path $smoke 'out'; $env:PIN_WRITE_ARROWS = '0'
    $runLog = Join-Path $smoke "pinrun_${SmokeArea}_$f.log"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Push-Location $smoke
    & $env:ComSpec /c "julia $($prefix -join ' ') --startup-file=no --threads=1 `"--project=$code\julia_env`" pin_cross.jl > `"$runLog`" 2>&1"
    Pop-Location
    $secs = [int]$sw.Elapsed.TotalSeconds
    foreach ($v in 'PIN_AREA', 'PIN_TASKS', 'PIN_OUT_DIR', 'PIN_WRITE_ARROWS') { Remove-Item "Env:$v" -ErrorAction SilentlyContinue }
    $pinLog = Join-Path $smoke "out\pin_${SmokeArea}_$f.log"
    if (-not ((Get-Content -LiteralPath $runLog -Tail 3 -ErrorAction SilentlyContinue) -match 'pin run complete')) {
      $lines += "smoke:     pin $SmokeArea $f FAILED after $secs s (log $runLog)"; continue
    }
    $mine = Get-PinBlock $pinLog
    if ($makeRef) {
      Copy-Item -LiteralPath $pinLog -Destination $refDir -Force
      $lines += "smoke:     pin $SmokeArea $f finished in $secs s; written as the reference of commit $commit"
    } else {
      $ref = Get-PinBlock (Join-Path $refDir "pin_${SmokeArea}_$f.log")
      if (-not $ref.Count) { $lines += "smoke:     pin $SmokeArea $f finished in $secs s; the reference has no pin log to compare with"; continue }
      $diff = @(Compare-Object -ReferenceObject $ref -DifferenceObject $mine -SyncWindow 0)
      if ($diff.Count -eq 0) {
        $lines += "smoke:     pin $SmokeArea $f finished in $secs s; new rows and pin summary identical to those of $refMachine"
      } else {
        $lines += "smoke:     pin $SmokeArea $f finished in $secs s; new rows or pin summary DIFFER from those of $refMachine in $($diff.Count / 2) line(s), e.g. '$(($diff | Select-Object -First 1).InputObject.Trim())'"
      }
    }
  }
  if ($makeRef) { Set-Content -LiteralPath (Join-Path $refDir 'MACHINE.txt') -Value $Machine -Encoding ASCII }
}

New-Item -ItemType Directory -Force -Path (Join-Path $Dest 'machines') | Out-Null
$lines | Set-Content -LiteralPath (Join-Path $Dest "machines\$Machine.txt") -Encoding UTF8
$lines | ForEach-Object { Write-Host $_ }
