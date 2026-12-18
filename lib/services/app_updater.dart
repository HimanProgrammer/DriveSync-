import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import 'app_updater_web.dart'
    if (dart.library.io) 'app_updater_io.dart'
    as impl;

/// Where new DriveSync versions are published: the latest GitHub Release of
/// the DriveSync repo. Each release carries:
///   DriveSync-<ver>-phone.apk       (Android, 64-bit)
///   DriveSync-<ver>-old-phones.apk  (Android, 32-bit)
///   DriveSync-<ver>-Windows.zip     (the whole Windows app folder)
const kReleasesApi =
    'https://api.github.com/repos/HimanProgrammer/drivesync-/releases/latest';

class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.notes,
    this.downloadUrl,
    this.sizeBytes,
  });
  final String version;
  final String notes;
  final String? downloadUrl; // null on web: just reload
  final int? sizeBytes;
}

enum UpdateStage {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  installing,
  error,
}

/// Checks for a newer DriveSync and installs it:
/// - Android: downloads the new APK and opens the system installer.
/// - Windows: downloads the new app folder (zip), then — after DriveSync
///   closes — replaces every file, folder and subfolder of the app and
///   starts the new version.
/// - Web: reloads the page to load the newly deployed version.
class AppUpdater extends ChangeNotifier {
  String currentVersion = '';
  UpdateStage stage = UpdateStage.idle;
  UpdateInfo? available;
  double progress = 0;
  String? message;

  Future<void> _loadCurrent() async {
    if (currentVersion.isNotEmpty) return;
    try {
      currentVersion = (await PackageInfo.fromPlatform()).version;
    } catch (_) {
      currentVersion = '0.0.0';
    }
  }

  /// [silent]: don't show "you're up to date" / errors (startup check).
  Future<void> check({bool silent = false}) async {
    if (stage == UpdateStage.checking || stage == UpdateStage.downloading) {
      return;
    }
    await _loadCurrent();
    stage = UpdateStage.checking;
    message = null;
    notifyListeners();
    try {
      final info = kIsWeb ? await impl.checkWeb() : await _checkGitHub();
      if (info != null && isNewer(info.version, currentVersion)) {
        available = info;
        stage = UpdateStage.available;
        message = 'DriveSync ${info.version} is available.';
      } else {
        available = null;
        stage = UpdateStage.upToDate;
        message = 'You have the latest version ($currentVersion).';
      }
    } catch (e) {
      stage = silent ? UpdateStage.idle : UpdateStage.error;
      message = silent ? null : 'Could not check for updates: $e';
    }
    notifyListeners();
  }

  Future<UpdateInfo?> _checkGitHub() async {
    final r = await http
        .get(
          Uri.parse(kReleasesApi),
          headers: {'Accept': 'application/vnd.github+json'},
        )
        .timeout(const Duration(seconds: 20));
    if (r.statusCode == 404) return null; // nothing published yet
    if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
    final m = jsonDecode(r.body) as Map<String, dynamic>;
    final tag = (m['tag_name'] as String? ?? '').replaceFirst(RegExp('^v'), '');
    final assets = (m['assets'] as List? ?? const [])
        .cast<Map<String, dynamic>>();
    final want = impl.assetSuffix(); // e.g. '-phone.apk' / '-Windows.zip'
    Map<String, dynamic>? asset;
    for (final a in assets) {
      if ((a['name'] as String? ?? '').endsWith(want)) asset = a;
    }
    if (asset == null) return null; // no build for this platform
    return UpdateInfo(
      version: tag,
      notes: m['body'] as String? ?? '',
      downloadUrl: asset['browser_download_url'] as String?,
      sizeBytes: (asset['size'] as num?)?.toInt(),
    );
  }

  /// Downloads and installs [available].
  Future<void> install() async {
    final info = available;
    if (info == null) return;
    try {
      if (kIsWeb) {
        impl.reloadWeb();
        return;
      }
      stage = UpdateStage.downloading;
      progress = 0;
      message = 'Downloading DriveSync ${info.version}…';
      notifyListeners();
      final file = await impl.download(info.downloadUrl!, info.version, (p) {
        progress = p;
        notifyListeners();
      });
      stage = UpdateStage.installing;
      message = impl.installingMessage;
      notifyListeners();
      await impl.installDownloaded(file);
    } catch (e) {
      stage = UpdateStage.error;
      message = 'Update failed: $e';
      notifyListeners();
    }
  }
}

/// True when [a] is a higher version than [b] ("1.10.0" > "1.9.3").
bool isNewer(String a, String b) {
  List<int> parts(String v) => v
      .split('+')
      .first
      .split('.')
      .map((x) => int.tryParse(x.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
      .toList();
  final x = parts(a), y = parts(b);
  for (var i = 0; i < 3; i++) {
    final xi = i < x.length ? x[i] : 0, yi = i < y.length ? y[i] : 0;
    if (xi != yi) return xi > yi;
  }
  return false;
}
