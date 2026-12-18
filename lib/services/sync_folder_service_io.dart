import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:googleapis/drive/v3.dart' as gdrive;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watcher/watcher.dart';

import '../models/sync_folder_models.dart';
import 'drive_service.dart';
import 'sync_folder_service.dart';

SyncFolderService createSyncFolderService() => IoSyncFolderService();

const _manifestFileName = '.drivesync-manifest.json';
const _skipNames = {
  _manifestFileName,
  '.git',
  'node_modules',
  'desktop.ini',
  'thumbs.db',
  '.ds_store',
};

/// Marks an in-progress download; never itself treated as a syncable file.
const _tempSuffix = '.drivesync.tmp';

/// A `.tmp` file left behind by an interrupted download older than this is
/// assumed abandoned (the app crashed, or was killed mid-transfer) and is
/// swept away rather than sitting there taking up space indefinitely.
const _staleTempAge = Duration(hours: 1);

const _kFilesOnDemand = 'sync_folder.files_on_demand';

/// Runs async jobs one after another, so a sync pass and a user action
/// ("open", "free up space") never edit the manifest at the same time.
class _Mutex {
  Future<void> _last = Future.value();
  Future<T> run<T>(Future<T> Function() job) {
    final prev = _last;
    final done = Completer<void>();
    _last = done.future;
    return prev.then((_) => job()).whenComplete(done.complete);
  }
}

/// See [SyncFolderService] for the behavioural contract. Active on Windows
/// desktop and Android; other IO targets report [isSupported] == false and
/// refuse [enable].
class IoSyncFolderService extends ChangeNotifier implements SyncFolderService {
  DriveService? _drive;
  DirectoryWatcher? _watcher;
  StreamSubscription<WatchEvent>? _watchSub;
  Timer? _pollTimer;
  Timer? _debounce;

  bool _enabled = false;
  String? _localPath;
  bool _syncing = false;
  DateTime? _lastSyncAt;
  String? _lastError;
  int _pendingCount = 0;
  final List<SyncFolderEvent> _events = [];
  Map<String, SyncFileRecord> _manifest = {};
  final _mutex = _Mutex();

  /// Every folder/subfolder seen in Drive on the last pass (relative paths).
  final Set<String> _remoteFolders = {};

  /// Set for one pass by [downloadAll]: online-only files are downloaded.
  bool _downloadAllNow = false;

  /// What the last pass did, e.g. {downloadChanged: 3, uploadNew: 1}.
  Map<SyncFolderAction, int> _lastSummary = const {};
  @override
  Map<SyncFolderAction, int> get lastSummary => _lastSummary;

  @override
  Future<Map<SyncFolderAction, int>> updateAll() async {
    await syncNow();
    return _lastSummary;
  }

  @override
  Future<Map<SyncFolderAction, int>> downloadAll() async {
    _downloadAllNow = true;
    try {
      await syncNow();
    } finally {
      _downloadAllNow = false;
    }
    return _lastSummary;
  }

  bool _filesOnDemand = true;

  IoSyncFolderService() {
    SharedPreferences.getInstance().then((prefs) {
      _filesOnDemand = prefs.getBool(_kFilesOnDemand) ?? true;
      notifyListeners();
    });
  }

  @override
  bool get filesOnDemand => _filesOnDemand;

