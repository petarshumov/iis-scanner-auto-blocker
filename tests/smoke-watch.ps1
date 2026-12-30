$ErrorActionPreference = 'Stop'
$psExe = if (Get-Command powershell.exe -ErrorAction SilentlyContinue) { 'powershell.exe' } else { 'pwsh' }
$base = Join-Path ([IO.Path]::GetTempPath()) ('iiswatchtest-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$watch = Join-Path (Join-Path $PSScriptRoot '..') 'IisWatch.ps1'
$enc = New-Object System.Text.UTF8Encoding($false)
if (Test-Path -LiteralPath $base) { Remove-Item -LiteralPath $base -Recurse -Force }
foreach ($d in @('LogFiles\W3SVC1','LogFiles\W3SVC2','LogFiles\W3SVC3','HttpErr','State')) { New-Item -ItemType Directory -Path (Join-Path $base $d) -Force | Out-Null }
$hdr = '#Software: Microsoft Internet Information Services 10.0' + "`r`n" + '#Version: 1.0' + "`r`n" + '#Date: 2026-12-22 00:00:00' + "`r`n" + '#Fields: date time s-ip cs-method cs-uri-stem cs-uri-query s-port cs-username c-ip cs(User-Agent) cs(Referer) sc-status sc-substatus sc-win32-status sc-bytes cs-bytes time-taken'
function L {
  param([string]$date,[string]$time,[string]$method,[string]$stem,[string]$query,[string]$ip,[string]$ua,[string]$sc,[string]$sub)
  if (-not $query) { $query = '-' }
  if (-not $ua) { $ua = '-' }
  if (-not $sub) { $sub = '0' }
  return ($date + ' ' + $time + ' 10.21.19.9 ' + $method + ' ' + $stem + ' ' + $query + ' 443 - ' + $ip + ' ' + $ua + ' - ' + $sc + ' ' + $sub + ' 0 100 50 5')
}
$d1 = Join-Path $base 'LogFiles\W3SVC1'
$d2 = Join-Path $base 'LogFiles\W3SVC2'
$d3 = Join-Path $base 'LogFiles\W3SVC3'
$f1 = Join-Path $d1 'u_ex261222.log'
$f2 = Join-Path $d2 'u_ex261222.log'
$f3 = Join-Path $d3 'u_ex261222.log'
$dhe = Join-Path $base 'HttpErr'
$he = Join-Path $dhe 'httperr400.log'
[System.IO.File]::WriteAllText($f1, $hdr + "`r`n" + (L '2026-12-22' '10:00:00' 'GET' '/' '' '10.21.5.5' 'Mozilla' '200' '0') + "`r`n", $enc)
[System.IO.File]::WriteAllText($f2, $hdr + "`r`n" + (L '2026-12-22' '10:00:00' 'GET' '/api/Time' '' '10.21.5.5' 'Mozilla' '200' '0') + "`r`n", $enc)
[System.IO.File]::WriteAllText($f3, $hdr + "`r`n" + (L '2026-12-22' '10:00:00' 'GET' '/' '' '10.21.5.5' 'Mozilla' '200' '0') + "`r`n", $enc)
$heHdr = '#Software: Microsoft HTTP API 2.0' + "`r`n" + '#Version: 1.0' + "`r`n" + '#Date: 2026-12-22 00:00:00' + "`r`n" + '#Fields: date time c-ip c-port s-ip s-port cs-version cs-method cs-uri streamid sc-status s-siteid s-reason s-queuename'
[System.IO.File]::WriteAllText($he, $heHdr + "`r`n" + '2026-12-22 10:00:00 10.21.5.5 50000 10.21.19.9 80 HTTP/1.1 GET / - 200 - OK -' + "`r`n", $enc)

$script:pass = 0
$script:fail = 0
function Check([string]$name, [bool]$cond) { if ($cond) { $script:pass++; Write-Output ('PASS|' + $name) } else { $script:fail++; Write-Output ('FAIL|' + $name) } }
function RunWatch([string[]]$extra) {
  $a = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$watch,'-LogRoot',(Join-Path $base 'LogFiles'),'-StateDir',(Join-Path $base 'State'),'-NoEmail','-HttpErrDir',(Join-Path $base 'HttpErr'))
  if ($extra) { $a += $extra }
  $out = & $psExe @a 2>&1 | Out-String
  return $out
}
function Get-MailCount { return @(Get-ChildItem -LiteralPath (Join-Path $base 'State\outbox') -File -ErrorAction SilentlyContinue).Count }
function Get-AllMail { return ((Get-ChildItem -LiteralPath (Join-Path $base 'State\outbox') -File -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { Get-Content -Raw -LiteralPath $_.FullName }) -join "`n---`n") }

