import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../models/storage_models.dart';
import 'native_bridge.dart';
import 'storage_service.dart';

StorageService createStorageService() => IoStorageService();

/// Directory names that are never worth walking: they are either virtual,
/// enormous, or actively hostile to a recursive stat().
const _skipDirNames = <String>{
  r'$recycle.bin',
  r'$windows.~bt',
  r'$windows.~ws',
  'system volume information',
  'windows.old',
  'node_modules',
  '.git',
  '.dart_tool',
  'proc',
  'sys',
  'dev',
};

class IoStorageService implements StorageService {
  @override
  Future<List<VolumeInfo>> listVolumes() async {
    if (Platform.isAndroid) {
      final all = await NativeBridge.instance.volumes();
      final seen = <String>{};
      // Some phones report the same storage twice; show it once.
      return [
        for (final v in all)
          if (seen.add(p.normalize(v.path))) v,
      ];
    }
    if (Platform.isWindows) return _windowsVolumes();
    return _posixVolumes();
  }

  Future<List<VolumeInfo>> _windowsVolumes() async {
    // CIM is the supported replacement for wmic, which ships disabled on
    // current Windows builds.
    const script =
        r'Get-CimInstance Win32_LogicalDisk | ForEach-Object { '
        r'"$($_.DeviceID)|$($_.VolumeName)|$($_.Size)|$($_.FreeSpace)|$($_.DriveType)" }';
    try {
      final r = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        script,
      ]);
      if (r.exitCode != 0) return _fallbackWindowsVolume();
      final volumes = <VolumeInfo>[];
      for (final line in (r.stdout as String).split('\n')) {
        final parts = line.trim().split('|');
        if (parts.length < 5) continue;
        final total = int.tryParse(parts[2]) ?? 0;
        if (total == 0) continue; // empty optical / card reader slot
        final letter = parts[0];
        volumes.add(
          VolumeInfo(
            id: letter,
            label: parts[1].isEmpty
                ? 'Local Disk ($letter)'
                : '${parts[1]} ($letter)',
            path: '$letter\\',
            totalBytes: total,
            freeBytes: int.tryParse(parts[3]) ?? 0,
            isRemovable: parts[4] == '2',
            isPrimary:
                letter.toUpperCase() ==
                (Platform.environment['SystemDrive'] ?? 'C:').toUpperCase(),
          ),
        );
      }
      return volumes.isEmpty ? _fallbackWindowsVolume() : volumes;
    } on ProcessException {
      return _fallbackWindowsVolume();
    }
  }

  List<VolumeInfo> _fallbackWindowsVolume() {
    final sys = Platform.environment['SystemDrive'] ?? 'C:';
    return [
      VolumeInfo(
        id: sys,
        label: 'Local Disk ($sys)',
        path: '$sys\\',
        totalBytes: 0,
        freeBytes: 0,
        isPrimary: true,
      ),
    ];
  }

  Future<List<VolumeInfo>> _posixVolumes() async {
    try {
      final r = await Process.run('df', ['-kP']);
      final volumes = <VolumeInfo>[];
      final lines = (r.stdout as String).split('\n').skip(1);
      for (final line in lines) {
        final f = line.trim().split(RegExp(r'\s+'));
        if (f.length < 6) continue;
        final total = (int.tryParse(f[1]) ?? 0) * 1024;
        final free = (int.tryParse(f[3]) ?? 0) * 1024;
        if (total == 0 || !f[0].startsWith('/dev/')) continue;
        volumes.add(
          VolumeInfo(
            id: f[5],
            label: '${f[5]} (${f[0]})',
            path: f[5],
            totalBytes: total,
            freeBytes: free,
            isPrimary: f[5] == '/',
          ),
        );
      }
      return volumes;
    } on ProcessException {
      return const [
        VolumeInfo(
          id: '/',
          label: 'Root',
          path: '/',
          totalBytes: 0,
          freeBytes: 0,
          isPrimary: true,
        ),
      ];
    }
  }

  /// The folders a phone (or a desktop with a synced camera folder) puts new
  /// photos and videos in.
  Future<List<String>> _mediaRoots() async {
    if (Platform.isAndroid) {
      final roots = await NativeBridge.instance.readableRoots();
      return roots.where((r) {
        final n = p.basename(r).toLowerCase();
        return n == 'dcim' || n == 'pictures' || n == 'movies' || n == 'camera';
      }).toList();
    }
    final home =
        Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
    if (home == null) return const [];
    return [
      for (final name in const ['Pictures', 'Videos', 'Camera Roll'])
        if (Directory(p.join(home, name)).existsSync()) p.join(home, name),
    ];
  }

  @override
  Future<List<FileEntry>> newMediaSince(
    DateTime? since, {
    int limit = 200,
  }) async {
    final cutoff = since ?? DateTime.fromMillisecondsSinceEpoch(0);
    // Roots come from the platform channel, which only works on the main
    // isolate; the walk itself runs in the background so a big camera roll
    // can never freeze the UI ("DriveSync isn't responding").
    final roots = _dedupeRoots(await _mediaRoots());
    if (roots.isEmpty) return const [];
    return Isolate.run(() => _walkNewMedia(roots, cutoff, limit));
  }

  @override
  Future<String> deviceLabel() async {
    if (Platform.isAndroid) {
      final name = await NativeBridge.instance.deviceName();
      return name.isEmpty ? 'Android device' : name;
    }
    final host = Platform.localHostname;
    return host.isEmpty ? '${Platform.operatingSystem} device' : host;
  }

  @override
  Future<List<String>> readableRoots(VolumeInfo volume) async {
    if (!Platform.isAndroid) return [volume.path];
    return NativeBridge.instance.readableRoots();
  }

  @override
  Stream<ScanProgress> scan(
    VolumeInfo volume, {
    Duration budget = const Duration(seconds: 45),
    int maxLargestFiles = 50,
  }) {
    late final StreamController<ScanProgress> controller;
    Isolate? isolate;
    ReceivePort? port;

    Future<void> close() async {
      port?.close();
      if (!controller.isClosed) await controller.close();
    }

    controller = StreamController<ScanProgress>(
      onListen: () async {
        try {
          // Platform-channel call: must stay on the main isolate.
          final roots = _dedupeRoots(await readableRoots(volume));
          port = ReceivePort();
          port!.listen((msg) {
            if (msg is ScanProgress) {
              if (!controller.isClosed) controller.add(msg);
              if (msg.isDone) close();
            } else if (msg is List && msg.length == 2) {
              // Uncaught error inside the isolate: [error, stack].
              if (!controller.isClosed) {
                controller.addError(Exception(msg[0].toString()));
              }
              close();
            } else if (msg == null) {
              // Isolate exited (normally after the final event).
              close();
            }
          });
          isolate = await Isolate.spawn(
            _scanWorker,
            _ScanArgs(port!.sendPort, volume, roots, budget, maxLargestFiles),
            onError: port!.sendPort,
            onExit: port!.sendPort,
          );
        } catch (e, st) {
          if (!controller.isClosed) controller.addError(e, st);
          await close();
        }
      },
      onCancel: () async {
        isolate?.kill(priority: Isolate.immediate);
        isolate = null;
        await close();
      },
    );
    return controller.stream;
  }
}

