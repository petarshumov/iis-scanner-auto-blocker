param(
  [string]$StateDir = 'C:\ProgramData\IisWatch',
  [string]$TaskName = 'IIS Watch',
  [string]$HostName = $env:COMPUTERNAME,
  [int]$StaleMinutes = 15,
  [int]$RepeatMinutes = 360,
  [string]$MailTo = '',
  [string]$MailFrom = '',
  [string]$SmtpServer = ''
)
if (-not $MailTo -or -not $MailFrom -or -not $SmtpServer) { Write-Error 'MailTo, MailFrom and SmtpServer are required'; exit 2 }
$ErrorActionPreference = 'Continue'
$sd = $StateDir
$lr = Join-Path $sd 'last-run.txt'
$stamp = Join-Path $sd 'deadman-lastalert.txt'
$now = [DateTime]::UtcNow
$stale = $true
$why = ''
if (Test-Path -LiteralPath $lr) {
  $age = ($now - (Get-Item -LiteralPath $lr).LastWriteTimeUtc).TotalMinutes
  if ($age -le $StaleMinutes) { $stale = $false } else { $why = 'last-run.txt age ' + [int]$age + ' min' }
} else { $why = 'last-run.txt missing' }
if (-not $stale) { exit 0 }
$last = $null
if (Test-Path -LiteralPath $stamp) {
  try { $last = [DateTime]::Parse((Get-Content -Raw -LiteralPath $stamp).Trim(), [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() } catch {}
}
if ($last -and (($now - $last).TotalMinutes -lt $RepeatMinutes)) { exit 0 }
$body = 'The IIS Watch task has not updated ' + $lr + ' within ' + $StaleMinutes + ' minutes.' + "`r`n" + 'Detail: ' + $why + "`r`n" + 'Time (UTC): ' + $now.ToString('o') + "`r`n" + 'Task: ' + $TaskName + ' on ' + $HostName + "`r`n" + 'Logs: ' + (Join-Path $sd 'logs')
try {
  Send-MailMessage -From $MailFrom -To $MailTo -Subject '[IISWATCH] watcher DEAD-MAN: no run within the stale window' -Body $body -SmtpServer $SmtpServer -Encoding UTF8 -ErrorAction Stop
  [System.IO.File]::WriteAllText($stamp, $now.ToString('o'), (New-Object System.Text.UTF8Encoding($false)))
  exit 0
} catch { exit 1 }
