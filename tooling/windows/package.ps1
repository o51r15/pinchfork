# Puts together the program folder that the installer installs: the app and everything it needs.
#
#   package.ps1 -Release _build\prod\rel\pinchflat -Destination dist\Pinchfork
#
# Every download is a fixed version with a checksum, so two builds of the same code get the same
# programs. To update one, change its address and checksum here and run the build.

param(
  [Parameter(Mandatory)] [string] $Release,
  [Parameter(Mandatory)] [string] $Destination,
  [string] $Cache = "$env:TEMP\pinchfork-downloads"
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$github = 'https://github.com'

$downloads = @{
  # The same major version as the database container in the compose files
  'postgresql.zip'      = 'https://get.enterprisedb.com/postgresql/postgresql-16.16-2-windows-x64-binaries.zip',
                          'add1de261b150e6923266abee293f05050795e73f5356158aee4221a2170c073'
  'ffmpeg.zip'          = "$github/GyanD/codexffmpeg/releases/download/9.1/ffmpeg-9.1-essentials_build.zip",
                          'b9bbbb3acece000cbeec994f856649354e52c773807841e78908374b24d658fd'
  # Updates itself once it's installed
  'yt-dlp.exe'          = "$github/yt-dlp/yt-dlp/releases/download/2026.12.12/yt-dlp.exe",
                          '4ecf269cf8d492df9a1e5c8b52658a2b531bb18cb7739045229707fa3d8c76b6'
  'deno.zip'            = "$github/denoland/deno/releases/download/v2.9.10/deno-x86_64-pc-windows-msvc.zip",
                          'a450f28de01bcad49005eb4a1963883e871c19a0a1f642292882e5d079f3482d'
  # The token server and its yt-dlp plugin have to be the same version
  'bgutil-pot.exe'      = "$github/jim60105/bgutil-ytdlp-pot-provider-rs/releases/download/v0.8.1/bgutil-pot-windows-x86_64.exe",
                          '25d6b05c79176aa792454c3d1727922ca47e56cf11cb1e866615d751819b14a0'
  'bgutil-plugin.zip'   = "$github/jim60105/bgutil-ytdlp-pot-provider-rs/releases/download/v0.8.1/bgutil-ytdlp-pot-provider-rs.zip",
                          '99fd83b98fa93b193d6a3b69dc74410d76e7a2b889868c54d16121cac9060344'
  # Erlang and PostgreSQL need Microsoft's runtime. The installer runs this if it isn't there yet.
  'vc_redist.x64.exe'   = 'https://download.visualstudio.microsoft.com/download/pr/ced55bd0-7b56-4221-832d-ba87f2f40e8c/CC0FF0EB1DC3F5188AE6300FAEF32BF5BEEBA4BDD6E8E445A9184072096B713B/VC_redist.x64.exe',
                          'cc0ff0eb1dc3f5188ae6300faef32bf5beeba4bdd6e8e445a9184072096b713b'
}
$apprise = '2.4.0'
$pyinstaller = '6.22.3'

function Check($what) { if ($LASTEXITCODE) { throw "$what failed ($LASTEXITCODE)" } }

New-Item -ItemType Directory -Force $Cache | Out-Null
foreach ($name in $downloads.Keys) {
  $url, $sha256 = $downloads[$name]
  $file = Join-Path $Cache $name
  if (-not (Test-Path $file) -or (Get-FileHash $file).Hash -ne $sha256) {
    "Downloading $url"
    curl.exe -sSfL --retry 3 $url -o $file
    Check "Downloading $name"
  }
  $hash = (Get-FileHash $file).Hash.ToLower()
  if ($hash -ne $sha256) { throw "$name isn't what it should be. Its checksum is $hash." }
}

if (Test-Path $Destination) { Remove-Item -Recurse -Force $Destination }
$Destination = (New-Item -ItemType Directory $Destination).FullName
$work = Join-Path $Cache 'work'
if (Test-Path $work) { Remove-Item -Recurse -Force $work }
New-Item -ItemType Directory $work | Out-Null
$tar = "$env:SystemRoot\System32\tar.exe"

"The app"
Copy-Item -Recurse $Release "$Destination\app"
Move-Item (Get-Item "$Destination\app\lib\pinchflat-*\priv\pinchfork-host.exe").FullName "$work\host.exe"
# The service and the app use the same program. It has to be in both places.
Copy-Item "$work\host.exe" "$Destination\pinchfork-host.exe"
Copy-Item "$work\host.exe" (Join-Path (Get-Item "$Destination\app\lib\pinchflat-*\priv").FullName 'pinchfork-host.exe')

"PostgreSQL"
& $tar -xf "$Cache\postgresql.zip" -C $work --exclude '*pgAdmin 4*' --exclude '*StackBuilder*' --exclude 'pgsql/doc*' --exclude 'pgsql/include*' --exclude 'pgsql/symbols*'
Check 'Unpacking PostgreSQL'
New-Item -ItemType Directory "$Destination\pgsql\bin" | Out-Null
Move-Item "$work\pgsql\lib" "$Destination\pgsql\lib"
Move-Item "$work\pgsql\share" "$Destination\pgsql\share"
Get-ChildItem "$Destination\pgsql\lib" -Include '*.lib', '*.a', 'pkgconfig' -Recurse | Remove-Item -Recurse -Force
$programs = 'postgres', 'initdb', 'pg_ctl', 'pg_dump', 'pg_isready', 'psql'
Get-ChildItem "$work\pgsql\bin" | Where-Object { $_.Extension -eq '.dll' -or $_.BaseName -in $programs } |
  Where-Object Name -notmatch '^wx' | Move-Item -Destination "$Destination\pgsql\bin"

"The tools"
$tools = (New-Item -ItemType Directory "$Destination\tools").FullName
& $tar -xf "$Cache\ffmpeg.zip" -C $work; Check 'Unpacking ffmpeg'
Move-Item "$work\ffmpeg-*\bin\ffmpeg.exe", "$work\ffmpeg-*\bin\ffprobe.exe" $tools
& $tar -xf "$Cache\deno.zip" -C $tools; Check 'Unpacking Deno'
Copy-Item "$Cache\yt-dlp.exe", "$Cache\bgutil-pot.exe" $tools
New-Item -ItemType Directory "$Destination\plugins" | Out-Null
# Left zipped: yt-dlp loads it like this
Copy-Item "$Cache\bgutil-plugin.zip" "$Destination\plugins\bgutil-ytdlp-pot-provider-rs.zip"

"Apprise"
# It's only made for Python, so this turns it into a program that brings its own
python -m venv "$work\venv"; Check 'Python'
& "$work\venv\Scripts\python.exe" -m pip install -q --disable-pip-version-check "apprise==$apprise" "pyinstaller==$pyinstaller" tzdata; Check 'pip'
Set-Content "$work\apprise_program.py" "from apprise.cli import main`nmain(prog_name='apprise')"
Push-Location $work
try {
  & "$work\venv\Scripts\pyinstaller.exe" --noconfirm --log-level ERROR --onedir --console --noupx --name apprise `
    --collect-all apprise --distpath "$work\dist" "$work\apprise_program.py"
  Check 'PyInstaller'
} finally { Pop-Location }
Move-Item "$work\dist\apprise" "$tools\apprise"

"Licences"
$root = Resolve-Path "$PSScriptRoot\..\.."
Copy-Item -Recurse "$root\windows\installer\licenses" "$Destination\licenses"
Copy-Item "$root\LICENSE" "$Destination\licenses\Pinchfork (AGPL 3).txt"

"Checking that they run"
$env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
foreach ($command in
    @("$tools\ffmpeg.exe", '-hide_banner', '-version'), @("$tools\ffprobe.exe", '-hide_banner', '-version'),
    @("$tools\deno.exe", '--version'), @("$tools\yt-dlp.exe", '--version'), @("$tools\bgutil-pot.exe", '--version'),
    @("$tools\apprise\apprise.exe", '--version'), @("$Destination\pgsql\bin\postgres.exe", '--version'),
    @("$Destination\pgsql\bin\initdb.exe", '--version'), @("$Destination\pgsql\bin\pg_dump.exe", '--version'),
    @("$Destination\pgsql\bin\psql.exe", '--version'), @("$Destination\pgsql\bin\pg_isready.exe", '--version'),
    @("$Destination\pgsql\bin\pg_ctl.exe", '--version')) {
  $program, $arguments = $command
  $output = & $program $arguments 2>&1
  Check $program
  "  $($output | Select-Object -First 1)"
}

Remove-Item -Recurse -Force $work
"$Destination is ready: $([math]::Round((Get-ChildItem -Recurse -File $Destination | Measure-Object Length -Sum).Sum / 1MB)) MB"