  @override
  Future<void> setFilesOnDemand(bool value) async {
    _filesOnDemand = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kFilesOnDemand, value);
    // Turning it off downloads every online-only file on the next pass.
    unawaited(syncNow());
  }

  @override
  List<SyncFileRecord> get files => _manifest.values.toList()
    ..sort(
      (a, b) =>
          a.relativePath.toLowerCase().compareTo(b.relativePath.toLowerCase()),
    );

  @override
  bool get isSupported => !kIsWeb && (Platform.isWindows || Platform.isAndroid);

  @override
  bool get enabled => _enabled;

  @override
  String? get localPath => _localPath;

  @override
  String get suggestedLocalPath {
    if (Platform.isWindows) {
      final home = Platform.environment['USERPROFILE'] ?? '';
      return home.isEmpty ? '' : p.join(home, 'Documents', 'DriveSync');
    }
    if (Platform.isAndroid) {
      // The public shared-storage root — the same place a phone's Files app
      // shows folders like DCIM and Download.
      return p.join('/storage/emulated/0', 'DriveSync');
    }
    return '';
  }

  @override
  bool get isSyncing => _syncing;

  @override
  DateTime? get lastSyncAt => _lastSyncAt;

  @override
  String? get lastError => _lastError;

  @override
  int get pendingCount => _pendingCount;

  @override
  List<SyncFolderEvent> get recentEvents => List.unmodifiable(_events);

  @override
  void attachDrive(DriveService? drive) {
    _drive = drive;
    notifyListeners();
  }

  @override
  Future<void> enable(String localPath) async {
    if (!isSupported) {
      throw UnsupportedError(
        'Sync Folder is only available on Windows desktop and Android.',
      );
    }
    final dir = Directory(localPath);
    await dir.create(recursive: true);

    _localPath = localPath;
    _enabled = true;
    _lastError = null;
    await _loadManifest();
    notifyListeners();

    _watcher = DirectoryWatcher(localPath);
    _watchSub = _watcher!.events.listen((_) => _scheduleDebouncedSync());
    _pollTimer = Timer.periodic(const Duration(minutes: 2), (_) => syncNow());

    unawaited(syncNow());
  }

  @override
  Future<void> disable() async {
    _enabled = false;
    await _watchSub?.cancel();
    _watchSub = null;
    _watcher = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    _debounce?.cancel();
    _debounce = null;
    notifyListeners();
  }

  void _scheduleDebouncedSync() {
    _debounce?.cancel();
    // Batches a burst of file events (e.g. a big copy-paste) into one pass
    // instead of racing a sync per file.
    _debounce = Timer(const Duration(seconds: 3), () => syncNow());
  }

  @override
  Future<void> syncNow() async {
    if (!_enabled || _syncing) return;
    _syncing = true;
    notifyListeners();
    await _mutex.run(_syncPass);
  }

  Future<void> _syncPass() async {
    final drive = _drive;
    final localPath = _localPath;
    if (!_enabled || drive == null || localPath == null) {
      _syncing = false;
      notifyListeners();
      return;
    }

    _lastError = null;
    notifyListeners();

    try {
      final eventsBefore = _events.length;
      final firstEvent = _events.isEmpty ? null : _events.first;
      await _inBackground(_cleanupStaleTempFilesSync, localPath);
      final rootId = await drive.ensureSyncFolder(const []);
      final local = await _inBackground(_scanLocalSync, localPath);
      _remoteFolders.clear();
      final remote = await _scanRemote(drive, rootId, '');

      // Folders and subfolders too, even empty ones: every Drive folder
      // exists here, and every local folder exists in Drive.
      for (final f in _remoteFolders) {
        final d = Directory(p.joinAll([localPath, ...f.split('/')]));
        if (!d.existsSync()) d.createSync(recursive: true);
      }
      final localDirs = await _inBackground(_scanLocalDirsSync, localPath);
      for (final f in localDirs) {
        if (!_remoteFolders.contains(f)) {
          await drive.ensureSyncFolder(f.split('/'));
        }
      }

      final allPaths = {...local.keys, ...remote.keys, ..._manifest.keys};
      _pendingCount = allPaths.length;
      notifyListeners();

      final nextManifest = <String, SyncFileRecord>{};
      for (final path in allPaths) {
        final l = local[path];
        final r = remote[path];
        final prior = _manifest[path];
        try {
          var updated = await _resolveOne(
            drive: drive,
            localPath: localPath,
            relativePath: path,
            localFile: l,
            remoteFile: r,
            prior: prior,
          );
          if (updated != null && prior?.pinned == true) {
            updated = updated.copyWith(pinned: true);
          }
          if (updated != null) nextManifest[path] = updated;
        } catch (e) {
          // One bad file must not stop the whole pass; keep what we knew.
          _log(path, SyncFolderAction.unchanged, error: e.toString());
          if (prior != null) nextManifest[path] = prior;
        }
      }

      _manifest = nextManifest;
      await _saveManifest();
      _lastSyncAt = DateTime.now();
      _summaryFrom(eventsBefore, firstEvent);
    } catch (e) {
      _lastError = e.toString();
    } finally {
      _syncing = false;
      _pendingCount = 0;
      notifyListeners();
    }
  }

  /// Decides and applies the action for one relative path, returning its new
  /// manifest record (or null if the file no longer exists on either side).
  Future<SyncFileRecord?> _resolveOne({
    required DriveService drive,
    required String localPath,
    required String relativePath,
    required _LocalFile? localFile,
    required gdrive.File? remoteFile,
    required SyncFileRecord? prior,
  }) async {
    final absPath = p.join(localPath, relativePath);
    final remoteModifiedMs = remoteFile?.modifiedTime?.millisecondsSinceEpoch;
    final remoteSize = int.tryParse(remoteFile?.size ?? '');

    // Present nowhere: nothing to do, drop from the manifest.
    if (localFile == null && remoteFile == null) return null;

    // ── Files On-Demand ────────────────────────────────────────────────
    if (prior != null && prior.onlineOnly) {
      if (remoteFile == null) {
        // Deleted in Drive. Nothing was ever on disk, so nothing to remove —
        // unless a new local file now sits at that name, which is new data.
        if (localFile == null) {
          _log(relativePath, SyncFolderAction.deleteLocal);
          return null;
        }
        return _upload(
          drive,
          localPath,
          relativePath,
          SyncFolderAction.uploadNew,
        );
      }
      if (localFile == null) {
        // The normal online-only state: missing locally on purpose.
        if (prior.pinned || !_filesOnDemand || _downloadAllNow) {
          return _download(
            drive,
            localPath,
            relativePath,
            remoteFile,
            SyncFolderAction.downloadNew,
          );
        }
        return prior.copyWith(
          remoteId: remoteFile.id,
          remoteModifiedMs: remoteModifiedMs,
          remoteSize: remoteSize,
        );
      }
      // A local file appeared at an online-only path (downloaded outside
      // the app, or copied in). Same size → it's the same file.
      if (localFile.size == remoteSize) {
        return SyncFileRecord(
          relativePath: relativePath,
          localModifiedMs: localFile.modifiedMs,
          localSize: localFile.size,
          remoteId: remoteFile.id,
          remoteModifiedMs: remoteModifiedMs,
          remoteSize: remoteSize,
        );
      }
      // Different content: treat it as a local edit of that file.
      prior = prior.copyWith(localModifiedMs: -1, onlineOnly: false);
    }

    // First time this path is seen on both sides with matching size: it's
    // already the same file, not a conflict.
    if (prior == null &&
        localFile != null &&
        remoteFile != null &&
        localFile.size == remoteSize) {
      return SyncFileRecord(
        relativePath: relativePath,
        localModifiedMs: localFile.modifiedMs,
        localSize: localFile.size,
        remoteId: remoteFile.id,
        remoteModifiedMs: remoteModifiedMs,
        remoteSize: remoteSize,
      );
    }

    // New on one side only.
    if (localFile != null && remoteFile == null && prior?.remoteId == null) {
      return _upload(
        drive,
        localPath,
        relativePath,
        SyncFolderAction.uploadNew,
      );
    }
    if (remoteFile != null &&
        localFile == null &&
        prior?.localModifiedMs == null) {
      if (_filesOnDemand && !_downloadAllNow) {
        _log(relativePath, SyncFolderAction.madeOnlineOnly);
        return SyncFileRecord(
          relativePath: relativePath,
          remoteId: remoteFile.id,
          remoteModifiedMs: remoteModifiedMs,
          remoteSize: remoteSize,
          onlineOnly: true,
        );
      }
      return _download(
        drive,
        localPath,
        relativePath,
        remoteFile,
        SyncFolderAction.downloadNew,
      );
    }

    // Was synced before; now missing on one side — the other side deleted it.
    if (localFile == null &&
        remoteFile != null &&
        prior?.localModifiedMs != null) {
      await drive.trash(remoteFile.id!);
      _log(relativePath, SyncFolderAction.deleteRemote);
      return null;
    }
    if (remoteFile == null && localFile != null && prior?.remoteId != null) {
      await File(absPath).delete();
      _log(relativePath, SyncFolderAction.deleteLocal);
      return null;
    }

    // Present on both sides.
    if (localFile != null && remoteFile != null) {
      final localChanged =
          prior == null || prior.localModifiedMs != localFile.modifiedMs;
      final remoteChanged =
          prior == null || prior.remoteModifiedMs != remoteModifiedMs;

      if (!localChanged && !remoteChanged) {
        _log(relativePath, SyncFolderAction.unchanged);
        return SyncFileRecord(
          relativePath: relativePath,
          localModifiedMs: localFile.modifiedMs,
          localSize: localFile.size,
          remoteId: remoteFile.id,
          remoteModifiedMs: remoteModifiedMs,
          remoteSize: remoteSize,
        );
      }
      if (localChanged && !remoteChanged) {
        return _upload(
          drive,
          localPath,
          relativePath,
          SyncFolderAction.uploadChanged,
          existingFileId: remoteFile.id,
        );
      }
      if (remoteChanged && !localChanged) {
        return _download(
          drive,
          localPath,
          relativePath,
          remoteFile,
          SyncFolderAction.downloadChanged,
        );
      }

      // Both changed since the last pass: never silently pick one. Keep the
      // remote version at the original name, and preserve the local edit as
      // a clearly-named sibling that also gets uploaded, so nothing is lost.
      return _resolveConflict(drive, localPath, relativePath, remoteFile);
    }

    return prior;
  }

  // ── User actions (Files On-Demand) ─────────────────────────────────

  @override
  Future<String> ensureLocal(String relativePath) => _mutex.run(() async {
    final drive = _requireDrive();
    final root = _localPath!;
    final abs = p.join(root, relativePath);
    final rec = _manifest[relativePath];
    if (File(abs).existsSync()) return abs;
    if (rec?.remoteId == null) {
      throw StateError('"$relativePath" is not in Drive or on this device.');
    }
    final remote = await drive.getFileMeta(rec!.remoteId!);
    final updated = await _download(
      drive,
      root,
      relativePath,
      remote,
      SyncFolderAction.downloadedOnOpen,
    );
    _manifest[relativePath] = updated.copyWith(pinned: rec.pinned);
    await _saveManifest();
    notifyListeners();
    return abs;
  });

  @override
  Future<void> freeUpSpace(String relativePath) => _mutex.run(() async {
    await _freeUpOne(relativePath);
    await _saveManifest();
    notifyListeners();
  });

  @override
  Future<int> freeUpAll() => _mutex.run(() async {
    var freed = 0;
    for (final rec in _manifest.values.toList()) {
      if (rec.onlineOnly || rec.pinned || rec.remoteId == null) continue;
      try {
        freed += await _freeUpOne(rec.relativePath);
      } catch (e) {
        _log(rec.relativePath, SyncFolderAction.freedUpSpace, error: '$e');
      }
    }
    await _saveManifest();
    notifyListeners();
    return freed;
  });

  @override
  Future<void> setPinned(String relativePath, bool pinned) async {
    await _mutex.run(() async {
      final rec = _manifest[relativePath];
      if (rec == null) return;
      _manifest[relativePath] = rec.copyWith(pinned: pinned);
      await _saveManifest();
      notifyListeners();
    });
    if (pinned) await ensureLocal(relativePath);
  }

  @override
  Future<List<String>> pendingUploads() async {
    final root = _localPath;
    if (root == null) return const [];
    final local = await _inBackground(_scanLocalSync, root);
    final out = <String>[];
    local.forEach((path, f) {
      final rec = _manifest[path];
      if (rec == null ||
          rec.remoteId == null ||
          (!rec.onlineOnly && rec.localModifiedMs != f.modifiedMs)) {
        out.add(path);
      }
    });
    out.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return out;
  }

  @override
  Future<void> deleteEverywhere(String relativePath) => _mutex.run(() async {
    final drive = _requireDrive();
    var rec = _manifest[relativePath];
    final file = File(p.join(_localPath!, relativePath));
    // Never delete permanently: a file Drive doesn't have yet is uploaded
    // first, so it can land in Drive's trash and be restored from there.
    if (rec?.remoteId == null && file.existsSync()) {
      rec = await _upload(
        drive,
        _localPath!,
        relativePath,
        SyncFolderAction.uploadNew,
      );
    }
    if (rec?.remoteId != null) await drive.trash(rec!.remoteId!);
    if (file.existsSync()) await file.delete();
    _manifest.remove(relativePath);
    _log(relativePath, SyncFolderAction.deleteRemote);
    await _saveManifest();
    notifyListeners();
  });

  /// Returns the bytes released. Uploads first if the local copy has
  /// changes Drive doesn't have yet, so freeing up space never loses data.
  Future<int> _freeUpOne(String relativePath) async {
    final drive = _requireDrive();
    final root = _localPath!;
    var rec = _manifest[relativePath];
    final file = File(p.join(root, relativePath));
    if (rec == null || rec.onlineOnly || !file.existsSync()) return 0;
    final stat = file.statSync();
    if (rec.remoteId == null ||
        stat.modified.millisecondsSinceEpoch != rec.localModifiedMs) {
      rec = await _upload(
        drive,
        root,
        relativePath,
        rec.remoteId == null
            ? SyncFolderAction.uploadNew
            : SyncFolderAction.uploadChanged,
        existingFileId: rec.remoteId,
      );
    }
    await file.delete();
    _manifest[relativePath] = SyncFileRecord(
      relativePath: relativePath,
      remoteId: rec.remoteId,
      remoteModifiedMs: rec.remoteModifiedMs,
      remoteSize: rec.remoteSize,
      onlineOnly: true,
    );
    _log(relativePath, SyncFolderAction.freedUpSpace);
    return stat.size;
  }

  DriveService _requireDrive() {
    final drive = _drive;
    if (drive == null || _localPath == null) {
      throw StateError('Connect Google Drive and turn on Sync Folder first.');
    }
    return drive;
  }

  Future<SyncFileRecord> _upload(
    DriveService drive,
    String localPath,
    String relativePath,
    SyncFolderAction action, {
    String? existingFileId,
  }) async {
    final absPath = p.join(localPath, relativePath);
    final file = File(absPath);
    final stat = await file.stat();
    final segments = p
        .split(p.dirname(relativePath))
        .where((s) => s != '.')
        .toList();
    final folderId = await drive.ensureSyncFolder(segments);
    final result = await drive.upload(
      name: p.basename(relativePath),
      length: stat.size,
      content: file.openRead(),
      parentId: folderId,
      existingFileId: existingFileId,
    );
    _log(relativePath, action);
    return SyncFileRecord(
      relativePath: relativePath,
      localModifiedMs: stat.modified.millisecondsSinceEpoch,
      localSize: stat.size,
      remoteId: result.fileId,
      remoteModifiedMs: DateTime.now().millisecondsSinceEpoch,
      remoteSize: result.bytes,
    );
  }

  Future<SyncFileRecord> _download(
    DriveService drive,
    String localPath,
    String relativePath,
    gdrive.File remoteFile,
    SyncFolderAction action,
  ) async {
    final absPath = p.join(localPath, relativePath);
    await Directory(p.dirname(absPath)).create(recursive: true);

    // Download to a temp file first and rename into place only once complete
    // — an interrupted download (crash, network drop) then leaves a `.tmp`
    // file behind instead of a half-written file the next pass would treat
    // as the real, synced copy.
    final tempPath = '$absPath$_tempSuffix';
    final stream = await drive.downloadFile(remoteFile.id!);
    final sink = File(tempPath).openWrite();
    try {
      await stream.pipe(sink);
    } catch (e) {
      await File(tempPath).delete().catchError((_) => File(tempPath));
      rethrow;
    }
    await File(tempPath).rename(absPath);
    final stat = await File(absPath).stat();
    _log(relativePath, action);
    return SyncFileRecord(
      relativePath: relativePath,
      localModifiedMs: stat.modified.millisecondsSinceEpoch,
      localSize: stat.size,
      remoteId: remoteFile.id,
      remoteModifiedMs: remoteFile.modifiedTime?.millisecondsSinceEpoch,
      remoteSize: int.tryParse(remoteFile.size ?? ''),
    );
  }

  Future<SyncFileRecord> _resolveConflict(
    DriveService drive,
    String localPath,
    String relativePath,
    gdrive.File remoteFile,
  ) async {
    final ext = p.extension(relativePath);
    final base = p.basenameWithoutExtension(relativePath);
    final dir = p.dirname(relativePath);
    final stamp = DateFormatStamp.now();
    final conflictRelative = p.join(
      dir == '.' ? '' : dir,
      '$base (conflict copy $stamp)$ext',
    );

    // Move the local edit aside, then bring the local tree back in line with
    // Drive's version at the original name.
    final absOriginal = p.join(localPath, relativePath);
    final absConflict = p.join(localPath, conflictRelative);
    await File(absOriginal).rename(absConflict);
    await _download(
      drive,
      localPath,
      relativePath,
      remoteFile,
      SyncFolderAction.downloadChanged,
    );
    await _upload(
      drive,
      localPath,
      conflictRelative,
      SyncFolderAction.conflictKeepBoth,
    );

    _log(relativePath, SyncFolderAction.conflictKeepBoth);
    final stat = await File(absOriginal).stat();
    return SyncFileRecord(
      relativePath: relativePath,
      localModifiedMs: stat.modified.millisecondsSinceEpoch,
      localSize: stat.size,
      remoteId: remoteFile.id,
      remoteModifiedMs: remoteFile.modifiedTime?.millisecondsSinceEpoch,
      remoteSize: int.tryParse(remoteFile.size ?? ''),
    );
  }

  /// Counts the actions logged since [firstBefore] was the newest event.
  void _summaryFrom(int _, SyncFolderEvent? firstBefore) {
    final out = <SyncFolderAction, int>{};
    for (final e in _events) {
      if (identical(e, firstBefore)) break;
      if (e.action == SyncFolderAction.unchanged || e.error != null) continue;
      out[e.action] = (out[e.action] ?? 0) + 1;
    }
    _lastSummary = out;
  }

  void _log(String relativePath, SyncFolderAction action, {String? error}) {
    _events.insert(
      0,
      SyncFolderEvent(relativePath: relativePath, action: action, error: error),
    );
    if (_events.length > 200) _events.removeRange(200, _events.length);
  }

  Future<Map<String, gdrive.File>> _scanRemote(
    DriveService drive,
    String folderId,
    String prefix,
  ) async {
    final out = <String, gdrive.File>{};
    final entries = await drive.listFolder(folderId);
    for (final entry in entries) {
      final relative = prefix.isEmpty ? entry.name! : '$prefix/${entry.name}';
      if (entry.mimeType == 'application/vnd.google-apps.folder') {
        _remoteFolders.add(relative);
        out.addAll(await _scanRemote(drive, entry.id!, relative));
      } else {
        out[relative] = entry;
      }
    }
    return out;
  }

  Future<void> _loadManifest() async {
    final file = _manifestFile;
    if (file == null || !file.existsSync()) {
      _manifest = {};
      return;
    }
    try {
      final raw = jsonDecode(await file.readAsString()) as List;
      _manifest = {
        for (final m in raw.cast<Map<String, dynamic>>())
          SyncFileRecord.fromJson(m).relativePath: SyncFileRecord.fromJson(m),
      };
    } catch (e) {
      debugPrint('DriveSync: unreadable sync manifest, starting fresh ($e)');
      _manifest = {};
    }
  }

  Future<void> _saveManifest() async {
    final file = _manifestFile;
    if (file == null) return;
    await file.writeAsString(
      jsonEncode([for (final r in _manifest.values) r.toJson()]),
    );
  }

  File? get _manifestFile {
    final path = _localPath;
    if (path == null) return null;
    return File(p.join(path, _manifestFileName));
  }

  @override
  void dispose() {
    _watchSub?.cancel();
    _pollTimer?.cancel();
    _debounce?.cancel();
    super.dispose();
  }
}

