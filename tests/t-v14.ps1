$ErrorActionPreference = 'Stop'
$psExe = if (Get-Command powershell.exe -ErrorAction SilentlyContinue) { 'powershell.exe' } else { 'pwsh' }
$base = Join-Path ([IO.Path]::GetTempPath()) ('iiswatchtest-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$watch = Join-Path (Join-Path $PSScriptRoot '..') 'IisWatch.ps1'
$enc = New-Object System.Text.UTF8Encoding($false)
if (Test-Path -LiteralPath $base) { Remove-Item -LiteralPath $base -Recurse -Force }
foreach ($d in @('LogFiles\W3SVC1', 'HttpErr', 'S')) { New-Item -ItemType Directory -Path (Join-Path $base $d) -Force | Out-Null }
$hdr = '#Software: Microsoft Internet Information Services 10.0' + "`r`n" + '#Version: 1.0' + "`r`n" + '#Date: 2026-12-26 00:00:00' + "`r`n" + '#Fields: date time s-ip cs-method cs-uri-stem cs-uri-query s-port cs-username c-ip cs(User-Agent) cs(Referer) sc-status sc-substatus sc-win32-status sc-bytes cs-bytes time-taken'
function L {
  param([string]$date, [string]$time, [string]$method, [string]$stem, [string]$query, [string]$ip, [string]$ua, [string]$sc, [string]$sub)
  if (-not $query) { $query = '-' }
  if (-not $ua) { $ua = '-' }
  if (-not $sub) { $sub = '0' }
  return ($date + ' ' + $time + ' 10.21.19.9 ' + $method + ' ' + $stem + ' ' + $query + ' 443 - ' + $ip + ' ' + $ua + ' - ' + $sc + ' ' + $sub + ' 0 100 50 5')
}
$f1 = Join-Path $base 'LogFiles\W3SVC1\u_ex261226.log'
[System.IO.File]::WriteAllText($f1, $hdr + "`r`n" + (L '2026-12-26' '10:00:00' 'GET' '/' '' '10.21.5.5' 'Mozilla' '200' '0') + "`r`n", $enc)
$sd = Join-Path $base 'S'
function RunWatch {
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $watch, '-LogRoot', (Join-Path $base 'LogFiles'), '-StateDir', $sd, '-NoEmail', '-HttpErrDir', (Join-Path $base 'HttpErr'))
  $out = & $psExe @a 2>&1 | Out-String
  return $out
}
$script:pass = 0
$script:fail = 0
function Check([string]$name, [bool]$cond) { if ($cond) { $script:pass++; Write-Output ('PASS|' + $name) } else { $script:fail++; Write-Output ('FAIL|' + $name) } }
[void](RunWatch)
$stems = @('/.env', '/config.json', '/web.config', '/.git/config', '/appsettings.Production.json', '/.env.production', '/web.config~', '/swagger/v1/swagger.json', '/firebase-config.json', '/webpack-manifest.json')
$add = ''
$i = 0
foreach ($s in $stems) { $i++; $add += (L '2026-12-26' ('10:10:' + $i.ToString('00')) 'GET' $s '' '198.18.0.1' 'Mozilla' '404' '0') + "`r`n" }
[System.IO.File]::AppendAllText($f1, $add, $enc)
$a1 = RunWatch
Check 'A1-susp3' ($a1 -match 'ALERT\|susp3\|198\.18\.0\.1')
Check 'A1-no-f4xx' ($a1 -notmatch 'ALERT\|f4xx\|198\.18\.0\.1')
Check 'A1-no-would' ($a1 -notmatch 'WOULD BLOCK 198\.18\.0\.1')
$add = ''
for ($i = 1; $i -le 25; $i++) { $add += (L '2026-12-26' ('10:11:' + $i.ToString('00')) 'GET' ('/n' + $i) '' '198.18.0.1' 'Mozilla' '404' '0') + "`r`n" }
[System.IO.File]::AppendAllText($f1, $add, $enc)
$a2 = RunWatch
Check 'A2-f4xx-merged' ($a2 -match 'ALERT\|f4xx\|198\.18\.0\.1.*sent 35 4xx')
Check 'A2-would-merged' ($a2 -match 'WOULD BLOCK 198\.18\.0\.1 - sensitive paths x6')
$st = Get-Content -Raw -LiteralPath (Join-Path $sd 'state.json') | ConvertFrom-Json
Check 'A3-roll-has-ip' ($null -ne $st.roll.PSObject.Properties['198.18.0.1'])
Check 'A3-roll-c4-35' ([int]$st.roll.PSObject.Properties['198.18.0.1'].Value.c4 -eq 35)
$add = ''
$i = 0
foreach ($s in $stems) { $i++; $add += (L '2026-12-26' ('10:20:' + $i.ToString('00')) 'GET' $s '' '198.18.0.2' 'Mozilla' '404' '0') + "`r`n" }
[System.IO.File]::AppendAllText($f1, $add, $enc)
$b1 = RunWatch
Check 'B1-susp3' ($b1 -match 'ALERT\|susp3\|198\.18\.0\.2')
$st = Get-Content -Raw -LiteralPath (Join-Path $sd 'state.json') | ConvertFrom-Json
$st.roll.PSObject.Properties['198.18.0.2'].Value.s = [DateTime]::UtcNow.AddMinutes(-90).ToString('o')
[System.IO.File]::WriteAllText((Join-Path $sd 'state.json'), ($st | ConvertTo-Json -Depth 8), $enc)
$add = ''
for ($i = 1; $i -le 25; $i++) { $add += (L '2026-12-26' ('10:21:' + $i.ToString('00')) 'GET' ('/n' + $i) '' '198.18.0.2' 'Mozilla' '404' '0') + "`r`n" }
[System.IO.File]::AppendAllText($f1, $add, $enc)
$b2 = RunWatch
Check 'B2-expired-no-would' ($b2 -notmatch 'WOULD BLOCK 198\.18\.0\.2')
Check 'B2-expired-no-f4xx' ($b2 -notmatch 'ALERT\|f4xx\|198\.18\.0\.2')
$st = Get-Content -Raw -LiteralPath (Join-Path $sd 'state.json') | ConvertFrom-Json
$st.history | Add-Member -MemberType NoteProperty -Name '198.18.0.3' -Value ([pscustomobject]@{ lastBlockUtc = [DateTime]::UtcNow.ToString('o'); count = 1 }) -Force
$st.roll.PSObject.Properties['198.18.0.1'].Value.s = [DateTime]::UtcNow.AddMinutes(-90).ToString('o')
[System.IO.File]::WriteAllText((Join-Path $sd 'state.json'), ($st | ConvertTo-Json -Depth 8), $enc)
$add = ''
$i = 0
foreach ($s in @('/.env', '/config.json', '/web.config', '/.git/config')) { $i++; $add += (L '2026-12-26' ('10:30:' + $i.ToString('00')) 'GET' $s '' '198.18.0.3' 'Mozilla' '302' '0') + "`r`n" }
$i = 0
foreach ($s in @('/.env', '/config.json', '/web.config', '/.git/config')) { $i++; $add += (L '2026-12-26' ('10:30:' + ($i + 10).ToString('00')) 'GET' $s '' '198.18.0.4' 'Mozilla' '302' '0') + "`r`n" }
[System.IO.File]::AppendAllText($f1, $add, $enc)
$c1 = RunWatch
Check 'C1-returner-susp3' ($c1 -match 'ALERT\|susp3\|198\.18\.0\.3')
Check 'C1-returner-would' ($c1 -match 'WOULD BLOCK 198\.18\.0\.3 - returner probes x3')
Check 'C1-fresh-3xx-skipped' ($c1 -notmatch '198\.18\.0\.4')
$st = Get-Content -Raw -LiteralPath (Join-Path $sd 'state.json') | ConvertFrom-Json
Check 'C2-roll-pruned' ($null -eq $st.roll.PSObject.Properties['198.18.0.1'])
Write-Output ('RESULT|pass=' + $script:pass + '|fail=' + $script:fail)
