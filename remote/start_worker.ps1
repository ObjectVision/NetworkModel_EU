# start_worker.ps1 [-Dest <transfer folder>] [-WorkDir C:\LocalData\networkmodel_eu_sweeps]
#                  [-Slots n] [-Machine <name>]
# Sets up this machine as a sweep worker and starts the runner, for a user who does this
# without a Claude session: START_SWEEPS.cmd at the top of the transfer folder calls it.
#   1. offers to install juliaup with winget when the pinned Julia cannot be had otherwise;
#   2. asks how many sweeps may run at once, unless -Slots is given, and offers the last
#      answer on this machine as the default;
#   3. runs setup_worker.ps1 -SmokeTest, unless this machine already passed the smoke test for
#      the commit in the transfer folder, and stops when the result differs from the reference;
#   4. runs run_sweep_jobs.ps1 in this window.
# Without -Dest it uses the transfer folder this script lies in (<folder>\code\remote), so it
# works wherever OneDrive syncs a shared copy of the folder.
param(
  [string]$Dest = '',
  [string]$WorkDir = 'C:\LocalData\networkmodel_eu_sweeps',
  [int]$Slots = 0,
  [string]$Machine = $env:COMPUTERNAME
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
if (-not $Dest) {
  $here = Split-Path (Split-Path $PSScriptRoot)
  if (Test-Path -LiteralPath (Join-Path $here 'code\COMMIT.txt')) { $Dest = $here }
}
$Dest = Resolve-TransferDir $Dest
$commit = (Get-Content -LiteralPath (Join-Path $Dest 'code\COMMIT.txt') -Raw).Trim()
$cap = Get-MachineCapacity
$jobsFile = Join-Path $Dest 'jobs.csv'
$mine = @(if (Test-Path -LiteralPath $jobsFile) { Import-Csv -LiteralPath $jobsFile | Where-Object { $_.machine -eq $Machine } })
Write-Host "Transfer folder: $Dest"
Write-Host "This machine:    $Machine, $($cap.Cores) cores, $($cap.RamGB) GB memory"
Write-Host "jobs.csv gives this machine $($mine.Count) sweep(s)."
if ($mine.Count -eq 0) {
  Write-Host "The runner will wait until sweeps are assigned to $Machine. Tell the owner of the folder this machine name."
}
Write-Host ''

# 1. Julia, through juliaup
$want = Get-PinnedJuliaVersion (Join-Path $Dest 'code')
$ErrorActionPreference = 'Continue'
$have = ''
if (Get-Command julia -ErrorAction SilentlyContinue) { $have = ((& julia --version 2>$null) -join ' ').Trim() }
$ErrorActionPreference = 'Stop'
if ($have -notmatch [regex]::Escape("version $want") -and -not (Get-Command juliaup -ErrorAction SilentlyContinue)) {
  Write-Host "The sweeps need Julia $want, which is installed through juliaup, for this user only, without administrator rights."
  if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    Write-Host "winget is not available here. Install juliaup from https://julialang.org/install and start again."
    exit 1
  }
  $answer = Read-Host 'Install juliaup now with winget? (y/n)'
  if ($answer -notmatch '^[yYjJ]') {
    Write-Host 'Not installed. Install it with: winget install --id Julialang.Juliaup -e, and start again.'
    exit 1
  }
  & winget install --id Julialang.Juliaup -e
  $aliases = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'
  if (($env:Path -split ';') -notcontains $aliases) { $env:Path = "$env:Path;$aliases" }
  if (-not (Get-Command juliaup -ErrorAction SilentlyContinue)) {
    Write-Host 'juliaup is not found yet. Close this window and start again.'
    exit 1
  }
}

# 2. how many sweeps at once
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$slotsFile = Join-Path $WorkDir 'start_worker_slots.txt'
$suggest = Get-DefaultSlots $cap
if (Test-Path -LiteralPath $slotsFile) { $suggest = [int](Get-Content -LiteralPath $slotsFile -Raw).Trim() }
if ($Slots -le 0) {
  Write-Host "Each sweep keeps one core busy and uses 1 to 4 GB of memory, at below-normal priority."
  $answer = Read-Host "How many sweeps may run at once on this machine? Press Enter for $suggest"
  $Slots = if ($answer -match '^\s*(\d+)\s*$' -and [int]$Matches[1] -gt 0) { [int]$Matches[1] } else { $suggest }
}
Set-Content -LiteralPath $slotsFile -Value $Slots -Encoding ASCII

# 3. smoke test, once per commit
$inventory = Join-Path $Dest "machines\$Machine.txt"
$passed = $false
if (Test-Path -LiteralPath $inventory) {
  $inv = @(Get-Content -LiteralPath $inventory -Encoding UTF8)
  $sameCode = @($inv | Where-Object { $_ -match '^code:' -and $_.Contains($commit) }).Count -gt 0
  $ok = @($inv | Where-Object { $_ -match '^smoke:.*(identical to that of|written as the reference)' }).Count
  $passed = $sameCode -and $ok -ge 2
}
if ($passed) {
  Write-Host "The smoke test of this commit already passed on $Machine; it is not run again."
} else {
  Write-Host 'Setting up Julia and running the smoke test, which sweeps Luxembourg twice. This takes a few minutes, longer the first time.'
  & (Join-Path $PSScriptRoot 'setup_worker.ps1') -Dest $Dest -WorkDir $WorkDir -SmokeTest -Machine $Machine
  $bad = @(Get-Content -LiteralPath $inventory -Encoding UTF8 | Where-Object { $_ -match '^smoke:.*(DIFFERS|FAILED)' })
  if ($bad.Count) {
    Write-Host ''
    Write-Host 'The smoke test did not give the same result as the reference machine, so no sweeps are started.'
    Write-Host "The owner of the folder sees the details in machines\$Machine.txt."
    exit 1
  }
}

# 4. the runner
Write-Host ''
Write-Host "Starting the runner with at most $Slots sweep(s) at once. Leave this window open."
Write-Host 'Closing it stops new sweeps from starting; sweeps that are running go on, and starting'
Write-Host 'START_SWEEPS.cmd again picks them up.'
& (Join-Path $PSScriptRoot 'run_sweep_jobs.ps1') -Dest $Dest -WorkDir $WorkDir -Slots $Slots -Machine $Machine
