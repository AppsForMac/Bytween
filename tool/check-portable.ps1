$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:RUNNER_TEMP 'Portable test'
Expand-Archive -Path (Get-Item 'build/*Portable.zip').FullName -DestinationPath $dir
foreach ($item in 'portable.flag','PORTABLE.txt','bytween.exe','data/app.so','flutter_windows.dll','bytween_lanes.dll') {
    if (!(Test-Path (Join-Path $dir $item))) { throw "Missing $item" }
}
if (Test-Path (Join-Path $dir 'BytweenData')) { throw 'Unexpected user data in portable ZIP' }
$app = Start-Process (Join-Path $dir 'bytween.exe') -WorkingDirectory $env:RUNNER_TEMP -PassThru
try {
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep 1
        $app.Refresh()
        if ($app.HasExited) { throw "Exited with $($app.ExitCode)" }
        if ($app.MainWindowHandle -ne 0 -and $app.Responding) { break }
    }
    if ($app.MainWindowHandle -eq 0 -or !$app.Responding) { throw 'No responsive window' }
    Write-Host "Launched portable ZIP: $($app.MainWindowTitle)"
} finally {
    if (!$app.HasExited) { $app.Kill() }
}

# Exercise the no-elevation in-place update with a space in the path.
Wait-Process -Id $app.Id -ErrorAction SilentlyContinue
$profileDir = New-Item -ItemType Directory -Path (Join-Path $dir 'BytweenData') -Force
$probe = Join-Path $profileDir.FullName 'keep.txt'
Set-Content -Path $probe -Value 'retained'
$binary = Join-Path $dir 'data/app.so'
$expected = (Get-FileHash $binary).Hash
Set-Content -Path $binary -Value 'old version'
$updater = (Get-Item 'build/*PortableUpdate.exe').FullName
$env:BYTWEEN_PORTABLE_DIR = $dir
$proc = Start-Process $updater -ArgumentList '/S' -PassThru -Wait
if ($proc.ExitCode -or (Get-Content $probe) -ne 'retained' -or (Get-FileHash $binary).Hash -ne $expected) {
    throw 'Portable update or data preservation failed.'
}
Write-Host 'Verified portable update and data preservation'
