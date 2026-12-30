param(
  [string]$StateDir = 'C:\ProgramData\IisWatch',
  [string]$TaskName = 'IIS Watch',
  [string]$BlockSite = ''
)
$ErrorActionPreference = 'Continue'
$sd = $StateDir
$out = New-Object System.Collections.ArrayList
$lf = @(Get-ChildItem -LiteralPath (Join-Path $sd 'logs') -File -Filter 'watch-*.log' -ErrorAction SilentlyContinue | Sort-Object Name)
$txt = ''
foreach ($f in $lf) { $txt += [System.IO.File]::ReadAllText($f.FullName) }
$lines = @($txt -split "`r?`n" | Where-Object { $_.Trim().Length -gt 0 })
function Cnt([string]$pat) { return ([regex]::Matches($txt, $pat)).Count }
[void]$out.Add('LOGS|files=' + $lf.Count + '|lines=' + $lines.Count + '|start=' + (Cnt '\|START\|') + '|done=' + (Cnt '\|DONE\|') + '|alert=' + (Cnt '\|ALERT\|') + '|suppress=' + (Cnt '\|SUPPRESS\|') + '|block=' + (Cnt '\|BLOCK\|') + '|unblock=' + (Cnt '\|UNBLOCK\|') + '|mailfail=' + (Cnt 'MAIL\|FAIL') + '|fatal=' + (Cnt 'FATAL\|') + '|gap=' + (Cnt '\|GAP\|'))
foreach ($d in @($lines | Where-Object { $_ -match '\|DONE\|' } | Select-Object -Last 3)) { [void]$out.Add('D|' + $d) }
foreach ($a in @($lines | Where-Object { $_ -match '\|ALERT\|' } | Select-Object -Last 6)) { [void]$out.Add('A|' + $a) }
$lr = Join-Path $sd 'last-run.txt'
if (Test-Path -LiteralPath $lr) { [void]$out.Add('LASTRUN|' + (([System.IO.File]::ReadAllText($lr)).Trim())) }
$sp = Join-Path $sd 'state.json'
if (Test-Path -LiteralPath $sp) {
  try {
    $st = [System.IO.File]::ReadAllText($sp) | ConvertFrom-Json
    $cur = @()
    foreach ($p in $st.cursors.PSObject.Properties) { $cur += ($p.Name + '=' + $p.Value.file + ':' + $p.Value.offset) }
    [void]$out.Add('STATE|cursors=' + ($cur -join ',') + '|blocks=' + @($st.blocks).Count + '|alerts=' + @($st.alerts.PSObject.Properties).Count)
    foreach ($b in @($st.blocks)) { [void]$out.Add('B|' + $b.ip + '|' + $b.reason + '|exp=' + $b.expiresUtc + '|strikes=' + $b.strikes) }
    foreach ($p in $st.history.PSObject.Properties) { [void]$out.Add('H|' + $p.Name + '|' + $p.Value.count + '|' + $p.Value.lastBlockUtc) }
  } catch { [void]$out.Add('STATE|parse-fail') }
}
try {
  $t = Get-ScheduledTask -TaskName $TaskName
  $ti = Get-ScheduledTaskInfo -TaskName $TaskName
  [void]$out.Add('TASK|state=' + $t.State + '|lastRun=' + $ti.LastRunTime.ToString('yyyy-MM-dd HH:mm:ss') + '|lastResult=' + $ti.LastTaskResult + '|next=' + $ti.NextRunTime.ToString('yyyy-MM-dd HH:mm:ss'))
  [void]$out.Add('ARGS|' + [string]$t.Actions[0].Arguments)
} catch { [void]$out.Add('TASK|missing') }
if ($BlockSite) { try {
  $mwa = Join-Path $env:windir 'System32\inetsrv\Microsoft.Web.Administration.dll'
  [void][System.Reflection.Assembly]::LoadFrom($mwa)
  $sm = New-Object Microsoft.Web.Administration.ServerManager
  try {
    $sec = $sm.GetApplicationHostConfiguration().GetSection('system.webServer/security/ipSecurity', $BlockSite)
    $d = @()
    foreach ($e in @($sec.GetCollection())) {
      $av = $e.GetAttributeValue('allowed')
      if ($null -eq $av) { $av = $true }
      if (-not [bool]$av) { $d += [string]$e.GetAttributeValue('ipAddress') }
    }
    [void]$out.Add('DENIES|' + ($d -join ','))
  } finally { $sm.Dispose() }
} catch { [void]$out.Add('DENYERR|' + $_.Exception.Message) } }
[void]$out.Add('OUTBOX|' + @(Get-ChildItem -LiteralPath (Join-Path $sd 'outbox') -File -ErrorAction SilentlyContinue).Count)
[void]$out.Add('MAIL|sent=' + (Cnt 'MAIL\|sent') + '|dry=' + (Cnt 'MAIL\|dry') + '|fail=' + (Cnt 'MAIL\|FAIL'))
Write-Output ($out -join "`n")
