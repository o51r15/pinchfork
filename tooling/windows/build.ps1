# Builds pinchfork-host.exe into priv, where the app looks for it, and the programs that stand
# in for yt-dlp and Apprise in the tests. Needs Go, and Erlang and Elixir for the patched file module.

$ErrorActionPreference = 'Stop'
$root = Resolve-Path "$PSScriptRoot\..\.."
$mocks = "$root\test\support\scripts\yt-dlp-mocks"
$env:CGO_ENABLED = '0'

Push-Location "$root\windows"
try {
  go vet ./...
  if ($LASTEXITCODE) { throw 'go vet found something' }

  go test ./...
  if ($LASTEXITCODE) { throw 'The tests of pinchfork-host failed' }

  go build -trimpath -ldflags '-s -w' -o "$root\priv\pinchfork-host.exe" ./host
  if ($LASTEXITCODE) { throw "pinchfork-host.exe didn't build" }

  go build -o "$mocks\repeater.exe" ./mocks
  if ($LASTEXITCODE) { throw "The test programs didn't build" }
} finally {
  Pop-Location
}

elixir "$PSScriptRoot\patch_file_module.exs" "$root\priv\windows\file.beam"
if ($LASTEXITCODE) { throw "Erlang's file module couldn't be patched" }

# One program that goes by its own name, so every .sh script gets a copy named after it
Get-ChildItem "$mocks\*.sh" | Where-Object BaseName -ne 'repeater' | ForEach-Object {
  Copy-Item "$mocks\repeater.exe" "$mocks\$($_.BaseName).exe" -Force
}
