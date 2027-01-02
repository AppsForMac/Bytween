[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$bundle = $null
Push-Location (Split-Path $PSScriptRoot -Parent)
try {
    $versionLine = Select-String -Path pubspec.yaml -Pattern '^version:\s*([0-9.]+)\+' |
        Select-Object -First 1
    if (-not $versionLine) { throw 'Could not read the app version.' }
    $version = $versionLine.Matches[0].Groups[1].Value

    $nsis = Get-Command makensis.exe -ErrorAction SilentlyContinue
    $makensis = if ($nsis) { $nsis.Source } else {
        Join-Path ${env:ProgramFiles(x86)} 'NSIS\makensis.exe'
    }
    if (-not (Test-Path $makensis)) { throw 'Install NSIS 3 with x64 stub support.' }

    $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }
    flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw 'Flutter Windows build failed.' }

    $runner = Resolve-Path "build\windows\$arch\runner\Release"
    $bundle = Join-Path $PWD "build\installer-bundle-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $bundle -Force | Out-Null
    Get-ChildItem -Path $runner -Force |
        Where-Object { $_.Extension -notin '.pdb', '.lib' } |
        Copy-Item -Destination $bundle -Recurse -Force
    if (-not (Get-ChildItem -Path $bundle -Filter 'bytween.exe')) {
        throw 'The installer bundle is missing bytween.exe.'
    }

    & "$PSScriptRoot/windows-lanes.ps1" -OutputDirectory 'build/windows-lanes'
    Copy-Item 'build/windows-lanes/bytween_lanes.dll' $bundle

    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        $runtime = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -find "VC\Redist\MSVC\**\$arch\Microsoft.VC143.CRT\msvcp140.dll" |
            Select-Object -First 1
        if ($runtime) {
            foreach ($dll in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
                if ($arch -eq "arm64" -and $dll -eq "vcruntime140_1.dll" -and !(Test-Path (Join-Path (Split-Path $runtime) $dll))) { continue }
                Copy-Item (Join-Path (Split-Path $runtime) $dll) $bundle -Force
            }
        }
    }

    $output = Join-Path $PWD "build\Bytween-$version-Windows-$arch-Setup.exe"
    $icon = Join-Path $PWD 'windows\runner\resources\app_icon.ico'
    $stubArgs = @(); if ($env:NSIS_X86_STUB) { $stubArgs = @('/DX86_STUB') }
    if ($arch -eq 'arm64') {
        $stubArgs = @('/DX86_STUB', '/DARM_PAYLOAD')
        if (!(Test-Path (Join-Path $bundle 'msvcp140.dll'))) { throw 'Missing ARM64 runtime' }
    }
    & $makensis /WX @stubArgs "/DVERSION=$version" "/DBUNDLE=$bundle" "/DAPP_ICON=$icon" "/DOUTPUT=$output" 'tool\bytween-windows.nsi'
    if ($LASTEXITCODE -ne 0) { throw 'NSIS installer build failed.' }
    # Only the separate ZIP gets the portable marker.
    New-Item -ItemType File -Path (Join-Path $bundle 'portable.flag') | Out-Null
    (Get-Content 'tool/PORTABLE.txt') -replace 'Windows x64', "Windows $arch" |
        Set-Content (Join-Path $bundle 'PORTABLE.txt') -Encoding Ascii
    $patch = Join-Path $PWD "build\Bytween-$version-Windows-$arch-PortableUpdate.exe"
    & $makensis /WX "/DVERSION=$version" "/DBUNDLE=$bundle" "/DAPP_ICON=$icon" "/DOUTPUT=$patch" 'tool\portable-update.nsi'
    if ($LASTEXITCODE -ne 0) { throw 'Portable update build failed.' }
    $zip = Join-Path $PWD "build\Bytween-$version-Windows-$arch-Portable.zip"
    [System.Reflection.Assembly]::LoadWithPartialName('System.IO.Compression.FileSystem') | Out-Null
    if (Test-Path $zip) { Remove-Item -LiteralPath $zip }
    [System.IO.Compression.ZipFile]::CreateFromDirectory($bundle, $zip)
    Write-Output "Portable ZIP created at $zip"
    Write-Output "Installer created at $output"
} finally {
    if ($bundle -and (Test-Path -LiteralPath $bundle)) {
        Remove-Item -LiteralPath $bundle -Recurse -Force
    }
    Pop-Location
}
