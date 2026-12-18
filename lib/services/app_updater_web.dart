import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

import 'app_updater.dart';

String assetSuffix() => '-web';
const installingMessage = 'Reloading…';

/// The deployed site's version.json (written by `flutter build web`).
Future<UpdateInfo?> checkWeb() async {
  final r = await http.get(
    Uri.parse('version.json?t=${DateTime.now().millisecondsSinceEpoch}'),
  );
  if (r.statusCode != 200) return null;
  final m = jsonDecode(r.body) as Map<String, dynamic>;
  final v = m['version'] as String?;
  if (v == null) return null;
  return UpdateInfo(version: v, notes: '');
}

void reloadWeb() => web.window.location.reload();

Future<Object> download(String url, String v, void Function(double) p) async =>
    throw UnsupportedError('web');
Future<void> installDownloaded(Object file) async {}