$o1 = RunWatch @()
Check 'run1-init' ($o1 -match 'INIT\|W3SVC1')
Check 'run1-no-lines' ($o1 -match 'DONE\|lines=0')
Check 'run1-no-mail' ((Get-MailCount) -eq 0)
Check 'run1-init-httperr' ($o1 -match 'INIT\|HTTPERR')
Check 'run1-state-exists' (Test-Path -LiteralPath (Join-Path $base 'State\state.json'))

$add = ''
$add += (L '2026-12-22' '11:00:00' 'GET' '/app/' '' '203.0.113.10' 'Mozilla' '500' '19') + "`r`n"
$add += (L '2026-12-22' '11:00:01' 'GET' '/app/X' '' '203.0.113.11' 'Mozilla' '500' '19') + "`r`n"
$add += (L '2026-12-22' '11:00:02' 'GET' '/app/Y' '' '203.0.113.12' 'Mozilla' '500' '19') + "`r`n"
$add += (L '2026-12-22' '11:00:03' 'GET' '/app/A' '' '203.0.113.13' 'Mozilla' '500' '0') + "`r`n"
$add += (L '2026-12-22' '11:00:04' 'GET' '/app/B' '' '203.0.113.14' 'Mozilla' '500' '0') + "`r`n"
$add += (L '2026-12-22' '11:00:05' 'GET' '/app/C' '' '203.0.113.15' 'Mozilla' '500' '0') + "`r`n"
$add += (L '2026-12-22' '11:01:00' 'GET' '/.env' '' '198.51.100.227' 'Mozilla' '404' '0') + "`r`n"
$add += (L '2026-12-22' '11:01:01' 'GET' '/.git/config' '' '198.51.100.227' 'Mozilla' '404' '0') + "`r`n"
$add += (L '2026-12-22' '11:01:02' 'GET' '/wp-login.php' '' '198.51.100.227' 'Mozilla' '404' '0') + "`r`n"
$add += (L '2026-12-22' '11:01:03' 'GET' '/phpmyadmin/' '' '198.51.100.227' 'Mozilla' '404' '0') + "`r`n"
for ($i = 1; $i -le 30; $i++) { $add += (L '2026-12-22' '11:01:04' 'GET' ('/n' + $i) '' '198.51.100.227' 'Mozilla' '404' '0') + "`r`n" }
$add += (L '2026-12-22' '11:02:00' 'GET' '/x1' '' '198.51.100.138' 'x-marker' '400' '0') + "`r`n"
$add += (L '2026-12-22' '11:02:01' 'GET' '/x2' '' '198.51.100.138' 'x-marker' '400' '0') + "`r`n"
for ($i = 1; $i -le 22; $i++) { $add += (L '2026-12-22' ('11:03:' + $i.ToString('00')) 'GET' ('/z' + $i) '' '203.0.113.7' 'Mozilla' '400' '0') + "`r`n" }
$add += (L '2026-12-22' '11:04:00' 'GET' '/apple-touch-icon.png' '' '198.51.100.30' 'Mozilla' '404' '0') + "`r`n"
$add += (L '2026-12-22' '11:04:01' 'GET' '/apple-touch-icon-precomposed.png' '' '198.51.100.30' 'Mozilla' '404' '0') + "`r`n"
$add += (L '2026-12-22' '11:04:02' 'GET' '/apple-touch-icon.png' '' '198.51.100.30' 'Mozilla' '404' '0') + "`r`n"
[System.IO.File]::AppendAllText($f1, $add, $enc)
$add2 = ''
for ($i = 1; $i -le 5; $i++) { $add2 += (L '2026-12-22' ('11:05:0' + $i) 'GET' '/api/token/refresh' '' '10.21.50.9' 'Mozilla' '401' '0') + "`r`n" }
for ($i = 1; $i -le 10; $i++) { $add2 += (L '2026-12-22' ('11:06:0' + ($i % 10)) 'GET' '/' '' '198.51.100.20' 'Mozilla' '403' '503') + "`r`n" }
[System.IO.File]::AppendAllText($f2, $add2, $enc)
[System.IO.File]::AppendAllText($f3, (L '2026-12-22' '11:07:00' 'GET' '/appsettings.json' '' '10.21.51.5' 'Mozilla' '200' '0') + "`r`n", $enc)
$heAdd = ''
$heAdd += '2026-12-22 11:08:00 203.0.113.50 51515 10.21.19.9 80 HTTP/1.1 GET /x?Shared+Sub+New - 404 - NotFound -' + "`r`n"
$heAdd += '2026-12-22 11:08:01 203.0.113.50 51516 10.21.19.9 80 HTTP/1.1 GET /y?Shared+Sub+New - 404 - NotFound -' + "`r`n"
[System.IO.File]::AppendAllText($he, $heAdd, $enc)

