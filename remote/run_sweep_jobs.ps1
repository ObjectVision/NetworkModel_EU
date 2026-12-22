# run_sweep_jobs.ps1 [-Dest <transfer folder>] [-WorkDir C:\LocalData\networkmodel_eu_sweeps]
#                    [-Slots n] [-MaxSlots n] [-GBPerSweep n] [-Threads 2] [-Machine <name>]
# Worker side of a lambda sweep spread over several machines (see common.ps1 for the
# transfer folder). Runs the rows of jobs.csv for this machine, longest first by 'order',
# up to -Slots sweeps at a time, and copies each finished sweep back to results\<machine>\.
#
# A sweep is single-threaded (lambda_sweep_simplex.jl solves one LP after the other with a
# warm start), but parallel sweeps slow each other down (measurement in common.ps1). Without
# -Slots the runner therefore runs min(MaxSlots, cores - 2, (memory - 8 GB) / GBPerSweep)
# sweeps at once, with the defaults of MaxSlots and GBPerSweep in common.ps1; slots.csv in the
# transfer folder overrides it while the runner is going.
#
# jobs.csv and slots.csv are read again every poll, so the machine that builds the inputs can
# move a job to another machine while the runners go. A job whose log is finished in any
# results\<machine>\logs\ is skipped, and so is a job that another runner reports as running
# in its status\<machine>.running (rewritten every poll; older than RunningStaleMinutes means
# that runner is gone). A job whose inputs are not (yet) complete waits: the runner can start
# before the inputs arrive, and OneDrive may still be syncing them. A runner with nothing to
# do keeps polling, so a reserve machine can take over lines later. It stops once a file STOP
# or STOP_<machine> exists in the transfer folder: it then starts no new sweep and exits when
# its running sweeps have finished.
# Restarting the runner is safe: it adopts sweeps of an earlier runner that are still going.
# The runner and its sweeps run at below-normal priority, so the machine stays usable.
param(
  [string]$Dest = '',
  [string]$WorkDir = 'C:\LocalData\networkmodel_eu_sweeps',
  [int]$Slots = 0,
  [int]$MaxSlots = 0,
  [double]$GBPerSweep = 0,
  [int]$Threads = 2,
  [int]$PollSeconds = 60,
  [int]$RunningCopyMinutes = 10,
  [int]$RunningStaleMinutes = 20,
  [string]$Machine = $env:COMPUTERNAME
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
$Dest = Resolve-TransferDir $Dest
(Get-Process -Id $PID).PriorityClass = 'BelowNormal'   # inherited by the sweeps

foreach ($d in 'logs', 'jobs', 'data') { New-Item -ItemType Directory -Force -Path (Join-Path $WorkDir $d) | Out-Null }
$res = Join-Path $Dest "results\$Machine"
foreach ($d in 'logs', 'running', 'failed', 'data', 'scratch') { New-Item -ItemType Directory -Force -Path (Join-Path $res $d) | Out-Null }

$code = Sync-SweepCode -Dest $Dest -WorkDir $WorkDir
$commit = (Get-Content -LiteralPath (Join-Path $code 'COMMIT.txt') -Raw).Trim()
$jlPrefix = @(Get-JuliaPrefix (Get-PinnedJuliaVersion $code))
$cap = Get-MachineCapacity
if ($MaxSlots -le 0) { $MaxSlots = $SweepMaxSlots }
if ($GBPerSweep -le 0) { $GBPerSweep = $SweepGBPerSweep }
if ($Slots -le 0) { $Slots = Get-DefaultSlots $cap $MaxSlots $GBPerSweep }
$dataDir = Join-Path $WorkDir 'data'
$logDir  = Join-Path $WorkDir 'logs'

function Test-DoneAnywhere([string]$area, [string]$func) {
  foreach ($m in Get-ChildItem -LiteralPath (Join-Path $Dest 'results') -Directory -ErrorAction SilentlyContinue) {
    if (Test-SweepLogComplete (Join-Path $m.FullName "logs\sweep_${area}_$func.log")) { return $true }
  }
  return $false
}

# True when another runner reported this sweep as running within RunningStaleMinutes.
function Test-RunningElsewhere([string]$area, [string]$func) {
  foreach ($hb in Get-ChildItem -LiteralPath (Join-Path $Dest 'status') -Filter '*.running' -ErrorAction SilentlyContinue) {
    if ($hb.BaseName -eq $Machine) { continue }
    if (((Get-Date) - $hb.LastWriteTime).TotalMinutes -gt $RunningStaleMinutes) { continue }
    if (@(Get-Content -LiteralPath $hb.FullName -ErrorAction SilentlyContinue) -contains "$area|$func") { return $true }
  }
  return $false
}

function Write-RunningList {
  $dir = Join-Path $Dest 'status'
  $hb = Join-Path $dir "$Machine.running"
  $keys = @($running.Keys)
  Invoke-SharedWrite 'heartbeat' {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Set-Content -LiteralPath $hb -Value $keys -Encoding ASCII
    # Set-Content leaves the time of a file that was and stays empty unchanged, so an idle
    # runner would look gone; set the time so that the file shows every poll.
    (Get-Item -LiteralPath $hb).LastWriteTime = Get-Date
  } | Out-Null
}

# Copy an area's inputs from the transfer folder into the local data folder, once they are
# complete there. Returns $false while they are missing or still syncing.
# An area is copied again when its manifest changes (pack_sweep_bundle.ps1 run anew for it).
$staged = @{}
function Copy-AreaInputs([string]$area) {
  $src = Join-Path $Dest "inputs\$area"
  $man = Join-Path $src 'manifest.csv'
  if (-not (Test-Path -LiteralPath $man)) { return $false }
  $manHash = (Get-FileHash -LiteralPath $man -Algorithm SHA256).Hash
  if ($staged[$area] -eq $manHash) { return $true }
  if (-not (Test-AreaInputs $src)) { return $false }
  foreach ($r in Import-Csv -LiteralPath (Join-Path $src 'manifest.csv')) {
    $to = Join-Path $dataDir $r.file
    New-Item -ItemType Directory -Force -Path (Split-Path $to) | Out-Null
    $same = (Test-Path -LiteralPath $to) -and ((Get-FileHash -LiteralPath $to -Algorithm SHA256).Hash -eq $r.sha256)
    if (-not $same) { Copy-Item -LiteralPath (Join-Path $src $r.file) -Destination $to -Force }
  }
  $staged[$area] = $manHash
  return $true
}

$running = @{}   # "area|func" -> job record
$idleNoted = $false
$failed  = @{}   # jobs that ended without a summary in this runner's lifetime: not retried
$waitNoted = @{}

function Start-SweepJob([string]$area, [string]$func) {
  $jobDir = Join-Path $WorkDir "jobs\${area}_$func"
  if (Test-Path -LiteralPath $jobDir) { Remove-Item -LiteralPath $jobDir -Recurse -Force }
  New-Item -ItemType Directory -Force -Path (Join-Path $jobDir 'scratch') | Out-Null
  Copy-Item -Path (Join-Path $code '*.jl') -Destination $jobDir   # own copy: the sweep writes scratch\ next to its code
  $log = Join-Path $logDir "sweep_${area}_$func.log"
  foreach ($v in 'SWEEP_STOP_AFTER_REFINE', 'SWEEP_TAIL_ONLY', 'SWEEP_WMIN', 'SWEEP_WMAX', 'LP_TIME_LIMIT') {
    Remove-Item "Env:$v" -ErrorAction SilentlyContinue
  }
  $env:ROUNDING = 'multistart'; $env:MAX_PARALLEL = "$Threads"; $env:COUNTRIES = $area; $env:TRAVEL_FUNC = $func
  $env:NM_LOCALDATA_PROJ_DIR = $dataDir
  $cmd = "julia $($jlPrefix -join ' ') --startup-file=no --threads=$Threads `"--project=$code\julia_env`" lambda_sweep_simplex.jl > `"$log`" 2>&1"
  $p = Start-Process -FilePath $env:ComSpec -ArgumentList '/c', $cmd -WorkingDirectory $jobDir -WindowStyle Hidden -PassThru
  Write-SweepStatus $Dest $Machine ("START $area $func (pid $($p.Id), commit $commit)")
  return @{ Area = $area; Func = $func; Proc = $p; Pid = $p.Id; Log = $log; Start = Get-Date; Peak = 0; LastCopy = Get-Date }
}

# Sweeps of an earlier runner that still run: their cmd.exe command line names the log.
function Find-OrphanSweeps {
  $pat = [regex]::Escape($logDir) + '\\sweep_(.+)_(LINEAR|LOGISTIC|QUADRATIC|PIECEWISE)\.log'
  foreach ($c in Get-CimInstance Win32_Process -Filter "Name='cmd.exe'") {
    if ($c.CommandLine -and $c.CommandLine -match 'lambda_sweep_simplex\.jl' -and $c.CommandLine -match $pat) {
      $p = Get-Process -Id $c.ProcessId -ErrorAction SilentlyContinue
      if ($p) {
        $rec = @{ Area = $Matches[1]; Func = $Matches[2]; Proc = $p; Pid = [int]$c.ProcessId; Start = $p.StartTime; Peak = 0; LastCopy = Get-Date }
        $rec.Log = Join-Path $logDir "sweep_$($rec.Area)_$($rec.Func).log"
        $rec
      }
    }
  }
}

function Copy-Tree([string]$from, [string]$to) {
  if (-not (Test-Path -LiteralPath $from)) { return }
  & robocopy $from $to /E /R:3 /W:10 /NP /NJH /NJS /NFL /NDL | Out-Null
  if ($LASTEXITCODE -ge 8) { throw "robocopy $from -> $to failed ($LASTEXITCODE)" }
}

function Complete-SweepJob($j) {
  $a = $j.Area; $f = $j.Func
  $ok = Test-SweepLogComplete $j.Log
  $mins = [int]((Get-Date) - $j.Start).TotalMinutes
  $gb = [math]::Round($j.Peak / 1GB, 1)
  if ($ok) {
    Copy-Tree (Join-Path $dataDir "NewPharmacies\$a\lambda_sweep\$f") (Join-Path $res "data\NewPharmacies\$a\lambda_sweep\$f")
    Copy-Tree (Join-Path $dataDir "ExistingPharmacies\$a\lambda_sweep\$f") (Join-Path $res "data\ExistingPharmacies\$a\lambda_sweep\$f")
    $csv = Join-Path $WorkDir "jobs\${a}_$f\scratch\excluded_regions_$a.csv"
    if (Test-Path -LiteralPath $csv) { Copy-Item -LiteralPath $csv -Destination (Join-Path $res 'scratch') -Force }
    Copy-Item -LiteralPath $j.Log -Destination (Join-Path $res 'logs') -Force   # last: marks the sweep complete
    Write-SweepStatus $Dest $Machine ("DONE  $a $f in $mins min, peak $gb GB")
  } else {
    if (Test-Path -LiteralPath $j.Log) { Copy-Item -LiteralPath $j.Log -Destination (Join-Path $res 'failed') -Force }
    $failed["$a|$f"] = $true
    Write-SweepStatus $Dest $Machine ("FAIL  $a $f after $mins min (no scenario summary; log in results\$Machine\failed)")
  }
  Remove-Item -LiteralPath (Join-Path $res "running\sweep_${a}_$f.log") -ErrorAction SilentlyContinue
}

foreach ($o in @(Find-OrphanSweeps)) {
  $running["$($o.Area)|$($o.Func)"] = $o
  Write-SweepStatus $Dest $Machine ("ADOPT $($o.Area) $($o.Func) (pid $($o.Pid), still running from an earlier runner)")
}
Write-SweepStatus $Dest $Machine ("RUNNER start: $($cap.Cores) cores, $($cap.RamGB) GB, $Slots slots, commit $commit, work folder $WorkDir")

while ($true) {
  try {
    foreach ($k in @($running.Keys)) {
      $j = $running[$k]
      $pk = Get-TreePeakBytes $j.Pid
      if ($pk -gt $j.Peak) { $j.Peak = $pk }
      if ($j.Proc.HasExited) {
        Complete-SweepJob $j
        $running.Remove($k)
      } elseif (((Get-Date) - $j.LastCopy).TotalMinutes -ge $RunningCopyMinutes) {
        Copy-Item -LiteralPath $j.Log -Destination (Join-Path $res 'running') -Force -ErrorAction SilentlyContinue
        $j.LastCopy = Get-Date
      }
    }

    $slotsNow = $Slots
    $slotsCsv = Join-Path $Dest 'slots.csv'
    if (Test-Path -LiteralPath $slotsCsv) {
      $row = Import-Csv -LiteralPath $slotsCsv | Where-Object { $_.machine -eq $Machine } | Select-Object -First 1
      if ($row) { $slotsNow = [int]$row.slots }
    }
    $jobs = @()
    $jobsCsv = Join-Path $Dest 'jobs.csv'
    if (Test-Path -LiteralPath $jobsCsv) {
      $jobs = @(Import-Csv -LiteralPath $jobsCsv | Where-Object { $_.machine -eq $Machine } | Sort-Object { [int]$_.order })
    }
    $pending = @($jobs | Where-Object {
      $k = "$($_.area)|$($_.func.ToUpper())"
      -not $running.ContainsKey($k) -and -not $failed.ContainsKey($k) -and
      -not (Test-DoneAnywhere $_.area $_.func.ToUpper()) -and -not (Test-RunningElsewhere $_.area $_.func.ToUpper())
    })
    $stopping = (Test-Path -LiteralPath (Join-Path $Dest 'STOP')) -or (Test-Path -LiteralPath (Join-Path $Dest "STOP_$Machine"))
    foreach ($job in $pending) {
      if ($stopping -or $running.Count -ge $slotsNow) { break }
      $a = $job.area; $f = $job.func.ToUpper()
      if (-not (Copy-AreaInputs $a)) {
        if (-not $waitNoted.ContainsKey($a)) { Write-SweepStatus $Dest $Machine "WAIT  $a (inputs missing or still syncing)"; $waitNoted[$a] = $true }
        continue
      }
      $running["$a|$f"] = Start-SweepJob $a $f
      Start-Sleep -Seconds 5
    }
    Write-RunningList
    if ($stopping -and $running.Count -eq 0) {
      Write-SweepStatus $Dest $Machine ("RUNNER stopped by a STOP file" + $(if ($failed.Count) { ", $($failed.Count) sweep(s) failed" } else { '' }))
      break
    }
    $idle = $running.Count -eq 0 -and $pending.Count -eq 0
    if ($idle -and -not $idleNoted) {
      Write-SweepStatus $Dest $Machine ("IDLE  no sweeps to run for $Machine; polling jobs.csv until a STOP file appears" + $(if ($failed.Count) { " ($($failed.Count) failed)" } else { '' }))
    }
    $idleNoted = $idle
  } catch {
    Write-SweepStatus $Dest $Machine ("ERROR $($_.Exception.Message)")
  }
  Start-Sleep -Seconds $PollSeconds
}
