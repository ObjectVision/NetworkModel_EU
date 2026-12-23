# Helpers shared by the scripts in this folder, which spread the Julia lambda sweeps over
# several machines. Dot-source it: . (Join-Path $PSScriptRoot 'common.ps1')
#
# The machines exchange files through one transfer folder that all of them sync, by
# default Transfer\NetworkModel_EU_sweeps in the business OneDrive. Layout:
#   code\                    snapshot of the sweep code at one commit, with COMMIT.txt
#   inputs\<area>\           the six OD arrow files of an area and manifest.csv (size, SHA-256)
#   reference\               logs of this machine for the smoke test of a worker
#   pin\cross_pin_tasks.tsv  input of the pin jobs (pin_cross.jl), from doc\cross_pin_tasks.py
#   pin\jobs.csv             machine,area,func,order[,kind,gb,threads,time_limit]: the pin jobs, kept apart
#                            from jobs.csv so that older runners do not see them
#   jobs.csv                 machine,area,func,order[,kind,gb,threads]: which machine runs which
#                            sweep (run_sweep_jobs.ps1 describes the optional columns)
#   slots.csv                optional machine,slots: overrides the number of parallel sweeps
#   machines\<machine>.txt   hardware and Julia found by setup_worker.ps1
#   status\<machine>.log     one line per started or finished sweep
#   results\<machine>\       logs\ (finished), running\ (copies while running), failed\,
#                            data\ (the arrow folders a sweep wrote), scratch\
# A finished log in results\<machine>\logs\ is written last, after the data, so its
# presence means the sweep and its data are complete.

function Resolve-TransferDir([string]$Dest) {
  if ($Dest) { return $Dest }
  if (-not $env:OneDriveCommercial) { throw "no -Dest given and no business OneDrive found (OneDriveCommercial is not set)" }
  return (Join-Path $env:OneDriveCommercial 'Transfer\NetworkModel_EU_sweeps')
}

# True when a sweep log ends in a completed sweep. A log can hold several runs, so only the
# block after the last 'Country:' line counts (as in run_resweep_batch.ps1).
function Test-SweepLogComplete([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return $false }
  $t = Get-Content -LiteralPath $Path -Raw -ErrorAction SilentlyContinue
  if (-not $t) { return $false }
  $i = $t.LastIndexOf('Country:')
  if ($i -lt 0) { return $false }
  return $t.Substring($i).Contains('scenario summary')
}

# The Julia version the pinned environment was resolved with, read from its Manifest.toml.
function Get-PinnedJuliaVersion([string]$CodeDir) {
  $m = Get-Content -LiteralPath (Join-Path $CodeDir 'julia_env\Manifest.toml') |
       Select-String -Pattern '^julia_version\s*=\s*"([^"]+)"'
  if (-not $m) { throw "julia_version not found in $CodeDir\julia_env\Manifest.toml" }
  return $m.Matches[0].Groups[1].Value
}

# The arguments that select the pinned Julia: none when the default julia already is that
# version, else the juliaup channel "+<version>" (setup_worker.ps1 adds that channel).
# Call it as @(Get-JuliaPrefix ...): PowerShell unrolls a one-element array into a string,
# and splatting a string passes its characters one by one.
function Get-JuliaPrefix([string]$Version) {
  $ErrorActionPreference = 'Continue'   # Windows PowerShell 5.1 turns native stderr into an error under Stop
  $v = (& julia --version 2>$null) -join ' '
  if ($v -match [regex]::Escape("version $Version")) { return @() }
  $v2 = (& julia "+$Version" --version 2>$null) -join ' '
  if ($v2 -match [regex]::Escape("version $Version")) { return @("+$Version") }
  throw "Julia $Version not found: the default julia reports '$v'. Run setup_worker.ps1, which adds it through juliaup."
}

