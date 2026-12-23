# pack_sweep_bundle.ps1 [-Areas a,b,c] [-Dest <transfer folder>]
#                       [-LocalDataProjDir C:\LocalData\networkmodel_eu]
# Runs on the machine that builds the OD tables with GeoDMS. Puts what a worker needs for a
# lambda sweep into the transfer folder (layout in common.ps1):
#   - code\: the sweep code and the pinned Julia environment at the last commit that changed
#     them (git archive), with that commit in COMMIT.txt. A commit that changes only other
#     files, such as the GeoDMS configuration, leaves code\ as it is, so the workers need no
#     new reference and smoke test for it. Uncommitted changes to those files are refused, so
#     every machine runs a commit that can be named.
#   - inputs\<area>\: the existing and the new OD tables of each area in -Areas
#     (<area>_od, _i and _j.arrow under ExistingPharmacies and NewPharmacies), with their sizes
#     and SHA-256 in manifest.csv, so a worker can tell a complete file from one that is
#     still syncing. A file whose hash did not change is not copied again.
#   - pin\cross_pin_tasks.tsv: the input of pin_cross.jl (doc\cross_pin_tasks.py writes it in
#     the repo), copied on every run when it changed, for the runners' pin and pingroup jobs.
# Pack Luxembourg too: setup_worker.ps1 -SmokeTest sweeps it to compare machines.
# Without -Areas only the code is refreshed. Running workers pick up a new code snapshot
# only when they are restarted. START_SWEEPS.cmd and its README go to the top of the transfer
# folder, for a machine whose user starts the sweeps without a Claude session.
param(
  [string]$Areas = '',
  [string]$Dest = '',
  [string]$LocalDataProjDir = 'C:\LocalData\networkmodel_eu'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
$Dest = Resolve-TransferDir $Dest
$repo = Split-Path $PSScriptRoot -Parent
$codePaths = @('lambda_sweep_simplex.jl', 'lp_run.jl', 'settings.jl', 'pin_cross.jl', 'julia_env', 'remote')

Push-Location $repo
try {
  $ErrorActionPreference = 'Continue'
  & git diff --quiet HEAD -- @codePaths
  $dirty = $LASTEXITCODE -ne 0
  $untracked = @(& git ls-files --others --exclude-standard -- @codePaths)
  $commit = (& git log -1 --format=%H -- @codePaths).Trim()
  $subject = (& git log -1 --format=%s $commit).Trim()
  $ErrorActionPreference = 'Stop'
  if ($dirty -or $untracked.Count) { throw "the sweep code has uncommitted changes ($($codePaths -join ', ')): commit them first" }

  $codeDir = Join-Path $Dest 'code'
  $have = ''
  if (Test-Path -LiteralPath (Join-Path $codeDir 'COMMIT.txt')) { $have = (Get-Content -LiteralPath (Join-Path $codeDir 'COMMIT.txt') -Raw).Trim() }
  if ($have -ne $commit) {
    $zip = Join-Path ([IO.Path]::GetTempPath()) "nm_sweep_code_$commit.zip"
    & git archive --format=zip -o $zip $commit -- @codePaths
    if ($LASTEXITCODE -ne 0) { throw "git archive failed" }
    if (Test-Path -LiteralPath $codeDir) { Remove-Item -LiteralPath $codeDir -Recurse -Force }
    Expand-Archive -LiteralPath $zip -DestinationPath $codeDir
    Remove-Item -LiteralPath $zip
    Set-Content -LiteralPath (Join-Path $codeDir 'COMMIT.txt') -Value $commit -Encoding ASCII
    Write-Host "code: $commit ($subject)"
  } else {
    Write-Host "code: unchanged at $commit"
  }
  # the start script for a user without a Claude session, with CRLF line ends for cmd.exe
  foreach ($f in 'START_SWEEPS.cmd', 'README_START_SWEEPS.txt') {
    $t = (Get-Content -LiteralPath (Join-Path $codeDir "remote\$f") -Raw) -replace '\r?\n', "`r`n"
    [IO.File]::WriteAllText((Join-Path $Dest $f), $t, (New-Object Text.ASCIIEncoding))
  }

  $tasks = Join-Path $repo 'doc\cross_pin_tasks.tsv'
  if (Test-Path -LiteralPath $tasks) {
    $to = Join-Path $Dest 'pin\cross_pin_tasks.tsv'
    if (-not (Test-Path -LiteralPath $to) -or (Get-FileHash -LiteralPath $to).Hash -ne (Get-FileHash -LiteralPath $tasks).Hash) {
      New-Item -ItemType Directory -Force -Path (Split-Path $to) | Out-Null
      Copy-Item -LiteralPath $tasks -Destination $to -Force
      Write-Host "pin tasks: $to"
    }
  }

  foreach ($a in @($Areas -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
    $areaDir = Join-Path $Dest "inputs\$a"
    $old = @{}
    if (Test-Path -LiteralPath (Join-Path $areaDir 'manifest.csv')) {
      foreach ($r in Import-Csv -LiteralPath (Join-Path $areaDir 'manifest.csv')) { $old[$r.file] = $r.sha256 }
    }
    $rows = @()
    foreach ($kind in 'ExistingPharmacies', 'NewPharmacies') {
      foreach ($suffix in 'od', 'i', 'j') {
        $rel = "$kind\${a}_$suffix.arrow"
        $src = Join-Path $LocalDataProjDir $rel
        if (-not (Test-Path -LiteralPath $src)) { throw "$a has no $rel in ${LocalDataProjDir}: build its OD tables first" }
        $hash = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash
        $to = Join-Path $areaDir $rel
        if ($old[$rel] -ne $hash -or -not (Test-Path -LiteralPath $to)) {
          New-Item -ItemType Directory -Force -Path (Split-Path $to) | Out-Null
          Copy-Item -LiteralPath $src -Destination $to -Force
        }
        $rows += [pscustomobject]@{ file = $rel; bytes = (Get-Item -LiteralPath $src).Length; sha256 = $hash }
      }
    }
    # the manifest goes last: a worker starts on an area only once it matches the files
    $rows | Export-Csv -LiteralPath (Join-Path $areaDir 'manifest.csv') -NoTypeInformation -Encoding UTF8
    $mb = [math]::Round((($rows | Measure-Object bytes -Sum).Sum) / 1MB)
    Write-Host "inputs: $a ($mb MB)"
  }

} finally {
  Pop-Location
}
