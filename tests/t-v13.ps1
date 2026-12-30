$ErrorActionPreference = 'Stop'
$psExe = if (Get-Command powershell.exe -ErrorAction SilentlyContinue) { 'powershell.exe' } else { 'pwsh' }
$base = Join-Path ([IO.Path]::GetTempPath()) ('iiswatchtest-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$watch = Join-Path (Join-Path $PSScriptRoot '..') 'IisWatch.ps1'
$enc = New-Object System.Text.UTF8Encoding($false)
if (Test-Path -LiteralPath $base) { Remove-Item -LiteralPath $base -Recurse -Force }
foreach ($d in @('LogFiles\W3SVC1', 'HttpErr', 'S')) { New-Item -ItemType Directory -Path (Join-Path $base $d) -Force | Out-Null }
$hdr = '#Software: Microsoft Internet Information Services 10.0' + "`r`n" + '#Version: 1.0' + "`r`n" + '#Date: 2026-12-22 00:00:00' + "`r`n" + '#Fields: date time s-ip cs-method cs-uri-stem cs-uri-query s-port cs-username c-ip cs(User-Agent) cs(Referer) sc-status sc-substatus sc-win32-status sc-bytes cs-bytes time-taken'
function L {
  param([string]$date, [string]$time, [string]$method, [string]$stem, [string]$query, [string]$ip, [string]$ua, [string]$sc, [string]$sub)
  if (-not $query) { $query = '-' }
  if (-not $ua) { $ua = '-' }
  if (-not $sub) { $sub = '0' }
  return ($date + ' ' + $time + ' 10.21.19.9 ' + $method + ' ' + $stem + ' ' + $query + ' 443 - ' + $ip + ' ' + $ua + ' - ' + $sc + ' ' + $sub + ' 0 100 50 5')
}
$f1 = Join-Path $base 'LogFiles\W3SVC1\u_ex261222.log'
[System.IO.File]::WriteAllText($f1, $hdr + "`r`n" + (L '2026-12-22' '10:00:00' 'GET' '/' '' '10.21.5.5' 'Mozilla' '200' '0') + "`r`n", $enc)
function RunWatch {
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $watch, '-LogRoot', (Join-Path $base 'LogFiles'), '-StateDir', (Join-Path $base 'S'), '-NoEmail', '-HttpErrDir', (Join-Path $base 'HttpErr'))
  $out = & $psExe @a 2>&1 | Out-String
  return $out
}
$script:pass = 0
$script:fail = 0
function Check([string]$name, [bool]$cond) { if ($cond) { $script:pass++; Write-Output ('PASS|' + $name) } else { $script:fail++; Write-Output ('FAIL|' + $name) } }
[void](RunWatch)
$add = ''
$stems = @('/app/.env', '/app/config.json', '/app/appsettings.json', '/app/.git/config')
$i = 0
foreach ($st in $stems) { $i++; $tt = '12:00:0' + $i; $add += (L '2026-12-22' $tt 'GET' $st '' '203.0.113.70' 'Mozilla' '302' '0') + "`r`n" }
$i = 0
foreach ($st in $stems) { $i++; $tt = '12:00:0' + $i; $add += (L '2026-12-22' $tt 'GET' $st '' '203.0.113.71' 'Mozilla' '404' '0') + "`r`n" }
$q = @('url=.env', 'file=/app/.env', 'target=/var/www/.env', 'redirect=/config/.env')
$i = 0
foreach ($qq in $q) { $i++; $tt = '12:01:0' + $i; $add += (L '2026-12-22' $tt 'GET' '/' $qq '203.0.113.72' 'Mozilla' '302' '0') + "`r`n" }
[System.IO.File]::AppendAllText($f1, $add, $enc)
$o = RunWatch
Check 's302-no-susp3' ($o -notmatch 'ALERT\|susp3\|203\.0\.113\.70')
Check 's302-no-wouldblock' ($o -notmatch 'WOULD BLOCK 203\.0\.113\.70')
Check 's404-susp3-fires' ($o -match 'ALERT\|susp3\|203\.0\.113\.71')
Check 'q302-no-susp3' ($o -notmatch 'ALERT\|susp3\|203\.0\.113\.72')
Check 'q302-no-wouldblock' ($o -notmatch 'WOULD BLOCK 203\.0\.113\.72')
Check 'lines-counted' ($o -match 'DONE\|lines=12')
$st2 = Get-Content -Raw -LiteralPath (Join-Path $base 'S\state.json') | ConvertFrom-Json
Check 'no-blocks' ((@($st2.blocks) | Where-Object { $_ }).Count -eq 0)
Write-Output ('RESULT|pass=' + $script:pass + '|fail=' + $script:fail)
