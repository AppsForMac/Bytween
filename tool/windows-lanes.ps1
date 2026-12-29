[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
$directory = (New-Item -ItemType Directory -Path $OutputDirectory -Force).FullName
$oldCgo = $env:CGO_ENABLED
$oldCC = $env:CC
Push-Location (Join-Path $PSScriptRoot '..\native\lanes')
try {
    $env:CC = 'gcc'
    $env:CGO_ENABLED = '1'
    if ((& gcc -dumpmachine) -notmatch '^x86_64-.*mingw') {
        throw 'The native Windows transport requires MinGW-w64 x64 gcc.'
    }
    $dll = Join-Path $directory 'bytween_lanes.dll'
    & go build -trimpath -buildmode=c-shared -ldflags '-s -w -extldflags=-static' -o $dll .
    if ($LASTEXITCODE -ne 0 -or !(Test-Path $dll)) { throw 'Native transport build failed.' }
} finally {
    Pop-Location
    $env:CGO_ENABLED = $oldCgo
    $env:CC = $oldCC
}
