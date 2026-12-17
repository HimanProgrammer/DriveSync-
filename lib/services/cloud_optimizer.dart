import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:googleapis/drive/v3.dart' as gdrive;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/storage_models.dart';
import '../models/sync_models.dart';
import 'drive_service.dart';
import 'photo_compressor.dart';
import 'settings_service.dart';
import 'sync_engine.dart';

/// Smart Optimize: tidies DriveSync's Drive folder in the background whenever
/// the device has spare time, folder by folder:
///
/// 1. Duplicates — identical copies (same checksum + size, e.g. the same
///    photo backed up from phone and PC) go to Drive's trash, keeping the
///    oldest. Trash is recoverable for 30 days.
/// 2. By type — each upload gets a shortcut in `DriveSync/By type/<Photos|
///    Videos|…>`. Originals stay in their mirrored folder, so restores and
///    "already uploaded?" checks keep working.
/// 3. Photos — if "Compress photos" is on, large JPEGs already in Drive are
///    shrunk (a few per run).
/// 4. Free up space — backed-up files still on this device, whose Drive copy
///    is verified, are listed on the Cleanup screen grouped by drive/folder.
///    Nothing local is deleted until the user confirms there.
///
/// It only runs when idle: Drive connected, no upload or scan running, on an
/// unmetered connection, and at most once every [interval]. Any upload or
/// scan that starts makes it stop at the next item.
class CloudOptimizer extends ChangeNotifier {
  CloudOptimizer({required this.sync, required this.settings});

  final SyncEngine sync;
  final SettingsService settings;

  static const interval = Duration(hours: 6);
  static const _kLastRun = 'dv.optimizer.lastRun';
  static const _kLastSummary = 'dv.optimizer.lastSummary';
  static const _sortLimitPerRun = 300;
  static const _compressLimitPerRun = 15;
  static const _cleanupCheckLimitPerRun = 300;

  bool _running = false;
  bool _stop = false;
  String? _status;
  DateTime? _lastRun;
  String? _lastSummary;
  bool _loaded = false;

