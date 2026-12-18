# Builds DriveSync for Android + Windows on this PC and publishes them as a
# GitHub Release, which is where the in-app updater looks for new versions.
#
#   powershell -ExecutionPolicy Bypass -File tool\release.ps1
#
# Needs: Flutter (C:\src\flutter), dart_defines.json, and the GitHub CLI
# signed in (`gh auth login`). Build on the SAME PC every time: the APK is
# signed with this PC's key, and Android only installs updates signed with
# the same key as the installed app.
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
$flutter = 'C:\src\flutter\bin\flutter.bat'
$ver = ((Select-String pubspec.yaml -Pattern '^version:\s*([0-9.]+)').Matches[0].Groups[1].Value)
$out = Join-Path $env:TEMP "DriveSync-release-$ver"
Remove-Item $out -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $out | Out-Null

& $flutter build apk --release --split-per-abi --dart-define-from-file=dart_defines.json
Copy-Item build\app\outputs\flutter-apk\app-arm64-v8a-release.apk "$out\DriveSync-$ver-phone.apk"
Copy-Item build\app\outputs\flutter-apk\app-armeabi-v7a-release.apk "$out\DriveSync-$ver-old-phones.apk"

& $flutter build windows --release --dart-define-from-file=dart_defines.json
$win = Join-Path $out 'win'
Copy-Item build\windows\x64\runner\Release $win -Recurse
Rename-Item "$win\drivesync.exe" DriveSync.exe
Compress-Archive "$win\*" "$out\DriveSync-$ver-Windows.zip" -Force

gh release create "v$ver" --repo HimanProgrammer/drivesync- --title "DriveSync $ver" `
  --notes "Install: phone APK (most phones) / old-phones APK (32-bit) / Windows zip (unzip, run DriveSync.exe). Apps already installed update themselves." `
  "$out\DriveSync-$ver-phone.apk" "$out\DriveSync-$ver-old-phones.apk" "$out\DriveSync-$ver-Windows.zip"
Write-Host "Published DriveSync $ver"
