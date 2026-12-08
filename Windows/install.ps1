<#
  Installs Dew Mail for Windows for you (no admin needed): a Release build in
  %LOCALAPPDATA%\Programs\Dew Mail, with a Start menu shortcut (and a desktop one with -Desktop).
  Run it again to update. -Uninstall takes it away again (your settings and cached mail in
  %LOCALAPPDATA%\DewMail stay, unless you add -RemoveData).

    pwsh Windows\install.ps1              install or update
    pwsh Windows\install.ps1 -Desktop     ... and put a shortcut on the desktop
    pwsh Windows\install.ps1 -Uninstall   remove it
#>
param([switch]$Desktop, [switch]$Uninstall, [switch]$RemoveData)
$ErrorActionPreference = "Stop"

$project = Join-Path $PSScriptRoot "DewMail\DewMail.csproj"
$target = Join-Path $env:LOCALAPPDATA "Programs\Dew Mail"
$startMenu = Join-Path ([Environment]::GetFolderPath("Programs")) "Dew Mail (local build).lnk"
$desktopLink = Join-Path ([Environment]::GetFolderPath("Desktop")) "Dew Mail (local build).lnk"

# This copy has to be closed to replace or remove it (not the Setup-installed one, which lives elsewhere).
Get-Process DewMail -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$target\*" } | ForEach-Object {
    Write-Host "Closing Dew Mail…"
    $_.CloseMainWindow() | Out-Null
    if (-not $_.WaitForExit(5000)) { $_ | Stop-Process -Force }
}

if ($Uninstall) {
    Remove-Item $target -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item $startMenu, $desktopLink -Force -ErrorAction SilentlyContinue
    if ($RemoveData) { Remove-Item (Join-Path $env:LOCALAPPDATA "DewMail") -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host "Dew Mail is uninstalled."
    return
}

if (-not (Test-Path (Join-Path $PSScriptRoot "DewMail\oauth.json"))) {
    throw "Windows\DewMail\oauth.json is missing (your Google Desktop app client): see the README."
}

$dotnet = (Get-Command dotnet -ErrorAction SilentlyContinue)?.Source ?? "C:\Program Files\dotnet\dotnet.exe"
$arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "ARM64" } else { "x64" }
$rid = if ($arch -eq "ARM64") { "win-arm64" } else { "win-x64" }
$staging = Join-Path ([IO.Path]::GetTempPath()) "DewMail-publish"
Remove-Item $staging -Recurse -Force -ErrorAction SilentlyContinue

Write-Host "Building Dew Mail ($arch, Release)…"
& $dotnet publish $project -c Release -p:Platform=$arch -r $rid --self-contained false -o $staging -nologo -v q
if ($LASTEXITCODE -ne 0) { throw "The build failed." }
# Publishing an unpackaged WinUI app leaves out its own compiled XAML (.xbf) and resource index (.pri), without
# which it can't start: take them from the build folder.
$built = Join-Path $PSScriptRoot "DewMail\bin\$arch\Release\net10.0-windows10.0.22621.0\$rid"
Get-ChildItem $built -File | Where-Object { $_.Extension -in ".xbf", ".pri" } | Copy-Item -Destination $staging -Force
if (-not (Test-Path (Join-Path $staging "DewMail.pri"))) { throw "DewMail.pri wasn't built; Dew Mail wouldn't start." }

Write-Host "Installing to $target…"
Remove-Item $target -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory $target -Force | Out-Null
Copy-Item (Join-Path $staging "*") $target -Recurse -Force
Remove-Item $staging -Recurse -Force

$shell = New-Object -ComObject WScript.Shell
foreach ($link in @($startMenu) + $(if ($Desktop) { @($desktopLink) } else { @() })) {
    $shortcut = $shell.CreateShortcut($link)
    $shortcut.TargetPath = Join-Path $target "DewMail.exe"
    $shortcut.WorkingDirectory = $target
    $shortcut.IconLocation = Join-Path $target "Assets\DewMail.ico"
    $shortcut.Description = "Dew Mail"
    $shortcut.Save()
}

Write-Host "Done. Dew Mail is in the Start menu (pin it to the taskbar from there)."
