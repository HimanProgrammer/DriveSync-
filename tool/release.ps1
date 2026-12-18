# Builds DriveSync (Android APKs, Windows installer + zip) on this PC and,
# with -Publish, puts them on GitHub Releases — the official download page
# and where the in-app updater looks for new versions.
#
#   powershell -ExecutionPolicy Bypass -File tool\release.ps1            # build only
#   powershell -ExecutionPolicy Bypass -File tool\release.ps1 -Publish   # build + publish (needs `gh auth login`)
#
# Always build on the SAME PC: the APK is signed with this PC's key, and
# Android only installs updates signed with the same key as the installed app.
param([switch]$Publish)
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
$flutter = 'C:\src\flutter\bin\flutter.bat'
$iscc = @("${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
          "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw 'Inno Setup 6 not found: winget install JRSoftware.InnoSetup' }
$ver = ((Select-String pubspec.yaml -Pattern '^version:\s*([0-9.]+)').Matches[0].Groups[1].Value)
$out = Join-Path (Get-Location) "build\release\$ver"
Remove-Item $out -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $out | Out-Null

$redist = 'build\installer-deps\vc_redist.x64.exe'
if (-not (Test-Path $redist)) {
  New-Item -ItemType Directory -Force (Split-Path $redist) | Out-Null
  Invoke-WebRequest https://aka.ms/vs/17/release/vc_redist.x64.exe -OutFile $redist -UseBasicParsing
}

& $flutter build apk --release --split-per-abi --dart-define-from-file=dart_defines.json
if ($LASTEXITCODE) { throw 'APK build failed' }
Copy-Item build\app\outputs\flutter-apk\app-arm64-v8a-release.apk "$out\DriveSync-$ver-phone.apk"
Copy-Item build\app\outputs\flutter-apk\app-armeabi-v7a-release.apk "$out\DriveSync-$ver-old-phones.apk"

& $flutter build windows --release --dart-define-from-file=dart_defines.json
if ($LASTEXITCODE) { throw 'Windows build failed' }
$rel = (Resolve-Path build\windows\x64\runner\Release).Path
& $iscc "/DAppVersion=$ver" "/DSourceDir=$rel" "/DRedist=$((Resolve-Path $redist).Path)" "/O$out" windows\installer\drivesync.iss
if ($LASTEXITCODE) { throw 'Installer build failed' }

$win = Join-Path $env:TEMP "DriveSync-$ver-Windows"
Remove-Item $win -Recurse -Force -ErrorAction SilentlyContinue
Copy-Item $rel $win -Recurse
Rename-Item "$win\drivesync.exe" DriveSync.exe
Compress-Archive "$win\*" "$out\DriveSync-$ver-Windows.zip" -Force

Get-ChildItem $out | ForEach-Object { '{0}  {1:N1} MB' -f $_.Name, ($_.Length / 1MB) }

if ($Publish) {
  gh release create "v$ver" --repo HimanProgrammer/drivesync- --title "DriveSync $ver" --notes-file tool\release-notes.md `
    "$out\DriveSync-$ver-Setup.exe" "$out\DriveSync-$ver-phone.apk" "$out\DriveSync-$ver-old-phones.apk" "$out\DriveSync-$ver-Windows.zip"
  Write-Host "Published DriveSync $ver"
}
