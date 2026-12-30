$ErrorActionPreference = 'Stop'
$psExe = if (Get-Command powershell.exe -ErrorAction SilentlyContinue) { 'powershell.exe' } else { 'pwsh' }
$base = Join-Path ([IO.Path]::GetTempPath()) ('iiswatchtest-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$watch = Join-Path (Join-Path $PSScriptRoot '..') 'IisWatch.ps1'
$enc = New-Object System.Text.UTF8Encoding($false)
if (Test-Path -LiteralPath $base) { Remove-Item -LiteralPath $base -Recurse -Force }
foreach ($d in @('LogFiles\W3SVC1', 'HttpErr', 'S')) { New-Item -ItemType Directory -Path (Join-Path $base $d) -Force | Out-Null }
$hdr = '#Software: Microsoft Internet Information Services 10.0' + "`r`n" + '#Version: 1.0' + "`r`n" + '#Date: 2026-12-26 00:00:00' + "`r`n" + '#Fields: date time s-ip cs-method cs-uri-stem cs-uri-query s-port cs-username c-ip cs(User-Agent) cs(Referer) sc-status sc-substatus sc-win32-status sc-bytes cs-bytes time-taken'
function L {
  param([string]$date,[string]$time,[string]$method,[string]$stem,[string]$query,[string]$ip,[string]$ua,[string]$sc,[string]$sub)
  if (-not $query) { $query = '-' }
  if (-not $ua) { $ua = '-' }
  if (-not $sub) { $sub = '0' }
  return ($date + ' ' + $time + ' 10.21.19.9 ' + $method + ' ' + $stem + ' ' + $query + ' 443 - ' + $ip + ' ' + $ua + ' - ' + $sc + ' ' + $sub + ' 0 100 50 5')
}
$f1 = Join-Path $base 'LogFiles\W3SVC1\u_ex261226.log'
$sd = Join-Path $base 'S'
$script:pass = 0
$script:fail = 0
function Check([string]$name, [bool]$cond) { if ($cond) { $script:pass++; Write-Output ('PASS|' + $name) } else { $script:fail++; Write-Output ('FAIL|' + $name) } }
function RunWatch([string[]]$extra) {
  $a = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$watch,'-LogRoot',(Join-Path $base 'LogFiles'),'-StateDir',$sd,'-NoEmail','-HttpErrDir',(Join-Path $base 'HttpErr'))
  if ($extra) { $a += $extra }
  return (& $psExe @a 2>&1 | Out-String)
}
function Add-Burst([string]$ip) {
  $add = ''
  foreach ($s in @('/.env', '/.git/config', '/web.config')) { $add += (L '2026-12-26' '10:00:00' 'GET' $s '' $ip 'Mozilla' '404' '0') + "`r`n" }
  for ($i = 1; $i -le 30; $i++) { $add += (L '2026-12-26' '10:00:01' 'GET' ('/n' + $i) '' $ip 'Mozilla' '404' '0') + "`r`n" }
  [System.IO.File]::AppendAllText($f1, $add, $enc)
}
[System.IO.File]::WriteAllText($f1, $hdr + "`r`n", $enc)
[void](RunWatch @())
Add-Burst '203.0.113.77'
$o1 = RunWatch @()
Check 'A1-external-qualifies' ($o1 -match 'WOULD BLOCK 203\.0\.113\.77')
[void](RunWatch @())
Remove-Item -LiteralPath $sd -Recurse -Force
[void](RunWatch @('-AllowCidr', '203.0.113.0/24'))
Add-Burst '203.0.113.78'
$o2 = RunWatch @('-AllowCidr', '203.0.113.0/24')
Check 'B1-allowed-cidr-not-blocked' ($o2 -notmatch 'WOULD BLOCK 203\.0\.113\.78')
Check 'B2-allowed-cidr-still-alerts' ($o2 -match 'ALERT\|f4xx\|203\.0\.113\.78')
Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue
Write-Output ('RESULT|pass=' + $script:pass + '|fail=' + $script:fail)
