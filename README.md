# IIS Scanner Auto-Blocker

A scheduled PowerShell watcher that reads an IIS server's own W3C and HTTPERR logs every five minutes, decides which scanner addresses get blocked, writes expiring denies into one site's `ipSecurity` collection, and removes every deny when it expires. One script, no agent, no database, no web application firewall.

This is the public, generalized build of a watcher that has run on a production IIS host since December 2026. The Field Note describing four versions of tuning against a live scanner is at <https://pshumov.dev/blog/iis-scanner-auto-blocker/>.

## What it does

- Reads only the bytes appended to each site's log since the last run, using a byte-offset cursor per site plus one for HTTPERR (the HTTP stack's reject log, so port-80 probes that never reach a site log still count).
- Evaluates a small rule set per five-minute batch and merges each address into a rolling 60-minute window before deciding anything, so a burst split across two runs by a log flush still qualifies.
- Flags exploit-shaped requests, 2xx responses on sensitive paths, 4xx floods, 400 floods, 5xx bursts, any `500.19`, and a batch-level token-refresh 401 count on an API site.
- Blocks qualifying external addresses at the site level through `Microsoft.Web.Administration` with a strike ladder: 240 minutes first, multiplied by four per repeat, capped at 7 days. Addresses already in the block history that come back probing sensitive paths get a `returner probes` block even when the responses were 3xx redirects.
- Saves the block record to state before committing the deny, never adopts an administrator's deny or an address covered by an allow entry, suppresses the allowlist `403.503` status on every site so a deny never re-qualifies itself, and fails closed on unreadable state.
- Sends at most one digest mail per run with a per-key 60-minute cooldown. With `-NoEmail` the digests are written to a `StateDir\outbox` folder instead.
- A companion dead-man script mails when the last-run marker goes stale, so a silently dead watcher is louder than a quiet one.

Blocking is off by default. Without `-EnableBlocks` the watcher runs report-only and logs `WOULD BLOCK` lines instead of touching IIS.

## Files

| File | Purpose |
|---|---|
| `IisWatch.ps1` | The watcher. PowerShell 5.1 compatible. |
| `IisWatchCheck.ps1` | Read-only health probe: run counts, last alerts, cursors, active blocks, task state, the live deny list. |
| `IisWatchDeadman.ps1` | Dead-man: mails when `last-run.txt` is older than the stale window. |
| `tests/` | Six fixture suites, 85 checks. `run-all.ps1` runs them all. |

## Requirements

- A Windows host with IIS and the W3C log format enabled on the sites you want to watch. The watcher needs no IIS module until `-EnableBlocks` is set; blocking uses `Microsoft.Web.Administration`, which ships with IIS.
- Windows PowerShell 5.1 (what the scheduled task runs under). The log parsing and state machine also run under PowerShell 7 on Linux and macOS, which is how the test suites run in CI.
- An SMTP relay if you want the digest mail. Otherwise use `-NoEmail` and read the outbox.

## Quick start

1. Copy the three scripts to the host, for example under `C:\ProgramData\IisWatch\`. Lock the script and state directory to SYSTEM and Administrators if the host is shared.
2. Run report-only first and read the log:

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\IisWatch.ps1 -NoEmail -MailTo ops@example.com -MailFrom watcher@example.com -SmtpServer smtp.example.com
   ```

   The first run seeds every cursor at the end of the current log and processes nothing. Every later run reads what was appended. Run it for a week or two before you consider enabling blocks.
3. Register the scheduled task. The watcher takes a mutex, so overlapping instances exit with `SKIP|mutex-busy`; `MultipleInstances IgnoreNew` keeps the scheduler from queueing them.

   ```powershell
   $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\IisWatch\IisWatch.ps1 -NoEmail -StateDir C:\ProgramData\IisWatch'
   $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5)
   $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 4)
   Register-ScheduledTask -TaskName 'IIS Watch' -Action $action -Trigger $trigger -Settings $settings -User 'SYSTEM' -RunLevel Highest
   ```

