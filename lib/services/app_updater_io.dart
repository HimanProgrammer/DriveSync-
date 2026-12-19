import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;

import 'app_updater.dart';
import 'native_bridge.dart';

String assetSuffix() {
  // The installer (preferred) — it also adds the C++ runtime and shortcuts.
  if (Platform.isWindows) return '-Setup.exe';
  if (Platform.isAndroid) {
    // Dart's version string names the CPU, e.g. 'on "android_arm64"'.
    return Platform.version.contains('arm64') ||
            Platform.version.contains('x64')
        ? '-phone.apk'
        : '-old-phones.apk';
  }
  return '-unsupported';
}

String get installingMessage => Platform.isWindows
    ? 'Installing — DriveSync will close and reopen by itself.'
    : 'Opening the installer — tap Install (allow "Install unknown apps" '
          'for DriveSync if Android asks).';

Future<UpdateInfo?> checkWeb() async => null;
void reloadWeb() {}

Future<Directory> _updateDir() async {
  // Android: the app's own external cache — no storage permission needed,
  // and the installer can read it through open_filex's FileProvider.
  final base = Platform.isAndroid
      ? (await NativeBridge.instance.externalCacheDir()) ??
            Directory.systemTemp.path
      : Directory.systemTemp.path;
  return Directory(p.join(base, 'DriveSyncUpdate'));
}

Future<File> download(
  String url,
  String version,
  void Function(double) onProgress,
) async {
  final dir = await _updateDir();
  if (dir.existsSync()) dir.deleteSync(recursive: true);
  dir.createSync(recursive: true);
  final name = url.split('/').last;
  final out = File(p.join(dir.path, name));
  final client = http.Client();
  try {
    final res = await client.send(http.Request('GET', Uri.parse(url)));
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final total = res.contentLength ?? 0;
    var got = 0;
    final sink = out.openWrite();
    await for (final chunk in res.stream) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) onProgress(got / total);
    }
    await sink.close();
    if (total > 0 && out.lengthSync() != total) {
      throw Exception('download incomplete');
    }
    return out;
  } finally {
    client.close();
  }
}

Future<void> installDownloaded(File file) async {
  if (Platform.isAndroid) {
    final r = await OpenFilex.open(
      file.path,
      type: 'application/vnd.android.package-archive',
    );
    if (r.type != ResultType.done) throw Exception(r.message);
    return;
  }
  if (Platform.isWindows) {
    if (file.path.toLowerCase().endsWith('.exe')) return _runSetup(file);
    return _installWindows(file);
  }
  throw UnsupportedError('Updates are not supported on this platform.');
}

/// Runs the new installer silently; it closes DriveSync, replaces every file
/// and folder of the app, and starts the new version.
Future<void> _runSetup(File setup) async {
  await Process.start(
    setup.path,
    ['/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CLOSEAPPLICATIONS'],
    mode: ProcessStartMode.detached,
  );
  exit(0);
}

/// Unzips the new app next to the download, then hands over to a small
/// script that waits for DriveSync to close, copies every new file, folder
/// and subfolder over the installed app, and starts it again.
Future<void> _installWindows(File zip) async {
  final appDir = File(Platform.resolvedExecutable).parent.path;
  final exeName = p.basename(Platform.resolvedExecutable);
  final newDir = p.join(zip.parent.path, 'new');
  Directory(newDir).createSync(recursive: true);
  // Windows 10+ ships tar.exe, which reads zip files.
  final r = await Process.run('tar', ['-xf', zip.path, '-C', newDir]);
  if (r.exitCode != 0) throw Exception('unzip failed: ${r.stderr}');
  if (!File(p.join(newDir, 'DriveSync.exe')).existsSync() &&
      !File(p.join(newDir, 'drivesync.exe')).existsSync()) {
    throw Exception('the download does not contain DriveSync.exe');
  }
  final newExe = File(p.join(newDir, 'DriveSync.exe')).existsSync()
      ? 'DriveSync.exe'
      : 'drivesync.exe';
  final script = File(p.join(zip.parent.path, 'update.bat'));
  // Only DriveSync's own files are touched: /E adds and overwrites files in
  // every folder and subfolder; only the app's "data" folder is mirrored
  // (old leftovers removed). Nothing else in the folder is ever deleted —
  // the app may sit in a folder like Downloads with the user's own files.
  script.writeAsStringSync('''
@echo off
title Updating DriveSync
:wait
tasklist /FI "PID eq $pid" 2>nul | find "$pid" >nul
if not errorlevel 1 (
  timeout /t 1 /nobreak >nul
  goto wait
)
robocopy "$newDir" "$appDir" /E /R:5 /W:1 /NFL /NDL /NJH /NJS >nul
robocopy "$newDir\\data" "$appDir\\data" /MIR /R:5 /W:1 /NFL /NDL /NJH /NJS >nul
if /I not "$newExe"=="$exeName" (
  if exist "$appDir\\$newExe" (
    del /F /Q "$appDir\\$exeName" >nul 2>&1
    ren "$appDir\\$newExe" "$exeName"
  )
)
start "" "$appDir\\$exeName"
''');
  await Process.start('cmd', [
    '/c',
    'start',
    '"DriveSync update"',
    '/min',
    script.path,
  ], mode: ProcessStartMode.detached);
  exit(0);
}
