[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
$directory = (New-Item -ItemType Directory -Path $OutputDirectory -Force).FullName
$oldCgo = $env:CGO_ENABLED
$oldCC = $env:CC
Push-Location (Join-Path $PSScriptRoot '..\native\lanes')
try {
    $arm = $env:PROCESSOR_ARCHITECTURE -eq 'ARM64'
    $env:CC = if ($arm) { 'aarch64-w64-mingw32-clang' } else { 'gcc' }
    $target = if ($arm) { 'aarch64' } else { 'x86_64' }
    $goTarget = if ($arm) { 'arm64' } else { 'amd64' }
    $env:CGO_ENABLED = '1'
    if ((go env GOARCH) -ne $goTarget -or (& $env:CC -dumpmachine) -notmatch "^$target-.*(mingw|windows-gnu)") {
        throw "Expected $goTarget Go and a $target MinGW compiler."
    }
    $dll = Join-Path $directory 'bytween_lanes.dll'
    & go build -trimpath -buildmode=c-shared -ldflags '-s -w -extldflags=-static' -o $dll .
    if ($LASTEXITCODE -ne 0 -or !(Test-Path $dll)) { throw 'Native transport build failed.' }
} finally {
    Pop-Location
    $env:CGO_ENABLED = $oldCgo
    $env:CC = $oldCC
}
