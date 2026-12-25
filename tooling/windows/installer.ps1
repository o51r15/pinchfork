# Makes PinchforkSetup-<version>.exe from the folder package.ps1 put together.

param(
  [Parameter(Mandatory)] [string] $Source,
  [Parameter(Mandatory)] [string] $Cache,
  [Parameter(Mandatory)] [string] $Destination
)

$ErrorActionPreference = 'Stop'
$root = Resolve-Path "$PSScriptRoot\..\.."

$url = 'https://github.com/jrsoftware/issrc/releases/download/is-7_1_1/innosetup-7.1.1-x64.exe'
$sha256 = '8a5a6711c3766a6e5fb74f280ba0e3551e719ce94538d901fdbd1f8f9920b3f0'
$setup = "$Cache\innosetup.exe"
$inno = "$Cache\innosetup"

if (-not (Test-Path "$inno\ISCC.exe")) {
  curl.exe -sSfL --retry 3 $url -o $setup
  $hash = (Get-FileHash $setup).Hash.ToLower()
  if ($hash -ne $sha256) { throw "The Inno Setup download changed: $hash" }
  $process = Start-Process $setup "/PORTABLE=1 /VERYSILENT /SUPPRESSMSGBOXES /CURRENTUSER /NOICONS /DIR=`"$inno`"" -Wait -PassThru
  if ($process.ExitCode) { throw "Inno Setup couldn't be unpacked ($($process.ExitCode))" }
}

$version = [regex]::Match((Get-Content "$root\mix.exs" -Raw), 'version: "([^"]+)"').Groups[1].Value
$folder = (New-Item -ItemType Directory -Force $Destination).FullName
& "$inno\ISCC.exe" /Q "/DVersion=$version" "/DSource=$((Resolve-Path $Source).Path)" "/DVcRedist=$((Resolve-Path "$Cache\vc_redist.x64.exe").Path)" "/O$folder" "$root\windows\installer\pinchfork.iss" 2>&1 | Tee-Object -Variable output
if ($LASTEXITCODE) { throw "The installer didn't build: $output" }

Get-Item "$folder\PinchforkSetup-$version.exe" | ForEach-Object { "$($_.FullName): $([math]::Round($_.Length / 1MB)) MB" }