/// Top-level so the closure sent to the isolate captures only [arg] — a
/// closure inside a method would drag along non-sendable locals (the Drive
/// client) and fail.
Future<R> _inBackground<R>(R Function(String) fn, String arg) =>
    Isolate.run(() => fn(arg));

// Run in a background isolate (pure dart:io) so big folders never freeze
// the UI.
/// Deletes any `.drivesync.tmp` file older than [_staleTempAge] — the
/// remains of a download that never finished. Never touches anything else,
/// so this stays purely a cleanup of DriveSync's own scratch files.
void _cleanupStaleTempFilesSync(String root) {
  final dir = Directory(root);
  if (!dir.existsSync()) return;
  final cutoff = DateTime.now().subtract(_staleTempAge);
  final queue = <Directory>[dir];
  while (queue.isNotEmpty) {
    final current = queue.removeLast();
    List<FileSystemEntity> entries;
    try {
      entries = current.listSync(followLinks: false);
    } on FileSystemException {
      continue;
    }
    for (final e in entries) {
      if (e is Directory) {
        queue.add(e);
      } else if (e is File && e.path.endsWith(_tempSuffix)) {
        try {
          if (e.statSync().modified.isBefore(cutoff)) {
            e.deleteSync();
          }
        } on FileSystemException {
          // Already gone, or briefly locked — either way, next pass
          // catches it.
        }
      }
    }
  }
}

