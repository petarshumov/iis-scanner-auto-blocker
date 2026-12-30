param([string[]]$Only)
$ErrorActionPreference = 'Stop'
$tests = @('smoke-watch', 'smoke-v11', 't-v13', 't-blockalert', 't-v14', 't-allowcidr')
if ($Only) { $tests = $Only }
$psExe = if (Get-Command powershell.exe -ErrorAction SilentlyContinue) { 'powershell.exe' } else { 'pwsh' }
$totalPass = 0
$totalFail = 0
foreach ($t in $tests) {
  $out = & $psExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot ($t + '.ps1')) 2>&1 | Out-String
  $m = [regex]::Match($out, 'RESULT\|pass=(\d+)\|fail=(\d+)')
  if (-not $m.Success) { Write-Output ($t + '|NO-RESULT'); $totalFail++; continue }
  $p = [int]$m.Groups[1].Value
  $f = [int]$m.Groups[2].Value
  $totalPass += $p
  $totalFail += $f
  Write-Output ($t + '|pass=' + $p + '|fail=' + $f)
  foreach ($line in ($out -split "`r?`n")) { if ($line -like 'FAIL|*') { Write-Output ('  ' + $line) } }
}
Write-Output ('TOTAL|pass=' + $totalPass + '|fail=' + $totalFail + '|suites=' + $tests.Count)
if ($totalFail -gt 0) { exit 1 }