$o2 = RunWatch @()
$m2 = Get-AllMail
Check 'run2-50019-alert' ($o2 -match 'ALERT\|50019\|W3SVC1')
Check 'run2-5xx-alert' ($o2 -match 'ALERT\|5xx\|W3SVC1')
Check 'run2-exp-alert' ($o2 -match 'ALERT\|exp\|198\.51\.100\.138')
Check 'run2-susp3-alert' ($o2 -match 'ALERT\|susp3\|198\.51\.100\.227')
Check 'run2-400flood-alert' ($o2 -match 'ALERT\|f400\|203\.0\.113\.7')
Check 'run2-token-alert' ($o2 -match 'ALERT\|token401')
Check 'run2-httperr-exp' ($o2 -match 'ALERT\|exp\|203\.0\.113\.50')
Check 'run2-httperr-wouldblock' ($o2 -match 'WOULD BLOCK 203\.0\.113\.50')
Check 'run2-wouldblock-78' ($o2 -match 'WOULD BLOCK 198\.51\.100\.227')
Check 'run2-wouldblock-7' ($o2 -match 'WOULD BLOCK 203\.0\.113\.7')
Check 'run2-no-noise-ip' ($o2 -notmatch '198\.51\.100\.30')
Check 'run2-no-moat-ip' ($o2 -notmatch '198\.51\.100\.20')
Check 'run2-mail-50019-subject' ($m2 -match '500\.19 x3 on W3SVC1')
Check 'run2-mail-wouldblock' ($m2 -match 'WOULD BLOCK 198\.51\.100\.227')
$st2 = Get-Content -Raw -LiteralPath (Join-Path $base 'State\state.json') | ConvertFrom-Json
Check 'run2-blocks-empty' ((@($st2.blocks) | Where-Object { $_ }).Count -eq 0)
$off = [int64]$st2.cursors.W3SVC1.offset
$len1 = [int64](Get-Item -LiteralPath $f1).Length
Check 'run2-cursor-at-eof' ($off -eq $len1)

$mcount3 = Get-MailCount
$o3 = RunWatch @()
Check 'run3-no-lines' ($o3 -match 'DONE\|lines=0')
Check 'run3-no-new-mail' ((Get-MailCount) -eq $mcount3)