/// Every folder and subfolder under [root], as relative '/' paths.
Set<String> _scanLocalDirsSync(String root) {
  final out = <String>{};
  final dir = Directory(root);
  if (!dir.existsSync()) return out;
  final queue = <Directory>[dir];
  while (queue.isNotEmpty) {
    final current = queue.removeLast();
    List<FileSystemEntity> entries;
    try {
      entries = current.listSync(followLinks: false);
    } on FileSystemException {
      continue;
    }
    for (final e in entries) {
      if (e is! Directory) continue;
      final name = p.basename(e.path);
      if (_skipNames.contains(name.toLowerCase())) continue;
      out.add(p.relative(e.path, from: root).replaceAll(r'\', '/'));
      queue.add(e);
    }
  }
  return out;
}

Map<String, _LocalFile> _scanLocalSync(String root) {
  final dir = Directory(root);
  final out = <String, _LocalFile>{};
  if (!dir.existsSync()) return out;
  final queue = <Directory>[dir];
  while (queue.isNotEmpty) {
    final current = queue.removeLast();
    List<FileSystemEntity> entries;
    try {
      entries = current.listSync(followLinks: false);
    } on FileSystemException {
      continue;
    }
    for (final e in entries) {
      final name = p.basename(e.path);
      if (_skipNames.contains(name.toLowerCase())) continue;
      if (name.endsWith(_tempSuffix)) continue;
      if (e is Directory) {
        queue.add(e);
      } else if (e is File) {
        FileStat stat;
        try {
          stat = e.statSync();
        } on FileSystemException {
          continue;
        }
        final relative = p.relative(e.path, from: root).replaceAll(r'\', '/');
        out[relative] = _LocalFile(
          modifiedMs: stat.modified.millisecondsSinceEpoch,
          size: stat.size,
        );
      }
    }
  }
  return out;
}

class _LocalFile {
  const _LocalFile({required this.modifiedMs, required this.size});
  final int modifiedMs;
  final int size;
}

/// A filename-safe timestamp for conflict copies, e.g. "2026-09-17 14-32".
class DateFormatStamp {
  static String now() {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${n.year}-${two(n.month)}-${two(n.day)} ${two(n.hour)}-${two(n.minute)}';
  }
}
