param(
  [string]$LogRoot = 'C:\inetpub\logs\LogFiles',
  [string]$StateDir = 'C:\ProgramData\IisWatch',
  [int]$BlockMinutes = 60,
  [int]$BlockMaxMinutes = 10080,
  [int]$CooldownMinutes = 60,
  [int]$RollMinutes = 60,
  [switch]$EnableBlocks,
  [switch]$NoEmail,
  [string]$MailTo = '',
  [string]$MailFrom = '',
  [string]$SmtpServer = '',
  [string]$BlockSite = '',
  [string]$HttpErrDir = '',
  [string[]]$AllowCidr = @(),
  [string]$MainSiteDir = 'W3SVC1',
  [string]$ApiSiteDir = 'W3SVC2',
  [string]$UiSiteDir = 'W3SVC3',
  [hashtable]$SiteLabels = @{}
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'
$ver = '1.4'
$nowUtc = [DateTime]::UtcNow
$utf8 = New-Object System.Text.UTF8Encoding($false)
$script:mailSeq = 0
$script:alertsSent = 0
$script:mailItems = New-Object System.Collections.ArrayList
$script:alertKeysThisRun = New-Object System.Collections.ArrayList
$script:gaps = New-Object System.Collections.ArrayList
$siteNames = @{}
foreach ($k in @($MainSiteDir, $ApiSiteDir, $UiSiteDir)) { $siteNames[$k] = $k }
foreach ($k in @($SiteLabels.Keys)) { $siteNames[[string]$k] = [string]$SiteLabels[$k] }
$script:allowNets = New-Object System.Collections.ArrayList
foreach ($c in @($AllowCidr)) {
  if ($c -match '^(\d{1,3}(?:\.\d{1,3}){3})/(\d{1,2})$') {
    $n = [int]$Matches[2]
    if ($n -ge 0 -and $n -le 32) {
      $mask = [uint32]4294967295 -shl (32 - $n)
      if ($n -eq 0) { $mask = [uint32]0 }
      $mip = [string](($mask -shr 24) -band 255) + '.' + [string](($mask -shr 16) -band 255) + '.' + [string](($mask -shr 8) -band 255) + '.' + [string]($mask -band 255)
      [void]$script:allowNets.Add(@{ Ip = $Matches[1]; Mask = $mip })
    }
  }
}
if (-not $NoEmail -and (-not $MailTo -or -not $MailFrom -or -not $SmtpServer)) { throw 'MailTo, MailFrom and SmtpServer are required unless -NoEmail is set' }
if (-not $HttpErrDir) {
  $sr = $env:SystemRoot
  if (-not $sr) { $sr = $env:windir }
  if ($sr) { $HttpErrDir = Join-Path $sr 'System32\LogFiles\HTTPERR' }
}
if ($BlockMinutes -lt 1) { $BlockMinutes = 1 }
if ($BlockMaxMinutes -lt $BlockMinutes) { $BlockMaxMinutes = $BlockMinutes }
if ($CooldownMinutes -lt 0) { $CooldownMinutes = 0 }
if ($RollMinutes -lt 5) { $RollMinutes = 5 }

if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
$logDir = Join-Path $StateDir 'logs'
$outbox = Join-Path $StateDir 'outbox'
if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
if (-not (Test-Path -LiteralPath $outbox)) { New-Item -ItemType Directory -Path $outbox -Force | Out-Null }
$logPath = Join-Path $logDir ('watch-' + $nowUtc.ToString('yyyyMMdd') + '.log')
$statePath = Join-Path $StateDir 'state.json'

function Write-Log([string]$msg) {
  $line = $nowUtc.ToString('yyyy-MM-dd HH:mm:ss') + 'Z|' + $msg
  Write-Host $line
  try { Add-Content -LiteralPath $logPath -Value $line -Encoding ASCII } catch {}
}

$mutex = New-Object System.Threading.Mutex($false, 'Global\IisWatch')
$haveMutex = $false
try { $haveMutex = $mutex.WaitOne(0) } catch {}
if (-not $haveMutex) { Write-Log 'SKIP|mutex-busy'; exit 0 }

function Parse-Utc([string]$s) {
  if (-not $s) { return $null }
  try { $d = [DateTime]::Parse($s, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind); if ($d.Kind -eq [System.DateTimeKind]::Unspecified) { $d = [System.DateTime]::SpecifyKind($d, [System.DateTimeKind]::Utc) }; return $d.ToUniversalTime() } catch { return $null }
}

function Queue-Message([string]$subject, [string]$body) {
  [void]$script:mailItems.Add(@{ subject = $subject; body = $body })
}

function Send-Digest {
  if ($script:mailItems.Count -eq 0) { return $true }
  $items = @($script:mailItems)
  $script:mailItems = New-Object System.Collections.ArrayList
  $count = $items.Count
  if ($count -eq 1) {
    $subject = [string]$items[0].subject
    $body = [string]$items[0].body
  } else {
    $first = [string]$items[0].subject
    $first = $first -replace '^\[IISWATCH\]\s*', ''
    $subject = '[IISWATCH] ' + $count + ' alerts this run - ' + $first
    $sb = New-Object System.Text.StringBuilder
    foreach ($it in $items) {
      [void]$sb.AppendLine('==== ' + [string]$it.subject + ' ====')
      [void]$sb.AppendLine([string]$it.body)
      [void]$sb.AppendLine('')
    }
    $body = $sb.ToString()
  }
  if ($NoEmail) {
    $script:mailSeq = $script:mailSeq + 1
    $fn = Join-Path $outbox ($nowUtc.ToString('yyyyMMdd-HHmmss') + '-' + $script:mailSeq + '.txt')
    try { [System.IO.File]::WriteAllText($fn, ('Subject: ' + $subject + "`r`n`r`n" + $body), $utf8); Write-Log ('MAIL|dry|' + $subject); return $true } catch { Write-Log ('MAIL|FAIL|' + $_.Exception.Message); return $false }
  }
  try {
    Send-MailMessage -From $MailFrom -To $MailTo -Subject $subject -Body $body -SmtpServer $SmtpServer -Encoding UTF8 -ErrorAction Stop
    Write-Log ('MAIL|sent|' + $subject)
    return $true
  } catch {
    Write-Log ('MAIL|FAIL|' + $_.Exception.Message)
    try {
      $script:mailSeq = $script:mailSeq + 1
      $fn = Join-Path $outbox ('failed-' + $nowUtc.ToString('yyyyMMdd-HHmmss') + '-' + $script:mailSeq + '.txt')
      [System.IO.File]::WriteAllText($fn, ('Subject: ' + $subject + "`r`n`r`n" + $body), $utf8)
    } catch {}
    return $false
  }
}

function Send-Alert([string]$key, [string]$subject, [string]$body) {
  $last = $state.alerts[$key]
  if ($last) {
    $lastDt = Parse-Utc ([string]$last)
    if ($lastDt -and (($nowUtc - $lastDt).TotalMinutes -lt $CooldownMinutes)) { Write-Log ('SUPPRESS|' + $key); return $false }
  }
  $state.alerts[$key] = $nowUtc.ToString('o')
  [void]$script:alertKeysThisRun.Add($key)
  $script:alertsSent = $script:alertsSent + 1
  Queue-Message $subject $body
  Write-Log ('ALERT|' + $key + '|' + $subject)
  return $true
}

function ConvertTo-IpObj([string]$s) {
  $o = $null
  if (-not [System.Net.IPAddress]::TryParse($s, [ref]$o)) { return $null }
  if ($o.IsIPv4MappedToIPv6) { $o = $o.MapToIPv4() }
  return $o
}

function Get-CanonIp([string]$s) {
  $o = ConvertTo-IpObj $s
  if ($null -eq $o) { return $s }
  return $o.ToString()
}

function Test-AllowIp([string]$s) {
  $o = ConvertTo-IpObj $s
  if ($null -eq $o) { return $true }
  $b = $o.GetAddressBytes()
  if ($o.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
    if ($b[0] -eq 127) { return $true }
    if ($b[0] -eq 10) { return $true }
    if ($b[0] -eq 192 -and $b[1] -eq 168) { return $true }
    if ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) { return $true }
    if ($b[0] -eq 169 -and $b[1] -eq 254) { return $true }
    if ($b[0] -eq 0) { return $true }
    foreach ($net in $script:allowNets) { if (Test-IpInRule $s $net.Ip $net.Mask) { return $true } }
    return $false
  }
  if ($o.Equals([System.Net.IPAddress]::IPv6Loopback)) { return $true }
  if (($b[0] -band 254) -eq 252) { return $true }
  if ($b[0] -eq 254 -and ($b[1] -band 192) -eq 128) { return $true }
  return $false
}

