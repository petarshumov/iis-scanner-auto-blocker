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
$st = Get-Content -Raw -LiteralPath (Join-Path $base 'S\state.json') | ConvertFrom-Json
$exp = [DateTime]::UtcNow.AddHours(6).ToString('o')
$st.blocks = @([pscustomobject]@{ ip = '203.0.113.60'; site = 'W3SVC1'; addedUtc = [DateTime]::UtcNow.ToString('o'); expiresUtc = $exp; reason = 'test'; strikes = 1 }, [pscustomobject]@{ ip = '203.0.113.61'; site = 'W3SVC1'; addedUtc = [DateTime]::UtcNow.ToString('o'); expiresUtc = $exp; reason = 'test'; strikes = 1 })
[System.IO.File]::WriteAllText((Join-Path $base 'S\state.json'), ($st | ConvertTo-Json -Depth 8), $enc)
$add = ''
$add += (L '2026-12-22' '12:00:00' 'GET' '/' 'x-marker=1' '203.0.113.60' 'Mozilla' '400' '0') + "`r`n"
$add += (L '2026-12-22' '12:00:01' 'GET' '/' 'url=.env' '203.0.113.61' 'Mozilla' '403' '0') + "`r`n"
$add += (L '2026-12-22' '12:00:02' 'GET' '/' 'file=/app/.env' '203.0.113.61' 'Mozilla' '403' '0') + "`r`n"
$add += (L '2026-12-22' '12:00:03' 'GET' '/' 'target=/var/www/.env' '203.0.113.61' 'Mozilla' '403' '0') + "`r`n"
$add += (L '2026-12-22' '12:00:04' 'GET' '/' 'redirect=/config/.env' '203.0.113.61' 'Mozilla' '403' '0') + "`r`n"
$add += (L '2026-12-22' '12:00:05' 'GET' '/' 'url=.env' '203.0.113.62' 'Mozilla' '403' '0') + "`r`n"
$add += (L '2026-12-22' '12:00:06' 'GET' '/' 'file=/app/.env' '203.0.113.62' 'Mozilla' '403' '0') + "`r`n"
$add += (L '2026-12-22' '12:00:07' 'GET' '/' 'target=/var/www/.env' '203.0.113.62' 'Mozilla' '403' '0') + "`r`n"
$add += (L '2026-12-22' '12:00:08' 'GET' '/' 'redirect=/config/.env' '203.0.113.62' 'Mozilla' '403' '0') + "`r`n"
for ($i = 0; $i -lt 40; $i++) { $add += (L '2026-12-22' '12:01:00' 'GET' ('/y' + $i) '' '203.0.113.62' 'Mozilla' '403' '0') + "`r`n" }
[System.IO.File]::AppendAllText($f1, $add, $enc)
$o = RunWatch
Check 'blocked-exp-alert-suppressed' ($o -notmatch 'ALERT\|exp\|203\.0\.113\.60')
Check 'blocked-susp3-alert-suppressed' ($o -notmatch 'ALERT\|susp3\|203\.0\.113\.61')
Check 'blocked-wouldblock-suppressed' ($o -notmatch 'WOULD BLOCK 203\.0\.113\.(60|61)')
Check 'blocked-still-counted' ($o -match 'DONE\|lines=49')
Check 'live-ip-still-alerts' ($o -match 'ALERT\|susp3\|203\.0\.113\.62')
Check 'live-ip-wouldblock' ($o -match 'WOULD BLOCK 203\.0\.113\.62')
$st2 = Get-Content -Raw -LiteralPath (Join-Path $base 'S\state.json') | ConvertFrom-Json
Check 'blocks-preserved' (@($st2.blocks | Where-Object { $_ }).Count -eq 2)
Write-Output ('RESULT|pass=' + $script:pass + '|fail=' + $script:fail)
