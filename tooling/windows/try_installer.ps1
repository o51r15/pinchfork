# Installs Pinchfork on this machine, uses it, installs it again over itself and removes it.
# Only for machines that are thrown away afterwards, like GitHub's.

param([Parameter(Mandatory)] [string] $Setup)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

if (-not $env:GITHUB_ACTIONS) { throw 'This installs and removes Pinchfork. Only run it on a test machine.' }

$app = "$env:ProgramFiles\Pinchfork"
$data = "$env:ProgramData\Pinchfork"
$downloads = "$env:USERPROFILE\Videos\Vidéos ü 日本 🎬"
$failed = 0

function Check($what, $ok, $details = '') {
  if ($ok) { "PASS  $what" } else {
    "FAIL  $what  $details"
    # Shows it on the run's page
    "::error::$what $(("$details" -replace '\s+', ' '))"
    $script:failed++
  }
}

function Install($options, $name) {
  $arguments = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=`"$env:TEMP\setup-$name.log`" $options"
  $seconds = (Measure-Command { $script:process = Start-Process $Setup $arguments -Wait -PassThru }).TotalSeconds
  Check "$name (${seconds}s)" ($process.ExitCode -eq 0) "exit code $($process.ExitCode)"
}

function WaitFor($port, $seconds = 180) {
  $start = Get-Date
  while (((Get-Date) - $start).TotalSeconds -lt $seconds) {
    try { if ((Invoke-RestMethod "http://127.0.0.1:$port/healthcheck" -TimeoutSec 5).status -eq 'ok') { return $true } } catch {}
    Start-Sleep 1
  }
  return $false
}

# Fills in and sends one of Pinchfork's own forms. Returns the page after it, and the session.
function Send($address, $fields) {
  $page = Invoke-WebRequest $address -SessionVariable session
  $token = [regex]::Match($page.Content, 'name="_csrf_token"[^>]*value="([^"]+)"').Groups[1].Value
  $answer = Invoke-WebRequest $address -WebSession $session -Method Post -Body (@{ _csrf_token = $token } + $fields) -SkipHttpErrorCheck
  return @{ Page = $answer.Content; Address = $answer.BaseResponse.RequestMessage.RequestUri.AbsolutePath; Session = $session }
}

function SignIn($port, $password) {
  Send "http://127.0.0.1:$port/login" @{ 'user[username]' = 'tester'; 'user[password]' = $password }
}

$password = 'only-for-this-test-1'

'--- Installing'
Install "/DOWNLOADS=`"$downloads`"" 'install'
$service = Get-CimInstance Win32_Service -Filter "Name='Pinchfork'"
Check 'the service runs' ($service.State -eq 'Running') $service.State
Check 'by itself, after a restart too' ($service.StartMode -eq 'Auto') $service.StartMode
Check 'as a user of its own' ($service.StartName -eq 'NT SERVICE\Pinchfork') $service.StartName
Check 'it answers' (WaitFor 8945)
$listening = @(Get-NetTCPConnection -State Listen | Where-Object { (Get-Process -Id $_.OwningProcess).Path -like "$app\*" })
Check 'only this computer can reach it' (-not ($listening | Where-Object LocalAddress -NotIn '127.0.0.1', '::1')) ($listening | Out-String)
Check 'other users can''t read its settings' (-not ((icacls $data) -match 'Users|Everyone|INTERACTIVE')) (icacls $data | Out-String)
Check 'the Start menu has it' (Test-Path "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Pinchfork\*")
Get-ChildItem "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Pinchfork" | ForEach-Object { "      $($_.Name)" }

'--- Using it'
$result = Send 'http://127.0.0.1:8945/setup' @{ 'user[username]' = 'tester'; 'user[password]' = $password; 'user[password_confirmation]' = $password }
Check 'an account' ($result.Address -like '/setup/*') "$($result.Address)"
$storage = (Invoke-WebRequest 'http://127.0.0.1:8945/setup/storage' -WebSession $result.Session).Content
Check 'it can write to all of its folders' ($storage -match 'can save to all of its folders') ([regex]::Replace($storage, '<[^>]+>|\s+', ' '))
Check 'including the videos folder' ($storage.Contains('Vidéos ü 日本 🎬'))
$youtube = (Invoke-WebRequest 'http://127.0.0.1:8945/system/status' -WebSession $result.Session).Content
Check 'the Status page works' ($youtube -match 'yt-dlp')

$output = & "$app\pinchfork-host.exe" reset-password tester
$new = [regex]::Match("$output", 'New password for tester: (\S+)').Groups[1].Value
Check 'a new password' ($new -ne '') "$output"
Check 'the old one is over' ((SignIn 8945 $password).Address -eq '/login')
Check 'the new one works' ((SignIn 8945 $new).Address -ne '/login')

Stop-Service Pinchfork
Check 'it stops completely' (-not (Get-Process | Where-Object Path -like "$app\*"))
Start-Service Pinchfork
Check 'and starts again' (WaitFor 8945)

'--- Installing it again, for other devices, on another port'
Install '/PORT=9001 /OTHERDEVICES=1' 'update'
Check 'it answers' (WaitFor 9001)
Check 'with the same account' ((SignIn 9001 $new).Address -ne '/login')
$settings = Get-Content "$data\settings.json" -Raw | ConvertFrom-Json
Check 'and the same videos folder' ($settings.downloads -eq $downloads) $settings.downloads
Check 'other devices can reach it' ([bool](Get-NetTCPConnection -State Listen -LocalPort 9001 | Where-Object LocalAddress -eq '0.0.0.0'))
Check 'through the firewall' ([bool](Get-NetFirewallRule -DisplayName Pinchfork -ErrorAction SilentlyContinue))

'--- Folders that can''t work'
$bad = Start-Process $Setup '/VERYSILENT /SUPPRESSMSGBOXES /DOWNLOADS="\\nas\videos"' -Wait -PassThru
Check 'a network folder is refused' ($bad.ExitCode -ne 0)
Check 'and nothing changed' (WaitFor 9001 60)

'--- Removing it'
$uninstaller = (Get-Item "$app\unins*.exe").FullName
Start-Process $uninstaller '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait
for ($i = 0; $i -lt 60 -and (Test-Path $app); $i++) { Start-Sleep 1 }
Check 'the program is gone' (-not (Test-Path $app)) (Get-ChildItem $app -Recurse -ErrorAction SilentlyContinue | Select-Object -First 5 | Out-String)
Check 'the service too' (-not (Get-Service Pinchfork -ErrorAction SilentlyContinue))
Check 'and the firewall rule' (-not (Get-NetFirewallRule -DisplayName Pinchfork -ErrorAction SilentlyContinue))
Check 'the videos stay' (Test-Path $downloads)
Check 'the settings stay' (Test-Path "$data\database\PG_VERSION")

'--- Installing it once more'
Install '' 'return'
$port = (Get-Content "$data\settings.json" -Raw | ConvertFrom-Json).port
Check 'it answers' (WaitFor $port)
Check 'and continues where it was' ((SignIn $port $new).Address -ne '/login')

"`n$failed failed"
exit $failed