function Test-LoopIp([string]$s) {
  $o = ConvertTo-IpObj $s
  if ($null -eq $o) { return $false }
  return $o.Equals([System.Net.IPAddress]::Loopback) -or $o.Equals([System.Net.IPAddress]::IPv6Loopback)
}

function Test-IpInRule([string]$ip, [string]$ruleIp, [object]$mask) {
  $a = ConvertTo-IpObj $ruleIp
  $b = ConvertTo-IpObj $ip
  if ($null -eq $a -or $null -eq $b) { return $false }
  if ($a.AddressFamily -ne $b.AddressFamily) { return $false }
  if ($a.Equals($b)) { return $true }
  if ($a.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
    $m = [string]$mask
    if ($m) {
      $mo = $null
      if ([System.Net.IPAddress]::TryParse($m, [ref]$mo) -and $mo.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
        $ab = $a.GetAddressBytes()
        $bb = $b.GetAddressBytes()
        $mb = $mo.GetAddressBytes()
        for ($k = 0; $k -lt 4; $k++) { if (($ab[$k] -band $mb[$k]) -ne ($bb[$k] -band $mb[$k])) { return $false } }
        return $true
      }
    }
  }
  return $false
}

function Get-SortedLogFiles([string]$dir, [string]$filter) {
  $items = New-Object System.Collections.ArrayList
  foreach ($f in @(Get-ChildItem -LiteralPath $dir -File -Filter $filter -ErrorAction SilentlyContinue)) {
    $digits = $f.Name -replace '\D', ''
    $n = [int64]0
    if ($digits) { try { $n = [int64]$digits } catch { $n = 0 } }
    [void]$items.Add([pscustomobject]@{ F = $f; N = $n; Name = $f.Name })
  }
  return @($items | Sort-Object N, Name | ForEach-Object { $_.F })
}

