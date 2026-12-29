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
