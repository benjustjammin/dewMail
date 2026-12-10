<#
  Makes a Dew Mail for Windows release (the Windows counterpart to Tools/release-mac.sh): a Release build packed with
  Velopack into Windows\Releases (Setup.exe, the full package, and a small delta from the last release so updates are
  quick). With -Publish it's uploaded to GitHub as a pre-release tagged win-<version>: installed copies find it and
  update themselves, and the Mac's download link (the latest release) is never a Windows one.

    pwsh Windows\release.ps1 "What's new"              build and pack the next version (1.0.x + 1)
    pwsh Windows\release.ps1 "What's new" -Publish     ... and upload it (needs GITHUB_TOKEN with repo access)
    pwsh Windows\release.ps1 "What's new" -Version 1.1.0

  Needs the .NET SDK and Velopack's packer (dotnet tool install -g vpk).
#>
param([Parameter(Mandatory)][string]$Notes, [string]$Version, [switch]$Publish)
$ErrorActionPreference = "Stop"

$repo = "https://github.com/benjustjammin/dewMail"
$root = Split-Path $PSScriptRoot -Parent
$project = Join-Path $PSScriptRoot "DewMail\DewMail.csproj"
$out = Join-Path $PSScriptRoot "Releases"
$staging = Join-Path ([IO.Path]::GetTempPath()) "DewMail-release"
$dotnet = (Get-Command dotnet -ErrorAction SilentlyContinue)?.Source ?? "C:\Program Files\dotnet\dotnet.exe"
$vpk = (Get-Command vpk -ErrorAction SilentlyContinue)?.Source ?? (Join-Path $env:USERPROFILE ".dotnet\tools\vpk.exe")
if (-not (Test-Path $vpk)) { throw "Velopack's packer isn't installed: dotnet tool install -g vpk" }
if (-not (Test-Path (Join-Path $PSScriptRoot "DewMail\oauth.json"))) { throw "Windows\DewMail\oauth.json is missing (your Google Desktop app client)." }
if ($Publish -and -not $env:GITHUB_TOKEN) { throw "Set GITHUB_TOKEN (a token with access to $repo) to publish." }

# The next version: one more than the newest win-* tag (1.0.0 the first time).
if (-not $Version) {
    $tags = git -C $root tag --list "win-*" | ForEach-Object { $_.Substring(4) } | Where-Object { $_ -match '^\d+\.\d+\.\d+$' }
    $last = $tags | Sort-Object { [version]$_ } | Select-Object -Last 1
    $Version = if ($last) { $v = [version]$last; "$($v.Major).$($v.Minor).$($v.Build + 1)" } else { "1.0.0" }
}
Write-Host "Dew Mail for Windows $Version"

# Build. Framework-dependent: Setup installs the .NET desktop runtime if the PC doesn't have it.
Remove-Item $staging -Recurse -Force -ErrorAction SilentlyContinue
& $dotnet publish $project -c Release -p:Platform=x64 -r win-x64 --self-contained false -p:Version=$Version -o $staging -nologo -v q
if ($LASTEXITCODE -ne 0) { throw "The build failed." }
# Publishing an unpackaged WinUI app leaves out its compiled XAML (.xbf) and resource index (.pri): take them from the build.
$built = Join-Path $PSScriptRoot "DewMail\bin\x64\Release\net10.0-windows10.0.22621.0\win-x64"
Get-ChildItem $built -File | Where-Object { $_.Extension -in ".xbf", ".pri" } | Copy-Item -Destination $staging -Force
if (-not (Test-Path (Join-Path $staging "DewMail.pri"))) { throw "DewMail.pri wasn't built; Dew Mail wouldn't start." }

# The last release, so the new one can include a small delta update from it.
New-Item -ItemType Directory $out -Force | Out-Null
& $vpk download github --repoUrl $repo --pre --outputDir $out 2>&1 | Out-Null

$notesFile = Join-Path ([IO.Path]::GetTempPath()) "DewMail-notes.md"
Set-Content $notesFile $Notes -Encoding utf8
& $vpk pack --packId DewMailApp --packVersion $Version --packDir $staging --mainExe DewMail.exe --packTitle "Dew Mail" `
    --packAuthors "Benjamin Goodwin" --icon (Join-Path $PSScriptRoot "DewMail\Assets\DewMail.ico") --releaseNotes $notesFile `
    --framework net10.0-x64-desktop --shortcuts StartMenuRoot --outputDir $out
if ($LASTEXITCODE -ne 0) { throw "Packing failed." }
Remove-Item $staging -Recurse -Force

if ($Publish) {
    & $vpk upload github --repoUrl $repo --token $env:GITHUB_TOKEN --outputDir $out --pre --publish `
        --releaseName "Dew Mail for Windows $Version" --tag "win-$Version"
    if ($LASTEXITCODE -ne 0) { throw "Uploading failed." }
    git -C $root fetch --tags --quiet
    Write-Host "Published win-$Version. Installed copies pick it up the next time they open (or Settings → Account → Check for Updates)."
} else {
    Write-Host "Packed into $out (DewMailApp-win-Setup.exe installs it). Run again with -Publish to upload."
}