/// Drops roots that sit inside another root. On Android with "All files"
/// access the native side returns both /storage/emulated/0 and its DCIM,
/// Pictures, ... children; walking both counted every photo twice.
List<String> _dedupeRoots(List<String> roots) {
  final norm = roots.map((r) => p.normalize(r)).toSet().toList()
    ..sort((a, b) => a.length.compareTo(b.length));
  final kept = <String>[];
  for (final r in norm) {
    if (kept.any((k) => r == k || p.isWithin(k, r))) continue;
    kept.add(r);
  }
  return kept;
}

class _ScanArgs {
  const _ScanArgs(this.out, this.volume, this.roots, this.budget, this.cap);
  final SendPort out;
  final VolumeInfo volume;
  final List<String> roots;
  final Duration budget;
  final int cap;
}

/// Runs in a background isolate. Pure dart:io, no platform channels.
List<FileEntry> _walkNewMedia(List<String> roots, DateTime cutoff, int limit) {
  final found = <FileEntry>[];
  final queue = <Directory>[for (final r in roots) Directory(r)];
  while (queue.isNotEmpty) {
    final dir = queue.removeLast();
    if (_skipDirNames.contains(p.basename(dir.path).toLowerCase())) continue;
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      continue;
    }
    for (final e in entries) {
      if (e is Directory) {
        queue.add(e);
        continue;
      }
      if (e is! File) continue;
      final cat = FileCategory.forExtension(p.extension(e.path));
      if (cat != FileCategory.images && cat != FileCategory.videos) continue;
      FileStat st;
      try {
        st = e.statSync();
      } on FileSystemException {
        continue;
      }
      if (!st.modified.isAfter(cutoff)) continue;
      found.add(
        FileEntry(
          path: e.path,
          name: p.basename(e.path),
          bytes: st.size,
          modified: st.modified,
          category: cat,
        ),
      );
    }
  }
  // Oldest first, so a capped batch never skips anything: the watermark
  // advances only to the newest item actually queued, and the next sweep
  // picks up the rest.
  found.sort((a, b) => a.modified.compareTo(b.modified));
  final batch = found.take(limit).toList()
    ..sort((a, b) => b.modified.compareTo(a.modified));
  return batch;
}

