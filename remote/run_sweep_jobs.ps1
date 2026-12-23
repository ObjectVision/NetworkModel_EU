# run_sweep_jobs.ps1 [-Dest <transfer folder>] [-WorkDir C:\LocalData\networkmodel_eu_sweeps]
#                    [-Slots n] [-MaxSlots n] [-GBPerSweep n] [-MaxGB n] [-Threads 2] [-Machine <name>]
# Worker side of a lambda sweep spread over several machines (see common.ps1 for the
# transfer folder). Runs the rows of jobs.csv for this machine, longest first by 'order',
# up to -Slots sweeps at a time, and copies each finished sweep back to results\<machine>\.
#
# A sweep is single-threaded (lambda_sweep_simplex.jl solves one LP after the other with a
# warm start), but parallel sweeps slow each other down (measurement in common.ps1). Without
# -Slots the runner therefore runs min(MaxSlots, cores - 2, (memory - 8 GB) / GBPerSweep)
# sweeps at once, with the defaults of MaxSlots and GBPerSweep in common.ps1; slots.csv in the
# transfer folder (machine,slots[,gb]) overrides it while the runner is going. The jobs running
# together stay within -MaxGB (default: the machine's memory minus SweepGBSystem), or within the
# gb of the machine's row in slots.csv when it has one.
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
#
# Pin jobs are listed in pin\jobs.csv (same columns as jobs.csv, kind defaults to pin there):
# a runner from before the pin jobs reads only jobs.csv and would take a pin row there for a
# sweep of that area. The rows of both files may carry three more columns; an empty or missing
# value means the default:
#   kind     sweep (default in jobs.csv): lambda_sweep_simplex.jl for one area;
#            pin: pin_cross.jl for one area (the crossing of the diagonal with its frontier);
#            pingroup: pin_cross.jl for a country that the deck shows as the sum of its NUTS-1
#            regions; 'area' is then the country, and its regions come from
#            pin\cross_pin_tasks.tsv in the transfer folder (pack_sweep_bundle.ps1 puts it there).
#   gb       memory set aside for the job; a job starts only while the jobs running, with it,
#            stay within the memory limit above (default: GBPerSweep).
#   threads  Julia threads of the job (default: -Threads, for a pingroup one per region).
#   time_limit  LP time limit in seconds of a pin job (default: pin_cross.jl's, 4 h); a solve
#            that times out ends the area, and one LP of the direct Poland sweep took 4.5 h.
# A pin job writes pinrun_<area>_<func>.log (pinrun_group_<country>_<func>.log), complete when
# it ends in 'pin run complete', and the pin_*.log / pingroup_*.log files of its areas.
param(
  [string]$Dest = '',
  [string]$WorkDir = 'C:\LocalData\networkmodel_eu_sweeps',
  [int]$Slots = 0,
  [int]$MaxSlots = 0,
  [double]$GBPerSweep = 0,
  [double]$MaxGB = 0,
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

# A row of jobs.csv as the runner uses it: kind, key (in the heartbeat), log name, the areas
# whose inputs it needs, memory and threads.
$pinTasks = Join-Path $Dest 'pin\cross_pin_tasks.tsv'
function Get-PinGroupMembers([string]$group, [string]$func) {
  if (-not (Test-Path -LiteralPath $pinTasks)) { return @() }
  foreach ($ln in Get-Content -LiteralPath $pinTasks) {
    $f = $ln -split "`t"
    if ($f.Count -ge 8 -and $f[0] -eq 'group' -and $f[1] -eq $group -and $f[2] -eq $func) { return @($f[7] -split ' ' | Where-Object { $_ }) }
  }
  return @()
}
# The rows of jobs.csv and pin\jobs.csv (a row of the latter without kind is a pin job).
function Get-JobRows {
  $rows = @()
  $jobsCsv = Join-Path $Dest 'jobs.csv'
  if (Test-Path -LiteralPath $jobsCsv) { $rows += @(Import-Csv -LiteralPath $jobsCsv) }
  $pinCsv = Join-Path $Dest 'pin\jobs.csv'
  if (Test-Path -LiteralPath $pinCsv) {
    foreach ($r in Import-Csv -LiteralPath $pinCsv) {
      if (-not ($r.PSObject.Properties['kind'] -and $r.kind)) { $r | Add-Member -NotePropertyName kind -NotePropertyValue 'pin' -Force }
      $rows += $r
    }
  }
  return $rows
}
function Get-JobSpec($row) {
  $kind = if ($row.PSObject.Properties['kind'] -and $row.kind) { $row.kind.ToLower() } else { 'sweep' }
  $func = $row.func.ToUpper(); $area = $row.area
  $spec = @{ Kind = $kind; Area = $area; Func = $func; Members = @($area) }
  switch ($kind) {
    'sweep'    { $spec.Key = "$area|$func";           $spec.LogName = "sweep_${area}_$func.log" }
    'pin'      { $spec.Key = "pin:$area|$func";       $spec.LogName = "pinrun_${area}_$func.log" }
    'pingroup' { $spec.Key = "pingroup:$area|$func";  $spec.LogName = "pinrun_group_${area}_$func.log"
                 $spec.Members = @(Get-PinGroupMembers $area $func) }
    default    { throw "jobs.csv: unknown kind '$kind' for $area $func" }
  }
  $spec.Gb = if ($row.PSObject.Properties['gb'] -and $row.gb) { [double]$row.gb } else { $GBPerSweep }
  $spec.Threads = if ($row.PSObject.Properties['threads'] -and $row.threads) { [int]$row.threads }
                  elseif ($kind -eq 'pingroup') { [math]::Max(1, $spec.Members.Count) } else { $Threads }
  $spec.TimeLimit = if ($row.PSObject.Properties['time_limit'] -and $row.time_limit) { [int]$row.time_limit } else { 0 }
  return $spec
}

function Test-PinLogComplete([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return $false }
  $t = Get-Content -LiteralPath $Path -Tail 3 -ErrorAction SilentlyContinue
  return [bool]($t -match 'pin run complete')
}
function Test-JobLogComplete($spec, [string]$Path) {
  if ($spec.Kind -eq 'sweep') { return Test-SweepLogComplete $Path }
  return Test-PinLogComplete $Path
}

function Test-DoneAnywhere($spec) {
  foreach ($m in Get-ChildItem -LiteralPath (Join-Path $Dest 'results') -Directory -ErrorAction SilentlyContinue) {
    if (Test-JobLogComplete $spec (Join-Path $m.FullName "logs\$($spec.LogName)")) { return $true }
  }
  return $false
}

# True when another runner reported this job as running within RunningStaleMinutes.
function Test-RunningElsewhere([string]$key) {
  foreach ($hb in Get-ChildItem -LiteralPath (Join-Path $Dest 'status') -Filter '*.running' -ErrorAction SilentlyContinue) {
    if ($hb.BaseName -eq $Machine) { continue }
    if (((Get-Date) - $hb.LastWriteTime).TotalMinutes -gt $RunningStaleMinutes) { continue }
    if (@(Get-Content -LiteralPath $hb.FullName -ErrorAction SilentlyContinue) -contains $key) { return $true }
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

function Get-JobDir($spec) {
  $tag = if ($spec.Kind -eq 'sweep') { '' } else { "$($spec.Kind)_" }
  return (Join-Path $WorkDir "jobs\$tag$($spec.Area)_$($spec.Func)")
}

function Start-RunnerJob($spec) {
  $area = $spec.Area; $func = $spec.Func
  $jobDir = Get-JobDir $spec
  if (Test-Path -LiteralPath $jobDir) { Remove-Item -LiteralPath $jobDir -Recurse -Force }
  New-Item -ItemType Directory -Force -Path (Join-Path $jobDir 'scratch') | Out-Null
  Copy-Item -Path (Join-Path $code '*.jl') -Destination $jobDir   # own copy: the sweep writes scratch\ next to its code
  $log = Join-Path $logDir $spec.LogName
  foreach ($v in 'SWEEP_STOP_AFTER_REFINE', 'SWEEP_TAIL_ONLY', 'SWEEP_WMIN', 'SWEEP_WMAX', 'LP_TIME_LIMIT',
                 'PIN_AREA', 'PIN_GROUP', 'PIN_TASKS', 'PIN_OUT_DIR', 'PIN_W_RATIO', 'PIN_MAX_SOLVES') {
    Remove-Item "Env:$v" -ErrorAction SilentlyContinue
  }
  $env:ROUNDING = 'multistart'; $env:MAX_PARALLEL = "$($spec.Threads)"; $env:COUNTRIES = $area; $env:TRAVEL_FUNC = $func
  $env:NM_LOCALDATA_PROJ_DIR = $dataDir
  $script = 'lambda_sweep_simplex.jl'
  if ($spec.Kind -ne 'sweep') {
    $script = 'pin_cross.jl'
    Copy-Item -LiteralPath $pinTasks -Destination (Join-Path $jobDir 'cross_pin_tasks.tsv')
    New-Item -ItemType Directory -Force -Path (Join-Path $jobDir 'out') | Out-Null
    $env:COUNTRIES = ''
    if ($spec.Kind -eq 'pin') { $env:PIN_AREA = $area } else { $env:PIN_GROUP = $area }
    $env:PIN_TASKS = Join-Path $jobDir 'cross_pin_tasks.tsv'
    $env:PIN_OUT_DIR = Join-Path $jobDir 'out'
    if ($spec.TimeLimit -gt 0) { $env:LP_TIME_LIMIT = "$($spec.TimeLimit)" }
  }
  $cmd = "julia $($jlPrefix -join ' ') --startup-file=no --threads=$($spec.Threads) `"--project=$code\julia_env`" $script > `"$log`" 2>&1"
  $p = Start-Process -FilePath $env:ComSpec -ArgumentList '/c', $cmd -WorkingDirectory $jobDir -WindowStyle Hidden -PassThru
  $what = if ($spec.Kind -eq 'sweep') { '' } else { "$($spec.Kind) " }
  Write-SweepStatus $Dest $Machine ("START $what$area $func (pid $($p.Id), $($spec.Threads) threads, $($spec.Gb) GB set aside, commit $commit)")
  return @{ Spec = $spec; Area = $area; Func = $func; Proc = $p; Pid = $p.Id; Log = $log; Start = Get-Date; Peak = 0; LastCopy = Get-Date }
}

# Jobs of an earlier runner that still run: their cmd.exe command line names the log. The
# memory and threads of an adopted job are taken from jobs.csv when it still lists the job.
function Find-OrphanJobs {
  $esc = [regex]::Escape($logDir)
  $pats = @(
    @{ Kind = 'sweep';    Script = 'lambda_sweep_simplex\.jl'; Pat = $esc + '\\sweep_(.+)_(LINEAR|LOGISTIC|QUADRATIC|PIECEWISE)\.log' },
    @{ Kind = 'pingroup'; Script = 'pin_cross\.jl';            Pat = $esc + '\\pinrun_group_(.+)_(LINEAR|LOGISTIC)\.log' },
    @{ Kind = 'pin';      Script = 'pin_cross\.jl';            Pat = $esc + '\\pinrun_(?!group_)(.+)_(LINEAR|LOGISTIC)\.log' })
  $listed = @(Get-JobRows)
  foreach ($c in Get-CimInstance Win32_Process -Filter "Name='cmd.exe'") {
    if (-not $c.CommandLine) { continue }
    foreach ($k in $pats) {
      if ($c.CommandLine -match $k.Script -and $c.CommandLine -match $k.Pat) {
        $area = $Matches[1]; $func = $Matches[2]
        $p = Get-Process -Id $c.ProcessId -ErrorAction SilentlyContinue
        if (-not $p) { break }
        $row = $listed | Where-Object { $_.area -eq $area -and $_.func.ToUpper() -eq $func -and
                                        $(if ($_.PSObject.Properties['kind'] -and $_.kind) { $_.kind.ToLower() } else { 'sweep' }) -eq $k.Kind } | Select-Object -First 1
        if (-not $row) { $row = [pscustomobject]@{ area = $area; func = $func; kind = $k.Kind; gb = ''; threads = '' } }
        $spec = Get-JobSpec $row
        @{ Spec = $spec; Area = $area; Func = $func; Proc = $p; Pid = [int]$c.ProcessId; Start = $p.StartTime; Peak = 0; LastCopy = Get-Date
           Log = (Join-Path $logDir $spec.LogName) }
        break
      }
    }
  }
}

function Copy-Tree([string]$from, [string]$to) {
  if (-not (Test-Path -LiteralPath $from)) { return }
  & robocopy $from $to /E /R:3 /W:10 /NP /NJH /NJS /NFL /NDL | Out-Null
  if ($LASTEXITCODE -ge 8) { throw "robocopy $from -> $to failed ($LASTEXITCODE)" }
}

function Complete-PinJob($j) {
  $s = $j.Spec; $a = $j.Area; $f = $j.Func
  $ok = Test-PinLogComplete $j.Log
  $mins = [int]((Get-Date) - $j.Start).TotalMinutes
  $gb = [math]::Round($j.Peak / 1GB, 1)
  $name = Split-Path $j.Log -Leaf
  if ($ok) {
    foreach ($m in $s.Members) {
      Copy-Tree (Join-Path $dataDir "NewPharmacies\$m\lambda_sweep\$f") (Join-Path $res "data\NewPharmacies\$m\lambda_sweep\$f")
    }
    foreach ($o in Get-ChildItem -LiteralPath (Join-Path (Get-JobDir $s) 'out') -Filter '*.log' -ErrorAction SilentlyContinue) {
      Copy-Item -LiteralPath $o.FullName -Destination (Join-Path $res 'logs') -Force
    }
    Copy-Item -LiteralPath $j.Log -Destination (Join-Path $res 'logs') -Force   # last: marks the job complete
    Write-SweepStatus $Dest $Machine ("DONE  $($s.Kind) $a $f in $mins min, peak $gb GB")
  } else {
    if (Test-Path -LiteralPath $j.Log) { Copy-Item -LiteralPath $j.Log -Destination (Join-Path $res 'failed') -Force }
    foreach ($o in Get-ChildItem -LiteralPath (Join-Path (Get-JobDir $s) 'out') -Filter '*.log' -ErrorAction SilentlyContinue) {
      Copy-Item -LiteralPath $o.FullName -Destination (Join-Path $res 'failed') -Force
    }
    $failed[$s.Key] = $true
    Write-SweepStatus $Dest $Machine ("FAIL  $($s.Kind) $a $f after $mins min (no 'pin run complete'; logs in results\$Machine\failed)")
  }
  Remove-Item -LiteralPath (Join-Path $res "running\$name") -ErrorAction SilentlyContinue
}

function Complete-SweepJob($j) {
  if ($j.Spec -and $j.Spec.Kind -ne 'sweep') { Complete-PinJob $j; return }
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

foreach ($o in @(Find-OrphanJobs)) {
  $running[$o.Spec.Key] = $o
  Write-SweepStatus $Dest $Machine ("ADOPT $($o.Spec.Kind) $($o.Area) $($o.Func) (pid $($o.Pid), still running from an earlier runner)")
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
        if ($j.Spec -and $j.Spec.Kind -ne 'sweep') {   # the pin summaries so far, for following a long job
          foreach ($o in Get-ChildItem -LiteralPath (Join-Path (Get-JobDir $j.Spec) 'out') -Filter '*.log' -ErrorAction SilentlyContinue) {
            Copy-Item -LiteralPath $o.FullName -Destination (Join-Path $res 'running') -Force -ErrorAction SilentlyContinue
          }
        }
        $j.LastCopy = Get-Date
      }
    }

    $slotsNow = $Slots
    $slotsCsv = Join-Path $Dest 'slots.csv'
    $row = $null
    if (Test-Path -LiteralPath $slotsCsv) {
      $row = Import-Csv -LiteralPath $slotsCsv | Where-Object { $_.machine -eq $Machine } | Select-Object -First 1
      if ($row) { $slotsNow = [int]$row.slots }
    }
    $gbLimit = if ($MaxGB -gt 0) { [math]::Min($MaxGB, $cap.RamGB - $SweepGBSystem) } else { $cap.RamGB - $SweepGBSystem }
    if ($row -and $row.PSObject.Properties['gb'] -and $row.gb) { $gbLimit = [double]$row.gb }
    $jobs = @(Get-JobRows | Where-Object { $_.machine -eq $Machine } | Sort-Object { [int]$_.order } |
              ForEach-Object { Get-JobSpec $_ })
    $pending = @($jobs | Where-Object {
      -not $running.ContainsKey($_.Key) -and -not $failed.ContainsKey($_.Key) -and
      -not (Test-DoneAnywhere $_) -and -not (Test-RunningElsewhere $_.Key)
    })
    $stopping = (Test-Path -LiteralPath (Join-Path $Dest 'STOP')) -or (Test-Path -LiteralPath (Join-Path $Dest "STOP_$Machine"))
    $gbFree = $gbLimit
    foreach ($j in $running.Values) { $gbFree -= $(if ($j.Spec) { $j.Spec.Gb } else { $GBPerSweep }) }
    foreach ($job in $pending) {
      if ($stopping -or $running.Count -ge $slotsNow) { break }
      $a = $job.Area; $f = $job.Func
      if ($job.Gb -gt $gbFree) {
        # wait for memory, but let a smaller job further down start when it fits (one job too big
        # for the machine alone would otherwise block the list for ever: it starts on an idle machine)
        if ($running.Count -gt 0) { continue }
      }
      if ($job.Kind -eq 'pingroup' -and $job.Members.Count -eq 0) {
        if (-not $waitNoted.ContainsKey($job.Key)) { Write-SweepStatus $Dest $Machine "WAIT  $a (no group line for $f in pin\cross_pin_tasks.tsv)"; $waitNoted[$job.Key] = $true }
        continue
      }
      $missing = @($job.Members | Where-Object { -not (Copy-AreaInputs $_) })
      if ($missing.Count) {
        if (-not $waitNoted.ContainsKey($job.Key)) { Write-SweepStatus $Dest $Machine "WAIT  $a (inputs of $($missing -join ', ') missing or still syncing)"; $waitNoted[$job.Key] = $true }
        continue
      }
      if ($job.Kind -ne 'sweep' -and -not (Test-Path -LiteralPath $pinTasks)) {
        if (-not $waitNoted.ContainsKey($job.Key)) { Write-SweepStatus $Dest $Machine "WAIT  $a (no pin\cross_pin_tasks.tsv yet)"; $waitNoted[$job.Key] = $true }
        continue
      }
      $running[$job.Key] = Start-RunnerJob $job
      $gbFree -= $job.Gb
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
