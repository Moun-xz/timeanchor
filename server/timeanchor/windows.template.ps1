$ErrorActionPreference = 'Stop'
$dir = 'C:\Program Files\TimeAnchorCloud'
$task = 'TimeAnchorCloud'
$cfg = 'C:\caddy\Caddyfile'
$exe = 'C:\caddy\caddy.exe'
$node = @('C:\Program Files\MounLabAccount\node.exe','C:\Program Files\nodejs\node.exe') | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (!$node) { throw 'Node 22.13+ required. No changes made.' }
& $node -e "require('node:sqlite');console.log(process.version)"
if ($LASTEXITCODE) {throw 'Missing SQLite support. No changes made.'}
if ((Test-Path -LiteralPath $dir) -or (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue) -or (Get-NetTCPConnection -State Listen -LocalPort 4391 -ErrorAction SilentlyContinue)) {throw 'Conflict. No changes made.'}
$old = [IO.File]::ReadAllText($cfg)
$site = [regex]'(?m)^mounlab\.cn\s*\{[ \t]*\r?$'
if ($site.Matches($old).Count -ne 1 -or !$old.Contains('C:\www\mounlab') -or $old.Contains('/timeanchor')) {throw 'Unexpected site config. No changes made.'}
$utf = New-Object Text.UTF8Encoding($false)
New-Item -ItemType Directory -Path $dir | Out-Null
& icacls.exe $dir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-19:(OI)(CI)RX' | Out-Null
if ($LASTEXITCODE) {throw 'ACL failed'}
New-Item -ItemType Directory -Path "$dir\data" | Out-Null
& icacls.exe "$dir\data" /grant '*S-1-5-19:(OI)(CI)M' | Out-Null
if ($LASTEXITCODE) {throw 'Data ACL failed'}
$backup = 'C:\caddy\Caddyfile.before-timeanchor-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
Copy-Item -LiteralPath $cfg -Destination $backup
$code = '__SOURCE__'
$compressed=New-Object IO.MemoryStream(,[Convert]::FromBase64String($code))
$stream=New-Object IO.Compression.GZipStream($compressed,[IO.Compression.CompressionMode]::Decompress)
$bin=[IO.File]::Create("$dir\service.mjs")
try { $stream.CopyTo($bin) } finally { $bin.Dispose(); $stream.Dispose(); $compressed.Dispose() }
if ((Get-FileHash -LiteralPath "$dir\service.mjs").Hash -ne '__HASH__') { throw 'Code verification failed' }
Copy-Item -LiteralPath $node -Destination "$dir\node.exe"
if(Test-Path (Join-Path (Split-Path $node) 'LICENSE')){Copy-Item -LiteralPath (Join-Path (Split-Path $node) 'LICENSE') -Destination "$dir\LICENSE"}
$route = "mounlab.cn {`n`thandle /timeanchor/* {`n`t`treverse_proxy 127.0.0.1:4391`n`t}"
$new=$site.Replace($old,$route,1)
$candidate=$backup+'.staged'
[IO.File]::WriteAllText($candidate,$new,$utf)
& $exe validate --config $candidate --adapter caddyfile
if ($LASTEXITCODE){ throw 'Invalid config. Website unchanged.' }
$action = New-ScheduledTaskAction -Execute "$dir\node.exe" -Argument 'service.mjs' -WorkingDirectory $dir
$principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-19' -LogonType ServiceAccount -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) -StartWhenAvailable
$changed=$false
try {
  Register-ScheduledTask -TaskName $task -Action $action -Principal $principal -Settings $settings -Trigger (New-ScheduledTaskTrigger -AtStartup) | Out-Null
  Start-ScheduledTask -TaskName $task
  Start-Sleep -Seconds 3
  $health=Invoke-RestMethod 'http://127.0.0.1:4391/timeanchor/v1/health' -TimeoutSec 6
  if($health.service -ne 'timeanchor') {throw 'Loopback check failed'}
  if([IO.File]::ReadAllText($cfg) -cne $old){throw 'Concurrent site configuration change'}
  [IO.File]::WriteAllText($cfg,$new,$utf)
  $changed=$true
  & $exe reload --config $cfg --adapter caddyfile
  if ($LASTEXITCODE){throw 'Reload failed'}
  $ok=& curl.exe --fail --silent --show-error --max-time 10 --resolve mounlab.cn:443:127.0.0.1 https://mounlab.cn/timeanchor/v1/health
  if ($LASTEXITCODE -or ($ok|ConvertFrom-Json).service -ne 'timeanchor') {throw 'HTTPS check failed'}
  & curl.exe -fsS --max-time 10 --resolve mounlab.cn:443:127.0.0.1 https://mounlab.cn/ -o NUL
  if ($LASTEXITCODE){throw 'Home page check failed'}
  "OK $ok"
} catch {
  if ($changed -and [IO.File]::ReadAllText($cfg) -ceq $new) {
    Copy-Item -LiteralPath $backup -Destination $cfg -Force
    & $exe reload --config $cfg --adapter caddyfile
  }
  Stop-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
  Disable-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue | Out-Null
  throw
}