$f1b = Join-Path $d1 'u_ex261223.log'
$add3 = $hdr + "`r`n"
$add3 += (L '2026-12-22' '12:00:00' 'GET' '/.env' '' '192.0.2.77' 'Mozilla' '404' '0') + "`r`n"
$add3 += (L '2026-12-22' '12:00:01' 'GET' '/.git/config' '' '192.0.2.77' 'Mozilla' '404' '0') + "`r`n"
$add3 += (L '2026-12-22' '12:00:02' 'GET' '/wp-login.php' '' '192.0.2.77' 'Mozilla' '404' '0') + "`r`n"
[System.IO.File]::WriteAllText($f1b, $add3, $enc)
$o4 = RunWatch @()
$st4 = Get-Content -Raw -LiteralPath (Join-Path $base 'State\state.json') | ConvertFrom-Json
Check 'run4-rollover-detected' ($o4 -match 'ALERT\|susp3\|192\.0\.2\.77')
Check 'run4-cursor-newfile' ([string]$st4.cursors.W3SVC1.file -eq 'u_ex261223.log')
Check 'run4-lines-3' ($o4 -match 'DONE\|lines=3')

$mcount5 = Get-MailCount
$add4 = ''
$add4 += (L '2026-12-22' '12:01:00' 'GET' '/.env' '' '192.0.2.77' 'Mozilla' '404' '0') + "`r`n"
$add4 += (L '2026-12-22' '12:01:01' 'GET' '/.git/config' '' '192.0.2.77' 'Mozilla' '404' '0') + "`r`n"
$add4 += (L '2026-12-22' '12:01:02' 'GET' '/wp-login.php' '' '192.0.2.77' 'Mozilla' '404' '0') + "`r`n"
[System.IO.File]::AppendAllText($f1b, $add4, $enc)
$o5 = RunWatch @()
$logs = (Get-ChildItem -LiteralPath (Join-Path $base 'State\logs') -File | ForEach-Object { Get-Content -Raw -LiteralPath $_.FullName }) -join "`n"
Check 'run5-cooldown-suppress' ($logs -match 'SUPPRESS\|susp3\|192\.0\.2\.77')
Check 'run5-no-new-mail' ((Get-MailCount) -eq $mcount5)

$partial = L '2026-12-22' '12:02:00' 'GET' '/partial' '' '10.21.50.5' 'Mozilla' '200' '0'
[System.IO.File]::AppendAllText($f1b, $partial, $enc)
$o6 = RunWatch @()
Check 'run6-partial-no-line' ($o6 -match 'DONE\|lines=0')
[System.IO.File]::AppendAllText($f1b, "`r`n", $enc)
$o7 = RunWatch @()
Check 'run7-partial-completed' ($o7 -match 'DONE\|lines=1')

$add5 = ''
$add5 += (L '2026-12-22' '12:03:00' 'GET' '/.env' '' '203.0.113.99' 'Mozilla' '404' '0') + "`r`n"
$add5 += (L '2026-12-22' '12:03:01' 'GET' '/.git/config' '' '203.0.113.99' 'Mozilla' '404' '0') + "`r`n"
$add5 += (L '2026-12-22' '12:03:02' 'GET' '/.aws/credentials' '' '203.0.113.99' 'Mozilla' '404' '0') + "`r`n"
for ($i = 1; $i -le 30; $i++) { $add5 += (L '2026-12-22' '12:03:03' 'GET' ('/m' + $i) '' '203.0.113.99' 'Mozilla' '404' '0') + "`r`n" }

[System.IO.File]::AppendAllText($f1b, $add5, $enc)
$o8 = RunWatch @('-EnableBlocks', '-BlockSite', 'TestSite')
$m8 = Get-AllMail
Check 'run8-blockerr-logged' ($o8 -match 'BLOCKERR\|203\.0\.113\.99')
Check 'run8-blockfail-alert' ($o8 -match 'BLOCKFAIL\|203\.0\.113\.99')
Check 'run8-mail-blockfailed' ($m8 -match 'BLOCK FAILED 203\.0\.113\.99')
$st8 = Get-Content -Raw -LiteralPath (Join-Path $base 'State\state.json') | ConvertFrom-Json
Check 'run8-blocks-unchanged' ((@($st8.blocks) | Where-Object { $_ }).Count -eq 0)

Write-Output ('RESULT|pass=' + $script:pass + '|fail=' + $script:fail)