function Read-BytesFrom([string]$path, [int64]$offset) {
  $fs = $null
  try {
    $share = [System.IO.FileShare]([int][System.IO.FileShare]::ReadWrite -bor [int][System.IO.FileShare]::Delete)
    $fs = New-Object System.IO.FileStream($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    if ($offset -gt 0) { [void]$fs.Seek($offset, [System.IO.SeekOrigin]::Begin) }
    $ms = New-Object System.IO.MemoryStream
    $fs.CopyTo($ms)
    return ,$ms.ToArray()
  } finally {
    if ($fs) { $fs.Close() }
  }
}

function Get-LogFields([string]$path) {
  $fs = $null
  $sr = $null
  try {
    $share = [System.IO.FileShare]([int][System.IO.FileShare]::ReadWrite -bor [int][System.IO.FileShare]::Delete)
    $fs = New-Object System.IO.FileStream($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    $sr = New-Object System.IO.StreamReader($fs, (New-Object System.Text.UTF8Encoding($false)), $true)
    $found = $null
    while ($null -ne ($ln = $sr.ReadLine())) {
      if ($ln.StartsWith('#Fields:')) { $found = @($ln.Substring(8).Trim() -split '\s+') }
    }
    if ($found) { return $found }
  } catch {} finally { if ($sr) { $sr.Close() } elseif ($fs) { $fs.Close() } }
  return $null
}

$rxSensitive = New-Object -TypeName System.Text.RegularExpressions.Regex -ArgumentList @('(?i)(\.env|\.git|\.svn|\.hg|web\.config|wp-login\.php|wp-content|wp-admin|wp-config\.php|xmlrpc\.php|phpmyadmin|vendor/phpunit|cgi-bin|\.aws|\.ssh|actuator|manager/html|etc/passwd|win\.ini|\.\./|\.\.%2f|%2e%2e|%252e|union(\s|\+|%20)+select|<script|cmd\.exe|powershell|appsettings|settings\.json|credentials\.json|docker-compose|trace\.axd|elmah\.axd|id_rsa|\.htpasswd|\.pem|\.claude|service-account|site\.zip|\.sql|\.bak)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
$rxExp = New-Object -TypeName System.Text.RegularExpressions.Regex -ArgumentList @('(?i)(shared\+sub\+new|x-marker|#if\+p=|#const\+p=|[\u201C\u201D\uFF02],1\)|a"b\.aspx)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
$rxNoisePath = New-Object -TypeName System.Text.RegularExpressions.Regex -ArgumentList @('^(/apple-touch-icon.*|/favicon\.ico|/robots\.txt)$', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)

$siteDirs = @()
if (Test-Path -LiteralPath $LogRoot) {
  foreach ($d in @(Get-ChildItem -LiteralPath $LogRoot -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'W3SVC*' } | Sort-Object Name)) { $siteDirs += $d }
}

function Read-StateFile([string]$p) {
  $st = @{ cursors = @{}; alerts = @{}; blocks = (New-Object System.Collections.ArrayList); history = @{}; roll = @{} }
  $txt = Get-Content -Raw -LiteralPath $p -ErrorAction Stop
  if ([string]::IsNullOrWhiteSpace($txt)) { throw 'empty state file' }
  $raw = $txt | ConvertFrom-Json -ErrorAction Stop
  if ($raw.cursors) { foreach ($pp in $raw.cursors.PSObject.Properties) { $c = $pp.Value; $fl = @(); if ($c.fields) { $fl = @($c.fields | ForEach-Object { [string]$_ }) }; $st.cursors[$pp.Name] = @{ file = [string]$c.file; offset = [int64]$c.offset; partial = [string]$c.partial; fields = $fl } } }
  if ($raw.alerts) { foreach ($pp in $raw.alerts.PSObject.Properties) { $st.alerts[$pp.Name] = [string]$pp.Value } }
  if ($raw.blocks) { foreach ($b in @($raw.blocks)) { if ($b) { [void]$st.blocks.Add(@{ ip = [string]$b.ip; site = [string]$b.site; addedUtc = [string]$b.addedUtc; expiresUtc = [string]$b.expiresUtc; reason = [string]$b.reason; strikes = [int]$b.strikes }) } } }
  if ($raw.history) { foreach ($pp in $raw.history.PSObject.Properties) { $h = $pp.Value; $st.history[$pp.Name] = @{ lastBlockUtc = [string]$h.lastBlockUtc; count = [int]$h.count } } }
  if ($raw.roll) { foreach ($pp in $raw.roll.PSObject.Properties) { $rr = $pp.Value; $rs = @(); if ($rr.stems) { $rs = @($rr.stems | ForEach-Object { [string]$_ }) }; $rq = @(); if ($rr.sites) { $rq = @($rr.sites | ForEach-Object { [string]$_ }) }; $st.roll[$pp.Name] = @{ s = [string]$rr.s; t = [string]$rr.t; n = [int]$rr.n; c4 = [int]$rr.c4; c400 = [int]$rr.c400; susp = [int]$rr.susp; susp2xx = [int]$rr.susp2xx; exp = [int]$rr.exp; stems = $rs; sites = $rq } } }
  return $st
}

function Save-State {
  try {
    $alertCut = $nowUtc.AddMinutes(-[Math]::Max(120, $CooldownMinutes * 2))
    foreach ($k in @($state.alerts.Keys)) {
      $dt = Parse-Utc ([string]$state.alerts[$k])
      if ($null -eq $dt -or $dt -lt $alertCut) { $state.alerts.Remove($k) }
    }
    $histCut = $nowUtc.AddDays(-7)
    foreach ($k in @($state.history.Keys)) {
      $dt = Parse-Utc ([string]$state.history[$k].lastBlockUtc)
      if ($null -eq $dt -or $dt -lt $histCut) { $state.history.Remove($k) }
    }
    if ($state.roll) {
      $rollCut = $nowUtc.AddMinutes(-$RollMinutes)
      foreach ($k in @($state.roll.Keys)) {
        $dt = Parse-Utc ([string]$state.roll[$k].s)
        if ($null -eq $dt -or $dt -lt $rollCut) { $state.roll.Remove($k) }
      }
    }
    $tmp = $statePath + '.tmp'
    $json = $state | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($tmp, $json, $utf8)
    if (Test-Path -LiteralPath $statePath) {
      try { Copy-Item -LiteralPath $statePath -Destination ($statePath + '.bak') -Force -ErrorAction SilentlyContinue } catch {}
      try { [System.IO.File]::Replace($tmp, $statePath, $null) } catch { Move-Item -LiteralPath $tmp -Destination $statePath -Force }
    } else {
      Move-Item -LiteralPath $tmp -Destination $statePath -Force
    }
    return $true
  } catch {
    Write-Log ('SAVEFAIL|' + $_.Exception.Message)
    return $false
  }
}

function Add-IpDeny([string]$ip, [string]$site) {
  try {
    $mwa = Join-Path $env:windir 'System32\inetsrv\Microsoft.Web.Administration.dll'
    if (-not ('Microsoft.Web.Administration.ServerManager' -as [type]) -and (Test-Path -LiteralPath $mwa)) { [void][System.Reflection.Assembly]::LoadFrom($mwa) }
    $sm = New-Object Microsoft.Web.Administration.ServerManager
    try {
      $sec = $sm.GetApplicationHostConfiguration().GetSection('system.webServer/security/ipSecurity', $site)
      $coll = $sec.GetCollection()
      foreach ($e in @($coll)) {
        $eIp = [string]$e.GetAttributeValue('ipAddress')
        $av = $e.GetAttributeValue('allowed')
        $eAllowed = $true
        if ($null -ne $av) { $eAllowed = [bool]$av }
        if ($eAllowed) {
          if (Test-IpInRule $ip $eIp ([string]$e.GetAttributeValue('subnetMask'))) { return 'shadowed' }
        } else {
          if ($eIp -eq $ip) { return 'exists' }
        }
      }
      $ne = $coll.CreateElement('add')
      $ne.SetAttributeValue('ipAddress', $ip)
      $ne.SetAttributeValue('allowed', $false)
      [void]$coll.Add($ne)
      $sm.CommitChanges()
      return 'created'
    } finally { try { $sm.Dispose() } catch {} }
  } catch {
    Write-Log ('BLOCKERR|' + $ip + '|' + $_.Exception.Message)
    return 'fail'
  }
}

function Remove-IpDeny([string]$ip, [string]$site) {
  try {
    $mwa = Join-Path $env:windir 'System32\inetsrv\Microsoft.Web.Administration.dll'
    if (-not ('Microsoft.Web.Administration.ServerManager' -as [type]) -and (Test-Path -LiteralPath $mwa)) { [void][System.Reflection.Assembly]::LoadFrom($mwa) }
    $sm = New-Object Microsoft.Web.Administration.ServerManager
    try {
      $sec = $sm.GetApplicationHostConfiguration().GetSection('system.webServer/security/ipSecurity', $site)
      $coll = $sec.GetCollection()
      for ($i = 0; $i -lt $coll.Count; $i++) {
        $e = $coll[$i]
        if ([string]$e.GetAttributeValue('ipAddress') -eq $ip -and -not [bool]$e.GetAttributeValue('allowed')) {
          $coll.RemoveAt($i)
          $sm.CommitChanges()
          return 'removed'
        }
      }
      return 'notfound'
    } finally { try { $sm.Dispose() } catch {} }
  } catch {
    Write-Log ('UNBLOCKERR|' + $ip + '|' + $_.Exception.Message)
    return 'fail'
  }
}

function New-SiteAgg {
  return @{ n = 0; c4 = 0; c5 = 0; c50019 = 0; c400 = 0; c403503 = 0; stem5 = @{} }
}

function Get-IpRec([hashtable]$agg, [string]$ip) {
  if (-not $agg.ips.ContainsKey($ip)) {
    $agg.ips[$ip] = @{
      n = 0; c4 = 0; c400 = 0; c5 = 0; susp = 0; susp2xx = 0; exp = 0
      suspStems = (New-Object System.Collections.Generic.HashSet[string])
      c4paths = @{}; samples = @(); sites = @{}; ua = ''
    }
  }
  return $agg.ips[$ip]
}

function Read-SiteBatch([string]$site, [string]$dir, [hashtable]$state, [hashtable]$agg) {
  $processed = 0
  $files = @(Get-SortedLogFiles $dir 'u_ex*.log')
  if ($files.Count -eq 0) { return 0 }
  if (-not $agg.sites.ContainsKey($site)) { $agg.sites[$site] = New-SiteAgg }
  $sa = $agg.sites[$site]
  $cur = $null
  if ($state.cursors.ContainsKey($site)) { $cur = $state.cursors[$site] }
  if ($null -eq $cur -or -not $cur.file) {
    $newest = $files[$files.Count - 1]
    $gf = @(Get-LogFields $newest.FullName)
    if ($null -eq $gf -or $gf.Count -eq 0 -or -not $gf[0]) { $gf = @() }
    $state.cursors[$site] = @{ file = $newest.Name; offset = [int64]$newest.Length; partial = ''; fields = $gf }
    Write-Log ('INIT|' + $site + '|' + $newest.Name + '|' + $newest.Length)
    return 0
  }
  $startIdx = -1
  for ($i = 0; $i -lt $files.Count; $i++) { if ($files[$i].Name -eq $cur.file) { $startIdx = $i; break } }
  if ($startIdx -lt 0) {
    Write-Log ('GAP|' + $site + '|cursor-missing|' + [string]$cur.file)
    [void]$script:gaps.Add($site)
    $cf = @()
    if ($cur.fields) { $cf = @($cur.fields | ForEach-Object { [string]$_ }) }
    $cur = @{ file = ''; offset = [int64]0; partial = ''; fields = $cf }
    $startIdx = 0
  }
  $list = @($files[$startIdx..($files.Count - 1)])
  $lastFile = $files[$startIdx].Name
  $lastOff = [int64]$cur.offset
  $lastPartial = [string]$cur.partial
  $enc = New-Object System.Text.UTF8Encoding($false)
  $fieldsList = @()
  if ($cur.fields) { $fieldsList = @($cur.fields | ForEach-Object { [string]$_ }) }
  $warnedNoFields = $false

  foreach ($f in $list) {
    $startOff = [int64]0
    $p = ''
    if ($f.Name -eq $cur.file) { $startOff = [int64]$cur.offset; $p = [string]$cur.partial }
    if ($startOff -gt [int64]$f.Length) { $startOff = 0; $p = '' }
    if ($fieldsList.Count -eq 0) {
      $gf2 = @(Get-LogFields $f.FullName)
      if ($null -ne $gf2 -and $gf2.Count -gt 0 -and $gf2[0]) { $fieldsList = @($gf2) }
    }
    $bytes = @()
    try { $bytes = Read-BytesFrom $f.FullName $startOff } catch { Write-Log ('READFAIL|' + $site + '|' + $f.Name + '|' + $_.Exception.Message); $bytes = @() }
    $trailing = $p
    if ($bytes.Length -gt 0) {
      $text = $p + $enc.GetString($bytes)
      $lines = @()
      if ($text.EndsWith("`n")) {
        $lines = @($text.TrimEnd("`n") -split "`n")
        $trailing = ''
      } else {
        $ix = $text.LastIndexOf("`n")
        if ($ix -lt 0) { $lines = @(); $trailing = $text }
        else { $lines = @($text.Substring(0, $ix) -split "`n"); $trailing = $text.Substring($ix + 1) }
      }
      $idx = $null
      if ($fieldsList.Count -gt 0) {
        $idx = @{}
        for ($i = 0; $i -lt $fieldsList.Count; $i++) { $idx[$fieldsList[$i].ToLowerInvariant()] = $i }
      }
      foreach ($ln in $lines) {
        try {
          $line = $ln.TrimEnd("`r")
          if ($line.Length -eq 0) { continue }
          if ($line.StartsWith('#')) {
            if ($line.StartsWith('#Fields:')) {
              $names = @($line.Substring(8).Trim() -split '\s+')
              $fieldsList = @($names)
              $idx = @{}
              for ($i = 0; $i -lt $names.Count; $i++) { $idx[$names[$i].ToLowerInvariant()] = $i }
            }
            continue
          }
          if ($null -eq $idx) {
            if (-not $warnedNoFields) { Write-Log ('NOFIELDS|' + $site + '|' + $f.Name); $warnedNoFields = $true }
            continue
          }
          $p2 = $line -split ' '
          if ($p2.Length -ne $fieldsList.Count) { continue }
          $iMethod = $idx['cs-method']; $iStem = $idx['cs-uri-stem']; $iQuery = $idx['cs-uri-query']; $iCip = $idx['c-ip']; $iUa = $idx['cs(user-agent)']; $iSc = $idx['sc-status']; $iSub = $idx['sc-substatus']
          if ($null -eq $iStem -or $null -eq $iSc -or $null -eq $iCip) { continue }
          $sc = [string]$p2[$iSc]
          if ($sc -notmatch '^\d{3}$') { continue }
          $method = ''
          if ($null -ne $iMethod -and $p2.Length -gt $iMethod) { $method = [string]$p2[$iMethod] }
          $stem = [string]$p2[$iStem]
          $query = ''
          if ($null -ne $iQuery -and $p2.Length -gt $iQuery) { $query = [string]$p2[$iQuery]; if ($query -eq '-') { $query = '' } }
          $ip = Get-CanonIp ([string]$p2[$iCip])
          $ua = ''
          if ($null -ne $iUa -and $p2.Length -gt $iUa) { $ua = [string]$p2[$iUa] }
          $sub = ''
          if ($null -ne $iSub -and $p2.Length -gt $iSub) { $sub = [string]$p2[$iSub] }
          $processed = $processed + 1
          $sa.n = $sa.n + 1
          $class = $sc.Substring(0, 1)
          if ($sc -eq '403' -and $sub -eq '503') { $sa.c403503 = $sa.c403503 + 1; continue }
          $r = Get-IpRec $agg $ip
          $r.n = $r.n + 1
          if (-not $r.sites.ContainsKey($site)) { $r.sites[$site] = 0 }
          $r.sites[$site] = $r.sites[$site] + 1
          if ($ua) { $r.ua = $ua }
          $uri = $stem
          if ($query) { $uri = $stem + '?' + $query }
          $isNoise = $rxNoisePath.IsMatch($stem)
          $isTok = $false
          if ($site -eq $ApiSiteDir -and $stem -eq '/api/token/refresh' -and $sc -eq '401') { $agg.token401 = [int]$agg.token401 + 1; $isTok = $true }
          if ($class -eq '4') {
            if (-not ($isNoise -and $sc -eq '404') -and -not $isTok) {
              $r.c4 = $r.c4 + 1
              $sk = $stem.ToLowerInvariant()
              if ($sk.Length -gt 120) { $sk = $sk.Substring(0, 120) }
              if (-not $r.c4paths.ContainsKey($sk)) { $r.c4paths[$sk] = 0 }
              $r.c4paths[$sk] = $r.c4paths[$sk] + 1
              if ($sc -eq '400') { $r.c400 = $r.c400 + 1; $sa.c400 = $sa.c400 + 1 }
            }
          }
          if ($class -eq '5') {
            if ($sc -eq '500' -and $sub -eq '19') { $sa.c50019 = $sa.c50019 + 1 }
            else {
              if (-not (Test-LoopIp $ip)) {
                $sa.c5 = $sa.c5 + 1
                $sk5 = $stem.ToLowerInvariant()
                if ($sk5.Length -gt 120) { $sk5 = $sk5.Substring(0, 120) }
                if (-not $sa.stem5.ContainsKey($sk5)) { $sa.stem5[$sk5] = 0 }
                $sa.stem5[$sk5] = $sa.stem5[$sk5] + 1
                $r.c5 = $r.c5 + 1
              }
            }
          }
          $isSens = $false
          if ($rxSensitive.IsMatch($stem)) {
            if (-not ($site -eq $UiSiteDir -and $stem.ToLowerInvariant() -eq '/appsettings.json')) { $isSens = $true }
          }
          if ($isSens -and -not $sc.StartsWith('3')) {
            $r.susp = $r.susp + 1
            $sk2 = $stem.ToLowerInvariant()
            [void]$r.suspStems.Add($sk2)
            if ($sc.StartsWith('2')) { $r.susp2xx = $r.susp2xx + 1 }
          } elseif ($isSens -and $state.history.ContainsKey($ip)) {
            $r.susp = $r.susp + 1
            $sk2 = $stem.ToLowerInvariant()
            [void]$r.suspStems.Add($sk2)
          } elseif (-not $isSens -and $query -and $rxSensitive.IsMatch($query) -and ((-not $sc.StartsWith('3')) -or $state.history.ContainsKey($ip))) {
            $r.susp = $r.susp + 1
            $qk = '?' + $query.ToLowerInvariant()
            if ($qk.Length -gt 160) { $qk = $qk.Substring(0, 160) }
            [void]$r.suspStems.Add($qk)
          }
          $isExp = $false
          if ($rxExp.IsMatch($uri)) { $isExp = $true } elseif ($ua -and $rxExp.IsMatch($ua)) { $isExp = $true }
          if ($isExp) {
            $r.exp = $r.exp + 1
            if ($r.samples.Count -lt 5) {
              $sm2 = $method + ' ' + $uri + ' -> ' + $sc
              if ($sm2.Length -gt 300) { $sm2 = $sm2.Substring(0, 300) }
              $r.samples += $sm2
            }
          } elseif ($isSens -and $r.samples.Count -lt 5) {
            $sm3 = $method + ' ' + $uri + ' -> ' + $sc
            if ($sm3.Length -gt 300) { $sm3 = $sm3.Substring(0, 300) }
            $r.samples += $sm3
          }
        } catch { Write-Log ('LINEFAIL|' + $site + '|' + $_.Exception.Message) }
      }
    }
    $lastFile = $f.Name
    $lastOff = $startOff + [int64]$bytes.Length
    $lastPartial = $trailing
  }
  $state.cursors[$site] = @{ file = $lastFile; offset = $lastOff; partial = $lastPartial; fields = $fieldsList }
  return $processed
}

function Read-HttpErrBatch([string]$dir, [hashtable]$state, [hashtable]$agg) {
  $processed = 0
  if (-not (Test-Path -LiteralPath $dir)) { return 0 }
  $files = @(Get-SortedLogFiles $dir 'httperr*.log')
  if ($files.Count -eq 0) { return 0 }
  $siteKey = 'HTTPERR'
  $cur = $null
  if ($state.cursors.ContainsKey($siteKey)) { $cur = $state.cursors[$siteKey] }
  if ($null -eq $cur -or -not $cur.file) {
    $newest = $files[$files.Count - 1]
    $gf = @(Get-LogFields $newest.FullName)
    if ($null -eq $gf -or $gf.Count -eq 0 -or -not $gf[0]) { $gf = @() }
    $state.cursors[$siteKey] = @{ file = $newest.Name; offset = [int64]$newest.Length; partial = ''; fields = $gf }
    Write-Log ('INIT|HTTPERR|' + $newest.Name + '|' + $newest.Length)
    return 0
  }
  $startIdx = -1
  for ($i = 0; $i -lt $files.Count; $i++) { if ($files[$i].Name -eq $cur.file) { $startIdx = $i; break } }
  if ($startIdx -lt 0) {
    Write-Log ('GAP|HTTPERR|cursor-missing|' + [string]$cur.file)
    [void]$script:gaps.Add('HTTPERR')
    $cf = @()
    if ($cur.fields) { $cf = @($cur.fields | ForEach-Object { [string]$_ }) }
    $cur = @{ file = ''; offset = [int64]0; partial = ''; fields = $cf }
    $startIdx = 0
  }
  $list = @($files[$startIdx..($files.Count - 1)])
  $lastFile = $files[$startIdx].Name
  $lastOff = [int64]$cur.offset
  $lastPartial = [string]$cur.partial
  $fieldsList = @()
  if ($cur.fields) { $fieldsList = @($cur.fields | ForEach-Object { [string]$_ }) }
  $enc = New-Object System.Text.UTF8Encoding($false)
  $warnedNoFields = $false
  foreach ($f in $list) {
    $startOff = [int64]0
    $p = ''
    if ($f.Name -eq $cur.file) { $startOff = [int64]$cur.offset; $p = [string]$cur.partial }
    if ($startOff -gt [int64]$f.Length) { $startOff = 0; $p = '' }
    if ($fieldsList.Count -eq 0) {
      $gf2 = @(Get-LogFields $f.FullName)
      if ($null -ne $gf2 -and $gf2.Count -gt 0 -and $gf2[0]) { $fieldsList = @($gf2) }
    }
    $bytes = @()
    try { $bytes = Read-BytesFrom $f.FullName $startOff } catch { Write-Log ('READFAIL|HTTPERR|' + $f.Name + '|' + $_.Exception.Message); $bytes = @() }
    $trailing = $p
    if ($bytes.Length -gt 0) {
      $text = $p + $enc.GetString($bytes)
      $lines = @()
      if ($text.EndsWith("`n")) {
        $lines = @($text.TrimEnd("`n") -split "`n")
        $trailing = ''
      } else {
        $ix = $text.LastIndexOf("`n")
        if ($ix -lt 0) { $lines = @(); $trailing = $text }
        else { $lines = @($text.Substring(0, $ix) -split "`n"); $trailing = $text.Substring($ix + 1) }
      }
      $idx = $null
      if ($fieldsList.Count -gt 0) {
        $idx = @{}
        for ($i = 0; $i -lt $fieldsList.Count; $i++) { $idx[$fieldsList[$i].ToLowerInvariant()] = $i }
      }
      foreach ($ln in $lines) {
        try {
          $line = $ln.TrimEnd("`r")
          if ($line.Length -eq 0) { continue }
          if ($line.StartsWith('#')) {
            if ($line.StartsWith('#Fields:')) {
              $names = @($line.Substring(8).Trim() -split '\s+')
              $fieldsList = @($names)
              $idx = @{}
              for ($i = 0; $i -lt $names.Count; $i++) { $idx[$names[$i].ToLowerInvariant()] = $i }
            }
            continue
          }
          if ($null -eq $idx) {
            if (-not $warnedNoFields) { Write-Log ('NOFIELDS|HTTPERR|' + $f.Name); $warnedNoFields = $true }
            continue
          }
          $p2 = $line -split ' '
          if ($p2.Length -ne $fieldsList.Count) { continue }
          $iCip = $idx['c-ip']; $iUri = $idx['cs-uri']; $iMeth = $idx['cs-method']; $iSc = $idx['sc-status']
          if ($null -eq $iCip -or $null -eq $iUri -or $null -eq $iSc) { continue }
          $ip = Get-CanonIp ([string]$p2[$iCip])
          $uri = [string]$p2[$iUri]
          $meth = ''
          if ($null -ne $iMeth -and $p2.Length -gt $iMeth) { $meth = [string]$p2[$iMeth] }
          $sc = [string]$p2[$iSc]
          if ($sc -notmatch '^\d{3}$') { continue }
          if ($ip -eq '-' -or $sc -eq '-') { continue }
          $processed = $processed + 1
          $stem = $uri
          $qry = ''
          $qix = $stem.IndexOf('?')
          if ($qix -ge 0) { $qry = $stem.Substring($qix + 1); $stem = $stem.Substring(0, $qix) }
          $r = Get-IpRec $agg $ip
          $r.n = $r.n + 1
          if (-not $r.sites.ContainsKey($siteKey)) { $r.sites[$siteKey] = 0 }
          $r.sites[$siteKey] = $r.sites[$siteKey] + 1
          if ($rxExp.IsMatch($uri)) {
            $r.exp = $r.exp + 1
            if ($r.samples.Count -lt 5) { $s = $meth + ' ' + $uri; if ($s.Length -gt 300) { $s = $s.Substring(0, 300) }; $r.samples += ($s + ' -> ' + $sc) }
          }
          if ($stem -ne '-' -and $rxSensitive.IsMatch($stem) -and ((-not $sc.StartsWith('3')) -or $state.history.ContainsKey($ip))) {
            $r.susp = $r.susp + 1
            [void]$r.suspStems.Add($stem.ToLowerInvariant())
            if ($sc.StartsWith('2')) { $r.susp2xx = $r.susp2xx + 1 }
            if ($r.samples.Count -lt 5) { $s = $meth + ' ' + $stem + ' -> ' + $sc; if ($s.Length -gt 300) { $s = $s.Substring(0, 300) }; $r.samples += $s }
          } elseif ($qry -and $rxSensitive.IsMatch($qry) -and ((-not $sc.StartsWith('3')) -or $state.history.ContainsKey($ip))) {
            $r.susp = $r.susp + 1
            $qk = '?' + $qry.ToLowerInvariant()
            if ($qk.Length -gt 160) { $qk = $qk.Substring(0, 160) }
            [void]$r.suspStems.Add($qk)
          }
          if ($sc.StartsWith('4')) {
            $r.c4 = $r.c4 + 1
            $sk = $stem.ToLowerInvariant()
            if ($sk.Length -gt 120) { $sk = $sk.Substring(0, 120) }
            if (-not $r.c4paths.ContainsKey($sk)) { $r.c4paths[$sk] = 0 }
            $r.c4paths[$sk] = $r.c4paths[$sk] + 1
            if ($sc -eq '400') { $r.c400 = $r.c400 + 1 }
          }
        } catch { Write-Log ('LINEFAIL|HTTPERR|' + $_.Exception.Message) }
      }
    }
    $lastFile = $f.Name
    $lastOff = $startOff + [int64]$bytes.Length
    $lastPartial = $trailing
  }
  $state.cursors[$siteKey] = @{ file = $lastFile; offset = $lastOff; partial = $lastPartial; fields = $fieldsList }
  return $processed
}

function Format-IpEvidence($r) {
  $out = New-Object System.Collections.Generic.List[string]
  if ($r.suspStems.Count -gt 0) { $out.Add('sensitive paths: ' + (@($r.suspStems | Select-Object -First 8) -join ', ')) }
  if ($r.c4paths.Count -gt 0) {
    $top = @($r.c4paths.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 5 | ForEach-Object { $_.Key + ' x' + $_.Value })
    $out.Add('top 4xx paths: ' + ($top -join '; '))
  }
  if ($r.samples.Count -gt 0) {
    $out.Add('samples:')
    foreach ($s in @($r.samples)) { $out.Add('  ' + [string]$s) }
  }
  return ($out -join "`r`n")
}

$state = @{ cursors = @{}; alerts = @{}; blocks = (New-Object System.Collections.ArrayList); history = @{}; roll = @{} }
$stateOk = $true
if (Test-Path -LiteralPath $statePath) {
  try { $state = Read-StateFile $statePath } catch { $stateOk = $false; Write-Log ('STATEFAIL|' + $_.Exception.Message) }
}
if (-not $stateOk) {
  $bad = $statePath + '.corrupt-' + $nowUtc.ToString('yyyyMMdd-HHmmss')
  try { Move-Item -LiteralPath $statePath -Destination $bad -Force } catch {}
  $state = @{ cursors = @{}; alerts = @{}; blocks = (New-Object System.Collections.ArrayList); history = @{}; roll = @{} }
  $bak = $statePath + '.bak'
  if (Test-Path -LiteralPath $bak) {
    try { $state = Read-StateFile $bak; $stateOk = $true; Write-Log ('STATE_RESTORED|bak') } catch { Write-Log ('STATEBAKFAIL|' + $_.Exception.Message) }
  }
}
if (-not $stateOk) {
  Write-Log 'FATAL|state-unreadable'
  Queue-Message '[IISWATCH] watcher STOPPED - state unreadable' 'state.json failed to parse and no valid state.json.bak exists. No config changes were made. Inspect ' + $StateDir + ' for state.json.corrupt-* files.'
  Send-Digest | Out-Null
  try { $mutex.ReleaseMutex() } catch {}
  try { $mutex.Dispose() } catch {}
  exit 1
}

$rc = 0
$totalLines = 0
try {
  Write-Log ('START|v' + $ver + '|enableBlocks=' + [bool]$EnableBlocks.IsPresent + '|state=' + $statePath)
  if ($EnableBlocks -and -not $BlockSite) { throw 'BlockSite is required with -EnableBlocks: the IIS site name whose ipSecurity collection receives the denies' }
  $agg = @{ sites = @{}; ips = @{}; token401 = 0 }

  $sweepChanged = $false
  if ($state.blocks.Count -gt 0) {
    $keep = New-Object System.Collections.ArrayList
    foreach ($b in @($state.blocks)) {
      $exp = Parse-Utc ([string]$b.expiresUtc)
      $isExpired = ($null -eq $exp) -or ($exp -le $nowUtc)
      if ($isExpired) {
        $res = Remove-IpDeny ([string]$b.ip) ([string]$b.site)
        if ($res -eq 'fail') { [void]$keep.Add($b); Write-Log ('UNBLOCKFAIL|' + $b.ip) }
        else {
          $sweepChanged = $true
          if ($res -eq 'removed') {
            Write-Log ('UNBLOCK|' + $b.ip + '|expired')
            Queue-Message ('[IISWATCH] UNBLOCKED ' + $b.ip) ("Block expired and was removed.`r`nIP: " + $b.ip + "`r`nSite: " + $b.site + "`r`nBlocked: " + $b.addedUtc + "`r`nReason: " + $b.reason)
          } else { Write-Log ('UNBLOCKMISSING|' + $b.ip) }
        }
      } else { [void]$keep.Add($b) }
    }
    $state.blocks = $keep
    if ($sweepChanged) { if (-not (Save-State)) { $rc = 1 } }
  }

  foreach ($d in $siteDirs) { $totalLines += Read-SiteBatch $d.Name $d.FullName $state $agg }
  $totalLines += Read-HttpErrBatch $HttpErrDir $state $agg

  $nowIso = $nowUtc.ToString('o')
  $rollCut = $nowUtc.AddMinutes(-$RollMinutes)
  foreach ($rip in @($agg.ips.Keys)) {
    $rr2 = $agg.ips[$rip]
    $prv = $null
    if ($state.roll.ContainsKey([string]$rip)) { $prv = $state.roll[[string]$rip] }
    if ($null -ne $prv) {
      $ps = Parse-Utc ([string]$prv.s)
      if ($ps -and $ps -ge $rollCut) {
        $rr2.n = [int]$rr2.n + [int]$prv.n
        $rr2.c4 = [int]$rr2.c4 + [int]$prv.c4
        $rr2.c400 = [int]$rr2.c400 + [int]$prv.c400
        $rr2.susp = [int]$rr2.susp + [int]$prv.susp
        $rr2.susp2xx = [int]$rr2.susp2xx + [int]$prv.susp2xx
        $rr2.exp = [int]$rr2.exp + [int]$prv.exp
        foreach ($pst in @($prv.stems)) { [void]$rr2.suspStems.Add([string]$pst) }
        foreach ($psl in @($prv.sites)) { if (-not $rr2.sites.ContainsKey([string]$psl)) { $rr2.sites[[string]$psl] = 0 } }
        $state.roll[[string]$rip] = @{ s = [string]$prv.s; t = $nowIso; n = [int]$rr2.n; c4 = [int]$rr2.c4; c400 = [int]$rr2.c400; susp = [int]$rr2.susp; susp2xx = [int]$rr2.susp2xx; exp = [int]$rr2.exp; stems = @($rr2.suspStems); sites = @($rr2.sites.Keys) }
        continue
      }
    }
    $state.roll[[string]$rip] = @{ s = $nowIso; t = $nowIso; n = [int]$rr2.n; c4 = [int]$rr2.c4; c400 = [int]$rr2.c400; susp = [int]$rr2.susp; susp2xx = [int]$rr2.susp2xx; exp = [int]$rr2.exp; stems = @($rr2.suspStems); sites = @($rr2.sites.Keys) }
  }
  foreach ($g in @($script:gaps)) {
    [void](Send-Alert ('gap|' + $g) ('[IISWATCH] log gap on ' + $g) ("The cursor file for " + $g + " disappeared. Reading from the oldest available log file; rows may repeat, none skipped silently.`r`nTime: " + $nowIso))
  }

  foreach ($site in @($agg.sites.Keys)) {
    $sa = $agg.sites[$site]
    $label = $siteNames[$site]
    if (-not $label) { $label = $site }
    if ($sa.c50019 -gt 0) {
      $subj = '[IISWATCH] 500.19 x' + $sa.c50019 + ' on ' + $label
      $body = "500.19 config errors seen in the latest batch.`r`nSite: " + $label + "`r`nCount: " + $sa.c50019 + "`r`nWindow results: " + $nowIso + "`r`nThis is an IIS config error (web.config/applicationHost.config), not an app exception."
      [void](Send-Alert ('50019|' + $site) $subj $body)
    }
    $fiveThresh = 3
    if ($site -ne $MainSiteDir) { $fiveThresh = 1 }
    if ($sa.c5 -ge $fiveThresh) {
      $top5 = @($sa.stem5.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 5 | ForEach-Object { $_.Key + ' x' + $_.Value })
      $subj = '[IISWATCH] 5xx x' + $sa.c5 + ' on ' + $label
      $body = "5xx responses seen in the latest batch.`r`nSite: " + $label + "`r`nCount: " + $sa.c5 + "`r`nTop 5xx paths: " + ($top5 -join '; ') + "`r`nTime: " + $nowIso
      [void](Send-Alert ('5xx|' + $site) $subj $body)
    }
  }

  if ([int]$agg.token401 -ge 5) {
    $subj = '[IISWATCH] token refresh 401 x' + [int]$agg.token401
    $body = "GET /api/token/refresh returned 401 in the latest batch.`r`nCount: " + [int]$agg.token401 + "`r`nTime: " + $nowIso
    [void](Send-Alert 'token401' $subj $body)
  }

  $cands = New-Object System.Collections.ArrayList
  $blockedNow = @{}
  foreach ($b in @($state.blocks)) { $blockedNow[[string]$b.ip] = $true }
  foreach ($ip in @($agg.ips.Keys)) {
    $r = $agg.ips[$ip]
    $expHit = $r.exp -gt 0
    $isBlocked = $blockedNow.ContainsKey([string]$ip)
    if (-not $isBlocked -and $expHit) {
      $subj = '[IISWATCH] exploit probe x' + $r.exp + ' from ' + $ip
      $body = "Exploit-shaped request(s) observed.`r`nIP: " + $ip + "`r`nHits: " + $r.exp + "`r`nTime: " + $nowIso + "`r`n" + (Format-IpEvidence $r)
      [void](Send-Alert ('exp|' + $ip) $subj $body)
    }
    if (-not $isBlocked -and -not $expHit) {
      if ($r.susp2xx -gt 0) {
        $subj = '[IISWATCH] sensitive path 2xx from ' + $ip
        $body = "A suspicious path returned a 2xx response.`r`nIP: " + $ip + "`r`nHits: " + $r.susp2xx + "`r`nTime: " + $nowIso + "`r`n" + (Format-IpEvidence $r)
        [void](Send-Alert ('s2xx|' + $ip) $subj $body)
      }
      if ($r.suspStems.Count -ge 3) {
        $subj = '[IISWATCH] ' + $ip + ' hit ' + $r.suspStems.Count + ' sensitive paths'
        $body = "One IP probed multiple sensitive paths.`r`nIP: " + $ip + "`r`nDistinct sensitive paths: " + $r.suspStems.Count + "`r`nTime: " + $nowIso + "`r`n" + (Format-IpEvidence $r)
        [void](Send-Alert ('susp3|' + $ip) $subj $body)
      }
      if ($r.susp -ge 20) {
        $subj = '[IISWATCH] ' + $ip + ' made ' + $r.susp + ' sensitive requests'
        $body = "Sensitive-path request volume from one IP.`r`nIP: " + $ip + "`r`nCount: " + $r.susp + "`r`nTime: " + $nowIso + "`r`n" + (Format-IpEvidence $r)
        [void](Send-Alert ('suspmany|' + $ip) $subj $body)
      }
      if ($r.c400 -ge 20) {
        $subj = '[IISWATCH] ' + $ip + ' sent ' + $r.c400 + ' 400s'
        $body = "Malformed request flood from one IP.`r`nIP: " + $ip + "`r`n400 count: " + $r.c400 + "`r`nTime: " + $nowIso + "`r`n" + (Format-IpEvidence $r)
        [void](Send-Alert ('f400|' + $ip) $subj $body)
      }
      if ($r.c4 -ge 30) {
        $subj = '[IISWATCH] ' + $ip + ' sent ' + $r.c4 + ' 4xx'
        $body = "4xx flood from one IP.`r`nIP: " + $ip + "`r`n4xx count: " + $r.c4 + "`r`nTime: " + $nowIso + "`r`n" + (Format-IpEvidence $r)
        [void](Send-Alert ('f4xx|' + $ip) $subj $body)
      }
    }
    $qual = $false
    $reason = ''
    if (-not (Test-AllowIp $ip) -and ($r.sites.ContainsKey($MainSiteDir) -or $r.sites.ContainsKey('HTTPERR'))) {
      if ($r.exp -gt 0) { $qual = $true; $reason = 'exploit probe x' + $r.exp }
      elseif ($r.susp2xx -gt 0) { $qual = $true; $reason = 'sensitive path 2xx' }
      elseif ($r.c400 -ge 20) { $qual = $true; $reason = '400 flood x' + $r.c400 }
      elseif ($r.c4 -ge 100) { $qual = $true; $reason = '4xx flood x' + $r.c4 }
      elseif ($r.suspStems.Count -ge 3 -and $r.c4 -ge 30) { $qual = $true; $reason = 'sensitive paths x' + $r.suspStems.Count }
      elseif ($state.history.ContainsKey($ip) -and $r.suspStems.Count -ge 3) { $qual = $true; $reason = 'returner probes x' + $r.suspStems.Count }
    }
    if ($qual) { [void]$cands.Add(@{ ip = $ip; reason = $reason; rec = $r }) }
  }

  foreach ($c in $cands) {
    $ip = [string]$c.ip
    $reason = [string]$c.reason
    $r = $c.rec
    $exists = $false
    foreach ($b in @($state.blocks)) { if ([string]$b.ip -eq $ip) { $exists = $true } }
    if ($exists) { continue }
    $body = "IP: " + $ip + "`r`nReason: " + $reason + "`r`nSite: " + $BlockSite + "`r`nTime: " + $nowIso + "`r`n" + (Format-IpEvidence $r)
    if (-not $EnableBlocks) {
      [void](Send-Alert ('wouldblock|' + $ip) ('[IISWATCH] WOULD BLOCK ' + $ip + ' - ' + $reason) ($body + "`r`nMode: dry-run (EnableBlocks not set)"))
      continue
    }
    $strikes = 1
    if ($state.history.ContainsKey($ip)) {
      $h = $state.history[$ip]
      $ldt = Parse-Utc ([string]$h.lastBlockUtc)
      if ($ldt -and (($nowUtc - $ldt).TotalHours -le 336)) { $strikes = [int]$h.count + 1 }
    }
    $ttlD = [double]$BlockMinutes * [math]::Pow(4, [math]::Min($strikes - 1, 10))
    if ($ttlD -gt $BlockMaxMinutes) { $ttlD = [double]$BlockMaxMinutes }
    $ttl = [int]$ttlD
    if ($ttl -lt 1) { $ttl = 1 }
    $exp = $nowUtc.AddMinutes($ttl)
    $newBlock = @{ ip = $ip; site = $BlockSite; addedUtc = $nowIso; expiresUtc = $exp.ToString('o'); reason = $reason; strikes = $strikes }
    $bi = $state.blocks.Add($newBlock)
    if (-not (Save-State)) { $state.blocks.RemoveAt($bi); Write-Log ('BLOCKABORT|savefail|' + $ip); continue }
    $res = Add-IpDeny $ip $BlockSite
    if ($res -eq 'created') {
      $state.history[$ip] = @{ lastBlockUtc = $nowIso; count = $strikes }
      if (-not (Save-State)) { Write-Log ('BLOCKSAVEWARN|' + $ip); $rc = 1 }
      Write-Log ('BLOCK|' + $ip + '|' + $ttl + 'm|' + $reason)
      Queue-Message ('[IISWATCH] BLOCKED ' + $ip + ' for ' + $ttl + 'm - ' + $reason) ($body + "`r`nExpires (UTC): " + $exp.ToString('o') + "`r`nExpires (local): " + $exp.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss') + "`r`nStrikes: " + $strikes + "`r`nUnblock is automatic at expiry; state: " + $statePath)
    } else {
      $state.blocks.RemoveAt($bi)
      Save-State | Out-Null
      if ($res -eq 'exists') { Write-Log ('BLOCKEXISTS|' + $ip) }
      elseif ($res -eq 'shadowed') { Write-Log ('BLOCKSHADOW|' + $ip) }
      else {
        Write-Log ('BLOCKFAIL|' + $ip + '|' + $reason)
        [void](Send-Alert ('blockfail|' + $ip) ('[IISWATCH] BLOCK FAILED ' + $ip + ' - ' + $reason) $body)
      }
    }
  }

  if ($agg.sites.Count -eq 0) {
    Write-Log 'NOLOGS|no W3SVC dirs found under LogRoot'
    [void](Send-Alert 'nologs' '[IISWATCH] no W3SVC log dirs found' ('LogRoot: ' + $LogRoot + "`r`nHTTPERR: " + $HttpErrDir + "`r`nTime: " + $nowIso))
  }
  if (-not (Save-State)) { $rc = 1 }
  $mailOk = Send-Digest
  if (-not $mailOk) {
    foreach ($k in @($script:alertKeysThisRun)) { if ($state.alerts.ContainsKey($k)) { $state.alerts.Remove($k) } }
    if (-not (Save-State)) { $rc = 1 }
    $rc = 1
  }
  Write-Log ('DONE|lines=' + $totalLines + '|alerts=' + $script:alertsSent + '|blocks=' + $state.blocks.Count)
  try { [System.IO.File]::WriteAllText((Join-Path $StateDir 'last-run.txt'), ($nowIso + ' rc=' + $rc + ' lines=' + $totalLines + ' alerts=' + $script:alertsSent + ' blocks=' + $state.blocks.Count + "`r`n"), $utf8) } catch {}
} catch {
  Write-Log ('FATAL|' + $_.Exception.Message)
  $rc = 1
  try { Save-State | Out-Null } catch {}
} finally {
  try { $mutex.ReleaseMutex() } catch {}
  try { $mutex.Dispose() } catch {}
}
exit $rc
