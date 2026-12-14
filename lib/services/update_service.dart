import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

/// A newer Android build published on the GitHub release.
class AppUpdate {
  const AppUpdate({required this.buildNumber, required this.apkUrl});
  final int buildNumber;
  final String apkUrl;
}

/// Checks the `android-latest` GitHub release for a newer APK. CI uploads a
/// `version.json` next to the APKs with the build number it stamped into
/// them, so comparing it to this install's build number is enough.
class UpdateService {
  static const _versionUrl =
      'https://github.com/HimanProgrammer/DriveSync-/releases/download/'
      'android-latest/version.json';

  /// Null when not on Android, offline, or already up to date.
  static Future<AppUpdate?> check() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final info = await PackageInfo.fromPlatform();
      final installed = int.tryParse(info.buildNumber) ?? 0;
      final r = await http
          .get(Uri.parse(_versionUrl))
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return null;
      final m = jsonDecode(r.body) as Map<String, dynamic>;
      final latest = (m['buildNumber'] as num?)?.toInt() ?? 0;
      final apk = m['apkUrl'] as String?;
      if (apk == null || latest <= installed) return null;
      return AppUpdate(buildNumber: latest, apkUrl: apk);
    } catch (e) {
      debugPrint('DriveSync: update check skipped: $e');
      return null;
    }
  }
}
