$ErrorActionPreference = 'Stop'
$psExe = if (Get-Command powershell.exe -ErrorAction SilentlyContinue) { 'powershell.exe' } else { 'pwsh' }
$base = Join-Path ([IO.Path]::GetTempPath()) ('iiswatchtest-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$watch = Join-Path (Join-Path $PSScriptRoot '..') 'IisWatch.ps1'
$enc = New-Object System.Text.UTF8Encoding($false)
if (Test-Path -LiteralPath $base) { Remove-Item -LiteralPath $base -Recurse -Force }
foreach ($d in @('LogFiles\W3SVC1','HttpErr','S1','S2','S3','S4','S5')) { New-Item -ItemType Directory -Path (Join-Path $base $d) -Force | Out-Null }
$hdr = '#Software: Microsoft Internet Information Services 10.0' + "`r`n" + '#Version: 1.0' + "`r`n" + '#Date: 2026-12-22 00:00:00' + "`r`n" + '#Fields: date time s-ip cs-method cs-uri-stem cs-uri-query s-port cs-username c-ip cs(User-Agent) cs(Referer) sc-status sc-substatus sc-win32-status sc-bytes cs-bytes time-taken'
function L {
  param([string]$date,[string]$time,[string]$method,[string]$stem,[string]$query,[string]$ip,[string]$ua,[string]$sc,[string]$sub)
  if (-not $query) { $query = '-' }
  if (-not $ua) { $ua = '-' }
  if (-not $sub) { $sub = '0' }
  return ($date + ' ' + $time + ' 10.21.19.9 ' + $method + ' ' + $stem + ' ' + $query + ' 443 - ' + $ip + ' ' + $ua + ' - ' + $sc + ' ' + $sub + ' 0 100 50 5')
}
$f1 = Join-Path $base 'LogFiles\W3SVC1\u_ex261222.log'
[System.IO.File]::WriteAllText($f1, $hdr + "`r`n" + (L '2026-12-22' '10:00:00' 'GET' '/' '' '10.21.5.5' 'Mozilla' '200' '0') + "`r`n", $enc)
$script:pass = 0
$script:fail = 0
function Check([string]$name, [bool]$cond) { if ($cond) { $script:pass++; Write-Output ('PASS|' + $name) } else { $script:fail++; Write-Output ('FAIL|' + $name) } }
function RunWatch([string]$sd, [string[]]$extra) {
  $a = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$watch,'-LogRoot',(Join-Path $base 'LogFiles'),'-StateDir',$sd,'-NoEmail','-HttpErrDir',(Join-Path $base 'HttpErr'))
  if ($extra) { $a += $extra }
  $out = & $psExe @a 2>&1 | Out-String
  return @{ Out = $out; Code = $LASTEXITCODE }
}
function MailText([string]$sd) {
  return ((Get-ChildItem -LiteralPath (Join-Path $sd 'outbox') -File -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { Get-Content -Raw -LiteralPath $_.FullName }) -join "`n---`n")
}

$s1 = Join-Path $base 'S1'
[System.IO.File]::WriteAllText((Join-Path $s1 'state.json'), 'not json at all', $enc)
$a = RunWatch $s1 @()
Check 'A-corrupt-exit1' ($a.Code -eq 1)
Check 'A-corrupt-stated' ($a.Out -match 'STATEFAIL')
Check 'A-corrupt-fatal' ($a.Out -match 'FATAL\|state-unreadable')
Check 'A-corrupt-quarantined' (@(Get-ChildItem -LiteralPath $s1 -Filter 'state.json.corrupt-*').Count -eq 1)
Check 'A-corrupt-not-overwritten' (-not (Test-Path -LiteralPath (Join-Path $s1 'state.json')))
Check 'A-corrupt-mail' ((MailText $s1) -match 'watcher STOPPED')