4. When the report-only period looks sane, add `-EnableBlocks -BlockSite 'Your Site Name'` to the task arguments. `BlockSite` is the IIS site name whose `ipSecurity` collection receives the denies. It is required with `-EnableBlocks` and the deny is written at that one site's location, never at server scope.
5. Register the dead-man as a second task on a 30-minute repetition:

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\IisWatchDeadman.ps1 -MailTo ops@example.com -MailFrom watcher@example.com -SmtpServer smtp.example.com
   ```

6. Check it with the probe: `.\IisWatchCheck.ps1 -TaskName 'IIS Watch' -BlockSite 'Your Site Name'`. A healthy read has START and DONE counts equal, every failure counter at zero, `lastResult` 0, cursors on today's log file, and a deny list that matches the blocks in `state.json`.

## Parameters

| Parameter | Default | Notes |
|---|---|---|
| `-LogRoot` | `C:\inetpub\logs\LogFiles` | Every `W3SVC*` subdirectory is read as a site. |
| `-StateDir` | `C:\ProgramData\IisWatch` | `state.json`, `state.json.bak`, `logs\`, `outbox\`, `last-run.txt`. |
| `-HttpErrDir` | `%SystemRoot%\System32\LogFiles\HTTPERR` | Pass it explicitly when the default is wrong. |
| `-MainSiteDir` | `W3SVC1` | The public site: 5xx threshold 3 (other sites use 1), and the only site whose traffic qualifies an address for a block (HTTPERR rows also qualify). |
| `-ApiSiteDir` | `W3SVC2` | The site whose `/api/token/refresh` 401s are counted per batch. |
| `-UiSiteDir` | `W3SVC3` | The site where `/appsettings.json` is a public client config and not a sensitive path. |
| `-SiteLabels` | directory names | `@{ 'W3SVC1' = 'Portal' }` puts friendly names in alert subjects. |
| `-AllowCidr` | none | Extra ranges treated as internal for blocking, for example `10.0.0.0/8` is built in; add your own `203.0.113.0/24`-style ranges here. Addresses in these ranges are never blocked. They still raise alerts. |
| `-BlockMinutes` | 60 | First block length. The production host runs with 240. |
| `-BlockMaxMinutes` | 10080 | Cap. |
| `-CooldownMinutes` | 60 | Per alert key. |
| `-RollMinutes` | 60 | Rolling window length, minimum 5. |
| `-EnableBlocks` | off | Without it the watcher is report-only. |
| `-BlockSite` | none | Required with `-EnableBlocks`. |
| `-NoEmail` | off | Writes digests to `StateDir\outbox` instead of sending. |
| `-MailTo`, `-MailFrom`, `-SmtpServer` | none | Required unless `-NoEmail`. |

## Rules

Alerts, per batch and per merged window: any `500.19`; a 5xx burst (3 on the main site, 1 elsewhere); an exploit-signature hit on the URI or user agent; a 2xx on a sensitive path; 3 or more distinct sensitive paths per address; 20 or more sensitive requests; 20 or more 400s; 30 or more 4xx per address; 5 or more token-refresh 401s on the API site in one batch. The allowlist `403.503` is dropped before counting on every site, and favicon, `apple-touch-icon` and `robots.txt` 404s are exempt.

Block qualifiers, for external addresses seen on the main site or in HTTPERR: an exploit-signature hit, a sensitive-path 2xx, 20 or more 400s, 100 or more 4xx, or 3 distinct sensitive stems with 30 or more 4xx. For an address already in `history`, 3xx responses on sensitive paths also count, and 3 distinct stems block it with the reason `returner probes`. Internal, loopback, link-local and `-AllowCidr` addresses never qualify for a block.

## State

`state.json` holds `cursors` (file, offset, trailing partial line, field map per site), `alerts` (last queue time per key), `blocks` (active denies with expiry and strike), `history` (last block time and count per address) and `roll` (the rolling window per address). A file that fails to parse is quarantined as `state.json.corrupt-*`, the `.bak` is tried, and if both fail the run exits 1 with no configuration change. State writes are a temp file, a backup copy, then a replace.

## Tests

```powershell
pwsh -NoProfile -File tests/run-all.ps1
```

Last result: 85 of 85 checks pass across 6 suites (PowerShell 7.7 on Linux). The same suites pass under Windows PowerShell 5.1, which is the runtime the production task uses. The fixtures build synthetic W3C and HTTPERR logs with documentation addresses and run the watcher in report-only mode, so they need no IIS. CI runs them on `windows-latest` and `ubuntu-latest`.

## Differences from the host it runs on

The production watcher is pinned to one estate. This build generalizes those pins into parameters: the site roles (`-MainSiteDir`, `-ApiSiteDir`, `-UiSiteDir`), the display labels (`-SiteLabels`), the mail settings, the state directory and the block site. The internal address ranges that never qualify for a block are the RFC 1918, loopback, link-local and unique-local ranges plus whatever you pass in `-AllowCidr`; the production host's own range is not in this file. The exploit signature matches payload shapes in the URI and a small set of user-agent tokens; add your own tokens to the `$rxExp` pattern if you have them. One behavior fix landed during the port: `ConvertFrom-Json` under PowerShell 7 turns ISO timestamps into `DateTime` values that `ConvertTo-Json` renders in local culture, so `Parse-Utc` now treats a timestamp with no kind as UTC. The watcher only ever writes UTC.

## Known limits

- The HTTP stack rejects malformed URLs with a 400 before the site-level deny runs, so for that traffic the deny changes nothing. The deny stays because it still catches well-formed requests. `403.503` after a block is the status that proves the deny is answering; a 400 does not.
- A few requests land between the state save and the configuration commit. The order is kept because the reverse risks a live deny with no expiry.
- `Save-State` prunes `history` entries older than 7 days and the longest block is 7 days, so an address that returns after a 7-day block is treated as fresh. The strike compare in the script looks back further than the retained history does; the effective strike memory is about a week.
- Alert cooldowns mean that silence right after a deploy proves nothing until the cooldown would have lapsed.
- `-BlockSite` and `-MainSiteDir` should normally name the same site: traffic on the main site is what qualifies an address for a block, and the deny is written at the block site.
- `-AllowCidr` entries that are not a valid `a.b.c.d/n` are ignored without a log line. Check the parameter after a deploy by reading the `START` line and the first run's output.
- A fresh address whose probes only ever draw 3xx redirects is not counted in the sensitive-path rules until one of its requests draws a 2xx or a 4xx. Only addresses already in `history` have their 3xx counted.

## License

MIT. Not affiliated with Microsoft. Behavior of the IIS configuration APIs can change between versions; verify on a non-production host first.
