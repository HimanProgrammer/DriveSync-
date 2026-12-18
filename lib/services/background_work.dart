import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/sync_models.dart';
import 'native_bridge.dart';
import 'storage_service.dart';

/// Mirrors what DriveSync is doing into Android's foreground-service
/// notification, so scans and uploads keep running after the app is
/// minimised and the user can see their progress from the notification shade.
///
/// Battery: the native service only exists while work is running, and
/// updates are throttled (at most one every [_minGap]) so a fast upload loop
/// doesn't wake the notification system hundreds of times a second.
class BackgroundWork {
  BackgroundWork({NativeBridge? bridge}) : _bridge = bridge ?? NativeBridge.instance;

  final NativeBridge _bridge;
  static const _minGap = Duration(seconds: 2);

  bool _active = false;
  DateTime _lastSent = DateTime.fromMillisecondsSinceEpoch(0);
  String _lastKey = '';
  Timer? _trailing;

  /// Call whenever app state changes. Cheap when nothing changed.
  void update({required SyncStatus sync, ScanProgress? scan, String? optimizing}) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;

    final working = sync.running || scan != null || optimizing != null;
    if (!working) {
      _trailing?.cancel();
      if (_active) {
        _active = false;
        _lastKey = '';
        unawaited(_bridge.backgroundWorkStop());
      }
      return;
    }

    final (title, text, progress) = optimizing != null && !sync.running && scan == null
        ? ('Smart Optimize · tidying your Drive', optimizing, -1)
        : _describe(sync, scan);
    final key = '$title|$text|$progress';
    if (key == _lastKey) return;

    final since = DateTime.now().difference(_lastSent);
    if (_active && since < _minGap) {
      // Coalesce: send the latest state once the gap has passed.
      _trailing?.cancel();
      _trailing = Timer(
        _minGap - since,
        () => update(sync: sync, scan: scan, optimizing: optimizing),
      );
      return;
    }

    _active = true;
    _lastKey = key;
    _lastSent = DateTime.now();
    unawaited(_bridge.backgroundWorkUpdate(title: title, text: text, progress: progress));
  }

  (String, String, int) _describe(SyncStatus sync, ScanProgress? scan) {
    if (sync.running) {
      final done = sync.doneCount;
      final total = sync.tasks.length;
      final totalBytes = sync.totalBytes;
      final sent = sync.tasks.fold<int>(
        0,
        (a, t) => a + (t.state == SyncTaskState.done ? t.file.bytes : t.uploadedBytes),
      );
      final pct = totalBytes == 0 ? -1 : (sent * 100 ~/ totalBytes).clamp(0, 100);
      final current = sync.tasks
          .where((t) => t.state == SyncTaskState.uploading)
          .map((t) => t.file.name)
          .firstOrNull;
      final text = current == null
          ? '$done of $total files backed up'
          : '$done of $total files · uploading $current';
      return ('Backing up to Google Drive${pct >= 0 ? ' · $pct%' : ''}', text, pct);
    }
    final s = scan!;
    return (
      'Scanning storage…',
      '${s.filesSeen} files checked',
      -1,
    );
  }

  void dispose() {
    _trailing?.cancel();
    if (_active) unawaited(_bridge.backgroundWorkStop());
    _active = false;
  }
}