# Rows of an input manifest: file (relative to the area folder), bytes, sha256.
function Test-AreaInputs([string]$AreaDir) {
  $man = Join-Path $AreaDir 'manifest.csv'
  if (-not (Test-Path -LiteralPath $man)) { return $false }
  foreach ($r in Import-Csv -LiteralPath $man) {
    $f = Join-Path $AreaDir $r.file
    if (-not (Test-Path -LiteralPath $f)) { return $false }
    if ((Get-Item -LiteralPath $f).Length -ne [int64]$r.bytes) { return $false }
    if ((Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash -ne $r.sha256) { return $false }
  }
  return $true
}

# A write to the transfer folder can meet a sharing violation while someone reads the file
# (Get-Content, an editor) or OneDrive syncs it. Such a write is tried this many times, this
# many milliseconds apart; after that the runner warns and goes on without it.
$SharedWriteTries  = 10
$SharedWriteWaitMs = 500

# Runs $Action until it succeeds or has failed $SharedWriteTries times, and returns whether it
# succeeded. It never throws, so a busy file can neither stop the runner nor leave a sweep
# that has started out of its bookkeeping.
function Invoke-SharedWrite([string]$What, [scriptblock]$Action) {
  $err = ''
  for ($i = 1; $i -le $SharedWriteTries; $i++) {
    try { & $Action; return $true }
    catch { $err = $_.Exception.Message; if ($i -lt $SharedWriteTries) { Start-Sleep -Milliseconds $SharedWriteWaitMs } }
  }
  Write-Warning "$What not written after $SharedWriteTries tries: $err"
  return $false
}

# Appends a line to status\<machine>.log and shows it. Never throws (Invoke-SharedWrite).
# The file is opened for appending with read and write sharing, so this write does not lock
# out a reader; Add-Content did.
function Write-SweepStatus([string]$Dest, [string]$Machine, [string]$Message) {
  $line = "{0} {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
  Write-Host $line
  $dir = Join-Path $Dest 'status'
  $path = Join-Path $dir "$Machine.log"
  Invoke-SharedWrite "status line '$Message'" {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $fs = New-Object System.IO.FileStream($path, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
    $sw = $null
    try {
      $sw = New-Object System.IO.StreamWriter($fs, (New-Object System.Text.UTF8Encoding $true))   # BOM only in a new file
      $sw.WriteLine($line)
    } finally {
      if ($sw) { $sw.Dispose() } else { $fs.Dispose() }
    }
  } | Out-Null
}

# Copy the code snapshot of the transfer folder to the work folder when its commit differs
# from the copy there, and install the pinned packages. Returns the local code folder.
function Sync-SweepCode([string]$Dest, [string]$WorkDir) {
  $ErrorActionPreference = 'Continue'   # Pkg reports on stderr
  $src = Join-Path $Dest 'code'
  $dst = Join-Path $WorkDir 'code'
  if (-not (Test-Path -LiteralPath (Join-Path $src 'COMMIT.txt'))) { throw "no code snapshot in $src yet (run pack_sweep_bundle.ps1 on the machine that builds the inputs)" }
  $want = (Get-Content -LiteralPath (Join-Path $src 'COMMIT.txt') -Raw).Trim()
  $have = ''
  if (Test-Path -LiteralPath (Join-Path $dst 'COMMIT.txt')) { $have = (Get-Content -LiteralPath (Join-Path $dst 'COMMIT.txt') -Raw).Trim() }
  if ($want -ne $have) {
    if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $dst | Out-Null
    Copy-Item -Path (Join-Path $src '*') -Destination $dst -Recurse -Force
    $prefix = @(Get-JuliaPrefix (Get-PinnedJuliaVersion $dst))   # @(): a one-element result would arrive as a string
    & julia @prefix --startup-file=no "--project=$dst\julia_env" (Join-Path $dst 'remote\instantiate.jl') 2>&1 |
      ForEach-Object { Write-Host "$_" }   # to the screen, not into the return value
    if ($LASTEXITCODE -ne 0) { throw "installing the pinned Julia packages failed (exit $LASTEXITCODE)" }
  }
  return $dst
}

# Physical cores and memory of this machine.
# How many sweeps a machine runs at once when nobody says otherwise (run_sweep_jobs.ps1,
# start_worker.ps1). A sweep uses one core, but sweeps at once slow each other down, probably
# through memory speed: on a 16-core desktop (20 Dec 2026) 4 sweeps at once gave 2.4 times the
# throughput of one sweep, and 12 at once only 2.65 times.
$SweepMaxSlots   = 4   # at most this many sweeps at once
$SweepGBPerSweep = 8   # memory set aside per sweep; the largest sweep measured so far peaked at 3.2 GB
$SweepGBSystem   = 8   # memory left for the system and other work
function Get-DefaultSlots($Cap, [double]$MaxSlots = $SweepMaxSlots, [double]$GBPerSweep = $SweepGBPerSweep) {
  $byMemory = [math]::Floor(($Cap.RamGB - $SweepGBSystem) / $GBPerSweep)
  return [int][math]::Max(1, [math]::Min($MaxSlots, [math]::Min($Cap.Cores - 2, $byMemory)))
}

function Get-MachineCapacity {
  $cores = (Get-CimInstance Win32_Processor | Measure-Object -Property NumberOfCores -Sum).Sum
  $logical = (Get-CimInstance Win32_Processor | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum
  $ramGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
  return [pscustomobject]@{ Cores = [int]$cores; Logical = [int]$logical; RamGB = [int]$ramGB }
}

# The highest peak working set over a process and its descendants, in bytes. A sweep runs as
# cmd -> julia launcher -> julia, so the sweep itself is a grandchild of the process started.
function Get-TreePeakBytes([int]$RootPid) {
  $all = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId)
  $ids = @($RootPid); $queue = @($RootPid)
  while ($queue.Count -gt 0) {
    $p = $queue[0]; $queue = @($queue | Select-Object -Skip 1)
    foreach ($c in $all | Where-Object { $_.ParentProcessId -eq $p }) { $ids += [int]$c.ProcessId; $queue += [int]$c.ProcessId }
  }
  $peak = 0
  foreach ($id in $ids) {
    $proc = Get-Process -Id $id -ErrorAction SilentlyContinue
    if ($proc -and $proc.PeakWorkingSet64 -gt $peak) { $peak = $proc.PeakWorkingSet64 }
  }
  return $peak
}