$s2 = Join-Path $base 'S2'
$b1 = RunWatch $s2 @()
Check 'B-init-ok' ($b1.Code -eq 0)
Copy-Item -LiteralPath (Join-Path $s2 'state.json') -Destination (Join-Path $s2 'state.json.bak') -Force
[System.IO.File]::WriteAllText((Join-Path $s2 'state.json'), 'garbage', $enc)
$b2 = RunWatch $s2 @()
Check 'B-bak-restored' ($b2.Out -match 'STATE_RESTORED\|bak')
Check 'B-bak-exit0' ($b2.Code -eq 0)
Check 'B-bak-state-exists' (Test-Path -LiteralPath (Join-Path $s2 'state.json'))

$s3 = Join-Path $base 'S3'
[void](RunWatch $s3 @())
$add = ''
for ($i = 1; $i -le 60; $i++) { $add += (L '2026-12-22' '11:00:00' 'GET' '/' '' '203.0.113.44' 'Mozilla' '403' '503') + "`r`n" }
[System.IO.File]::AppendAllText($f1, $add, $enc)
$c = RunWatch $s3 @()
Check 'C-503-counted' ($c.Out -match 'DONE\|lines=60')
Check 'C-503-no-alert' ($c.Out -notmatch '203\.0\.113\.44')
Check 'C-503-no-mail' (@(Get-ChildItem -LiteralPath (Join-Path $s3 'outbox') -File -ErrorAction SilentlyContinue).Count -eq 0)

$s4 = Join-Path $base 'S4'
[void](RunWatch $s4 @())
$add = ''
$add += (L '2026-12-22' '12:00:00' 'GET' '/' 'url=.env' '203.0.113.45' 'Mozilla' '200' '0') + "`r`n"
$add += (L '2026-12-22' '12:00:01' 'GET' '/' 'file=/app/.env' '203.0.113.45' 'Mozilla' '200' '0') + "`r`n"
$add += (L '2026-12-22' '12:00:02' 'GET' '/' 'target=/var/www/.env' '203.0.113.45' 'Mozilla' '200' '0') + "`r`n"
$add += (L '2026-12-22' '12:01:00' 'GET' '/' 'redirect=/config/.env' '203.0.113.45' 'Mozilla' '200' '0') + "`r`n"
[System.IO.File]::AppendAllText($f1, $add, $enc)
$d = RunWatch $s4 @()
Check 'D-query-susp3' ($d.Out -match 'ALERT\|susp3\|203\.0\.113\.45')
Check 'D-query-no-s2xx' ($d.Out -notmatch 'ALERT\|s2xx\|203\.0\.113\.45')
Check 'D-query-one-digest' (@(Get-ChildItem -LiteralPath (Join-Path $s4 'outbox') -File).Count -eq 1)

$s5 = Join-Path $base 'S5'
[void](RunWatch $s5 @())
$add = ''
for ($i = 1; $i -le 5; $i++) { $add += (L '2026-12-22' '12:10:0' + $i 'GET' ('/x' + $i) '' '10.21.50.5' 'Mozilla' '200' '0') + "`r`n" }
[System.IO.File]::AppendAllText($f1, $add, $enc)
$st = Get-Content -Raw -LiteralPath (Join-Path $s5 'state.json') | ConvertFrom-Json
$st.cursors.W3SVC1.file = 'u_ex260101.log'
$st.cursors.W3SVC1.offset = 0
[System.IO.File]::WriteAllText((Join-Path $s5 'state.json'), ($st | ConvertTo-Json -Depth 8), $enc)
$e = RunWatch $s5 @()
Check 'E-gap-logged' ($e.Out -match 'GAP\|W3SVC1\|cursor-missing')
Check 'E-gap-alert' ($e.Out -match 'ALERT\|gap\|W3SVC1')
Check 'E-gap-processed' ($e.Out -match 'DONE\|lines=[1-9]')
$st2 = Get-Content -Raw -LiteralPath (Join-Path $s5 'state.json') | ConvertFrom-Json
Check 'E-gap-cursor-recovered' ([string]$st2.cursors.W3SVC1.file -eq 'u_ex261222.log')

Write-Output ('RESULT|pass=' + $script:pass + '|fail=' + $script:fail)