/// Runs in a background isolate and reports through [a.out].
void _scanWorker(_ScanArgs a) {
  final started = DateTime.now();
  final deadline = started.add(a.budget);
  final categories = <FileCategory, CategoryUsage>{
    for (final c in FileCategory.values) c: CategoryUsage(c, 0, 0),
  };
  final largest = <FileEntry>[];
  final skipped = <String>[];
  var files = 0;
  var bytes = 0;
  var partial = false;
  var lastEmit = DateTime.now();

  final queue = <Directory>[for (final r in a.roots) Directory(r)];

  while (queue.isNotEmpty) {
    if (DateTime.now().isAfter(deadline)) {
      partial = true;
      skipped.add(
        'Time budget reached with ${queue.length} folders unvisited.',
      );
      break;
    }
    final dir = queue.removeLast();
    final name = p.basename(dir.path).toLowerCase();
    if (_skipDirNames.contains(name)) continue;

    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      skipped.add(dir.path);
      partial = true;
      continue;
    }

    for (final e in entries) {
      if (e is Directory) {
        queue.add(e);
      } else if (e is File) {
        FileStat st;
        try {
          st = e.statSync();
        } on FileSystemException {
          continue;
        }
        if (st.type != FileSystemEntityType.file) continue;
        final cat = FileCategory.forExtension(p.extension(e.path));
        final usage = categories[cat]!;
        usage.bytes += st.size;
        usage.fileCount += 1;
        files += 1;
        bytes += st.size;
        _insertLargest(
          largest,
          FileEntry(
            path: e.path,
            name: p.basename(e.path),
            bytes: st.size,
            modified: st.modified,
            category: cat,
          ),
          a.cap,
        );
      }
    }

    final now = DateTime.now();
    if (now.difference(lastEmit).inMilliseconds > 150) {
      lastEmit = now;
      a.out.send(
        ScanProgress(filesSeen: files, bytesSeen: bytes, currentPath: dir.path),
      );
    }
  }

  final result = ScanResult(
    volume: a.volume,
    categories: categories.values.where((c) => c.fileCount > 0).toList()
      ..sort((x, y) => y.bytes.compareTo(x.bytes)),
    largestFiles: largest,
    scannedFiles: files,
    scannedBytes: bytes,
    duration: DateTime.now().difference(started),
    partial: partial,
    skippedPaths: skipped.take(25).toList(),
  );
  a.out.send(
    ScanProgress(
      filesSeen: files,
      bytesSeen: bytes,
      currentPath: '',
      result: result,
    ),
  );
}

void _insertLargest(List<FileEntry> list, FileEntry entry, int cap) {
  if (list.length >= cap && entry.bytes <= list.last.bytes) return;
  var i = list.indexWhere((e) => e.bytes < entry.bytes);
  if (i < 0) i = list.length;
  list.insert(i, entry);
  if (list.length > cap) list.removeLast();
}