  bool get running => _running;
  String? get status => _status;
  DateTime? get lastRun => _lastRun;
  String? get lastSummary => _lastSummary;

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    final p = await SharedPreferences.getInstance();
    _lastRun = DateTime.tryParse(p.getString(_kLastRun) ?? '');
    _lastSummary = p.getString(_kLastSummary);
    notifyListeners();
  }

  /// Called on a timer. Runs only if it's due and the device is idle.
  Future<void> maybeRun({required bool Function() idle}) async {
    await _load();
    if (_running || !settings.value.smartOptimize || !idle()) return;
    final last = _lastRun;
    if (last != null && DateTime.now().difference(last) < interval) return;
    await run(idle: idle);
  }

  /// Stops at the next item (e.g. the user started a backup).
  void stop() => _stop = true;

  Future<void> run({required bool Function() idle}) async {
    await _load();
    final drive = sync.drive;
    if (_running || drive == null) return;
    _running = true;
    _stop = false;
    _set('Smart Optimize: reading your Drive…');

    var dupes = 0, dupeBytes = 0, sorted = 0, shrunk = 0, shrunkBytes = 0;
    var offered = 0;
    bool halted() => _stop || !idle();

    try {
      final files = await drive.listAppFiles();

      // 1. Duplicates.
      final trashed = <String>{};
      final groups = <String, List<gdrive.File>>{};
      for (final f in files) {
        final md5 = f.md5Checksum;
        if (md5 == null || (f.size ?? '0') == '0') continue;
        (groups['$md5:${f.size}'] ??= []).add(f);
      }
      for (final group in groups.values.where((g) => g.length > 1)) {
        if (halted()) break;
        // listAppFiles is ordered by createdTime: keep the first (oldest).
        final keep = group.first;
        for (final copy in group.skip(1)) {
          if (halted()) break;
          _set('Removing duplicate: ${copy.name}');
          try {
            // Remember the duplicate's source path on the kept copy, so the
            // next backup sees it's already in Drive instead of re-uploading.
            final source = copy.appProperties?['dvSourcePath'];
            if (source != null) {
              await drive.setAppProperties(keep.id!, {
                DriveService.aliasKey(source): '1',
              });
            }
            await drive.trash(copy.id!);
            trashed.add(copy.id!);
            dupes++;
            dupeBytes += int.tryParse(copy.size ?? '') ?? 0;
          } catch (e) {
            debugPrint('DriveSync optimizer: trash failed: $e');
          }
        }
      }
      if (trashed.isNotEmpty && !halted()) {
        // Shortcuts pointing at a trashed duplicate would be dead links.
        for (final sc in await drive.listShortcuts()) {
          if (trashed.contains(sc.shortcutDetails?.targetId)) {
            try {
              await drive.trash(sc.id!);
            } catch (_) {}
          }
        }
      }

      // 2. Sort into "By type" folders.
      final live = files.where((f) => !trashed.contains(f.id)).toList();
      for (final f in live) {
        if (halted() || sorted >= _sortLimitPerRun) break;
        if (f.appProperties?['dvSorted'] == '1') continue;
        final type = _typeFolder(f);
        _set('Sorting into $type: ${f.name}');
        try {
          final folder = await drive.ensureByTypeFolder(type);
          await drive.createShortcut(
            targetId: f.id!,
            parentId: folder,
            name: f.name ?? 'file',
          );
          await drive.setAppProperties(f.id!, {'dvSorted': '1'});
          sorted++;
        } catch (e) {
          debugPrint('DriveSync optimizer: sort failed: $e');
        }
      }

      // 3. Shrink large photos already in Drive.
      if (settings.value.compressPhotos) {
        for (final f in live) {
          if (halted() || shrunk >= _compressLimitPerRun) break;
          final size = int.tryParse(f.size ?? '') ?? 0;
          if (f.appProperties?['dvCompressed'] == '1') continue;
          if (!PhotoCompressor.isCandidate(f.name ?? '', size)) continue;
          _set('Compressing photo: ${f.name}');
          try {
            final original = Uint8List.fromList(await drive.downloadBytes(f.id!));
            final smaller = await PhotoCompressor.compress(original);
            if (smaller == null) {
              await drive.setAppProperties(f.id!, {'dvCompressed': 'skip'});
              continue;
            }
            await drive.replaceContent(
              fileId: f.id!,
              bytes: smaller,
              mimeType: 'image/jpeg',
              props: {
                'dvCompressed': '1',
                'dvOrigSize': f.appProperties?['dvOrigSize'] ?? '$size',
              },
            );
            shrunk++;
            shrunkBytes += size - smaller.length;
          } catch (e) {
            debugPrint('DriveSync optimizer: compress failed: $e');
          }
        }
      }

      // 4. Free up space on this device (review first — nothing deleted here).
      if (sync.canDeleteLocalFiles && !halted()) {
        final bySource = <String, gdrive.File>{
          for (final f in live)
            if (f.appProperties?['dvSourcePath'] != null)
              f.appProperties!['dvSourcePath']!: f,
        };
        final seen = <String>{};
        var checked = 0;
        for (final record in sync.history()) {
          if (halted() || checked >= _cleanupCheckLimitPerRun) break;
          if (!record.succeeded || !seen.add(record.path)) continue;
          final remote = bySource[record.path];
          if (remote == null) continue;
          checked++;
          if (!await sync.localExists(record.path)) continue;
          // Verified: Drive holds a copy of this exact file.
          final remoteSize = int.tryParse(remote.size ?? '') ?? -1;
          final origSize =
              int.tryParse(remote.appProperties?['dvOrigSize'] ?? '') ?? -1;
          if (remoteSize != record.bytes && origSize != record.bytes) continue;
          final task = SyncTask(
            file: FileEntry(
              path: record.path,
              name: record.name,
              bytes: record.bytes,
              modified: record.uploadedAt,
              category: record.category,
            ),
            state: SyncTaskState.done,
            driveFileId: remote.id,
          );
          if (sync.offerForCleanup(task)) offered++;
        }
      }

      final parts = <String>[
        if (dupes > 0) '$dupes duplicate(s) trashed (${formatBytes(dupeBytes)})',
        if (sorted > 0) '$sorted file(s) sorted by type',
        if (shrunk > 0) '$shrunk photo(s) compressed (${formatBytes(shrunkBytes)} saved)',
        if (offered > 0) '$offered file(s) ready to free up',
      ];
      final halt = halted();
      _lastSummary = halt
          ? 'Paused for your backup — continues next idle time. '
                '${parts.join(', ')}'
          : parts.isEmpty
          ? 'Drive is already tidy.'
          : parts.join(', ');
      if (!halt) _lastRun = DateTime.now();
      final p = await SharedPreferences.getInstance();
      if (_lastRun != null) {
        await p.setString(_kLastRun, _lastRun!.toIso8601String());
      }
      await p.setString(_kLastSummary, _lastSummary!);
    } catch (e) {
      _lastSummary = 'Smart Optimize could not finish: $e';
    } finally {
      _running = false;
      _status = null;
      notifyListeners();
    }
  }

  void _set(String s) {
    _status = s;
    notifyListeners();
  }

  static String _typeFolder(gdrive.File f) {
    final category = f.appProperties?['dvCategory'];
    switch (category) {
      case 'images':
        return 'Photos';
      case 'videos':
        return 'Videos';
      case 'audio':
        return 'Music';
      case 'documents':
        return 'Documents';
      case 'archives':
        return 'Archives';
      case 'apps':
        return 'Apps';
      case 'code':
        return 'Code';
    }
    final mime = f.mimeType ?? '';
    if (mime.startsWith('image/')) return 'Photos';
    if (mime.startsWith('video/')) return 'Videos';
    if (mime.startsWith('audio/')) return 'Music';
    if (mime.contains('pdf') || mime.startsWith('text/') ||
        mime.contains('document') || mime.contains('sheet') ||
        mime.contains('presentation')) {
      return 'Documents';
    }
    if (mime.contains('zip') || mime.contains('rar') || mime.contains('7z') ||
        mime.contains('tar') || mime.contains('gzip')) {
      return 'Archives';
    }
    if (mime.contains('android.package') || mime.contains('executable')) {
      return 'Apps';
    }
    return 'Other';
  }
}
