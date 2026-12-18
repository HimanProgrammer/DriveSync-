import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis_auth/googleapis_auth.dart' show AuthClient;

import '../config.dart';
import '../models/storage_models.dart';

/// Drive quota for the signed-in account.
class DriveQuota {
  const DriveQuota({
    required this.limit,
    required this.usage,
    required this.driveUsage,
  });
  final int limit;
  final int usage;
  final int driveUsage;

  /// Consumer accounts report a limit; some Workspace accounts are unlimited
  /// and omit it, in which case a percentage is meaningless.
  bool get isUnlimited => limit <= 0;
  double get usedFraction => isUnlimited ? 0 : (usage / limit).clamp(0, 1);
  int get freeBytes => isUnlimited ? 0 : (limit - usage).clamp(0, limit);

  String get summary => isUnlimited
      ? '${formatBytes(usage)} used (no quota limit reported)'
      : '${formatBytes(usage)} of ${formatBytes(limit)} used';
}

class DriveUploadResult {
  const DriveUploadResult({
    required this.fileId,
    required this.name,
    required this.bytes,
  });
  final String fileId;
  final String name;
  final int bytes;
}

/// One file as it actually exists in Drive right now — read straight from the
/// API, not from anything cached locally.
class DriveFileInfo {
  const DriveFileInfo({
    required this.id,
    required this.name,
    required this.bytes,
    required this.modifiedTime,
    required this.deviceFolder,
    this.webViewLink,
    this.iconLink,
  });

  final String id;
  final String name;
  final int bytes;
  final DateTime modifiedTime;

  /// Which `DriveSync/<device>` subfolder this file is in.
  final String deviceFolder;
  final String? webViewLink;
  final String? iconLink;
}

/// Everything DriveSync does against the Drive v3 API.
class DriveService {
  DriveService(AuthClient client) : _api = drive.DriveApi(client);

  final drive.DriveApi _api;

  // Futures, not resolved ids: with several files uploading at once, two
  // workers can ask for the same not-yet-created folder in the same tick.
  // Caching the in-flight Future (rather than only the eventual id) means the
  // second caller awaits the first's creation instead of racing it and
  // creating a duplicate folder of the same name.
  final Map<String, Future<String>> _folderCache = {};

  Future<DriveQuota> quota() async {
    final about = await _api.about.get($fields: 'storageQuota');
    final q = about.storageQuota;
    return DriveQuota(
      limit: int.tryParse(q?.limit ?? '') ?? 0,
      usage: int.tryParse(q?.usage ?? '') ?? 0,
      driveUsage: int.tryParse(q?.usageInDrive ?? '') ?? 0,
    );
  }

  /// Finds or creates `DriveSync/<deviceFolder>` and returns its id.
  Future<String> ensureDeviceFolder(String deviceFolder) async {
    final root = await _ensureFolder(DriveConfig.rootFolderName, null);
    return _ensureFolder(deviceFolder, root);
  }

  /// Finds or creates `DriveSync/<deviceFolder>/<segments[0]>/<segments[1]>/…`
  /// and returns the innermost folder's id — used to mirror a file's local
  /// folder structure inside Drive rather than flattening every upload into
  /// one folder.
  Future<String> ensurePathFolder(
    String deviceFolder,
    List<String> segments,
  ) async {
    var parent = await ensureDeviceFolder(deviceFolder);
    for (final segment in segments) {
      if (segment.trim().isEmpty) continue;
      parent = await _ensureFolder(segment, parent);
    }
    return parent;
  }

  Future<String> _ensureFolder(String name, String? parentId) {
    final key = '${parentId ?? 'root'}/$name';
    return _folderCache[key] ??= _createOrFindFolder(name, parentId);
  }

  Future<String> _createOrFindFolder(String name, String? parentId) async {
    final escaped = name.replaceAll(r"\", r"\\").replaceAll("'", r"\'");
    final q = [
      "mimeType = 'application/vnd.google-apps.folder'",
      "name = '$escaped'",
      'trashed = false',
      "'${parentId ?? 'root'}' in parents",
    ].join(' and ');

    final found = await _api.files.list(
      q: q,
      $fields: 'files(id,name)',
      pageSize: 1,
    );
    final existing = found.files?.isNotEmpty == true
        ? found.files!.first.id
        : null;
    if (existing != null) return existing;

    final created = await _api.files.create(
      drive.File()
        ..name = name
        ..mimeType = 'application/vnd.google-apps.folder'
        ..parents = [parentId ?? 'root'],
      $fields: 'id',
    );
    return created.id!;
  }

  /// Uploads (or, when [existingFileId] is given, replaces) one file.
  Future<DriveUploadResult> upload({
    required String name,
    required int length,
    required Stream<List<int>> content,
    required String parentId,
    String mimeType = 'application/octet-stream',
    String? existingFileId,
    Map<String, String>? appProperties,
  }) async {
    final media = drive.Media(content, length, contentType: mimeType);
    final metadata = drive.File()
      ..name = name
      ..appProperties = appProperties;

    final drive.File result;
    if (existingFileId != null) {
      result = await _api.files.update(
        metadata,
        existingFileId,
        uploadMedia: media,
        $fields: 'id,name,size',
      );
    } else {
      result = await _api.files.create(
        metadata..parents = [parentId],
        uploadMedia: media,
        $fields: 'id,name,size',
      );
    }
    return DriveUploadResult(
      fileId: result.id!,
      name: result.name ?? name,
      bytes: int.tryParse(result.size ?? '') ?? length,
    );
  }

  /// The file DriveSync previously uploaded from [sourcePath], anywhere in
  /// Drive — not limited to one folder, since a file's Drive location now
  /// mirrors its local folder structure rather than sitting in one flat
  /// bucket. Used to skip re-uploads and to resolve replacements.
  Future<drive.File?> findBySourcePath(String sourcePath) async {
    final escaped = sourcePath.replaceAll(r"\", r"\\").replaceAll("'", r"\'");
    const fields = 'files(id,name,size,modifiedTime,appProperties)';
    final found = await _api.files.list(
      q:
          "appProperties has { key='dvSourcePath' and value='$escaped' } "
          'and trashed = false',
      $fields: fields,
      pageSize: 1,
    );
    if (found.files?.isNotEmpty == true) return found.files!.first;
    // Smart Optimize may have trashed this path's copy as a duplicate of an
    // identical file; the kept copy carries an alias key for it.
    final alias = await _api.files.list(
      q:
          "appProperties has { key='${aliasKey(sourcePath)}' and value='1' } "
          'and trashed = false',
      $fields: fields,
      pageSize: 1,
    );
    return alias.files?.isNotEmpty == true ? alias.files!.first : null;
  }

  /// Short, stable appProperties key standing for a source path (FNV-1a).
  static String aliasKey(String sourcePath) {
    var h = 0x811c9dc5;
    for (final c in sourcePath.codeUnits) {
      h ^= c;
      // h * 16777619, kept exact on the web (JS numbers) as well as native.
      h = (((h << 24) & 0xffffffff) + h * 0x193) & 0xffffffff;
    }
    return 'dva_${h.toRadixString(16).padLeft(8, '0')}';
  }

  /// Everything this device already backed up, keyed by its original path —
  /// fetched in a few big pages so a backup doesn't make one Drive search per
  /// file (that lookup used to take longer than uploading a small photo).
  Future<Map<String, drive.File>> indexBySourcePath(String deviceFolder) async {
    final escaped = deviceFolder.replaceAll(r"\", r"\\").replaceAll("'", r"\'");
    final out = <String, drive.File>{};
    String? pageToken;
    do {
      final page = await _api.files.list(
        q:
            "appProperties has { key='dvDevice' and value='$escaped' } "
            'and trashed = false',
        $fields: 'nextPageToken,files(id,name,size,modifiedTime,appProperties)',
        pageSize: 1000,
        pageToken: pageToken,
      );
      for (final f in page.files ?? const <drive.File>[]) {
        final src = f.appProperties?['dvSourcePath'];
        if (src != null) out[src] = f;
      }
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    return out;
  }

  Future<void> delete(String fileId) => _api.files.delete(fileId);

  /// DriveSync's files sitting in Drive's trash. With the `drive.file` scope
  /// this only ever lists files DriveSync made — never the user's other
  /// trashed files.
  Future<List<drive.File>> listTrash() async {
    final out = <drive.File>[];
    String? pageToken;
    do {
      final page = await _api.files.list(
        q: "trashed = true and mimeType != 'application/vnd.google-apps.folder'",
        $fields:
            'nextPageToken,files(id,name,size,modifiedTime,trashedTime,mimeType)',
        orderBy: 'modifiedTime desc',
        pageSize: 200,
        pageToken: pageToken,
      );
      out.addAll(page.files ?? const <drive.File>[]);
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    return out;
  }

  /// Takes a file back out of the trash.
  Future<void> restore(String fileId) =>
      _api.files.update(drive.File()..trashed = false, fileId);

  /// Moves a file to Drive's trash (recoverable for 30 days).
  Future<void> trash(String fileId) =>
      _api.files.update(drive.File()..trashed = true, fileId);

  /// Finds or creates a folder by an exact path of names under `DriveSync`
  /// (no device segment) — the root the two-way Sync Folder mirrors, kept
  /// separate from the one-way backup's `DriveSync/<device>/…` tree.
  Future<String> ensureSyncFolder(List<String> segments) async {
    var parent = await _ensureFolder(DriveConfig.rootFolderName, null);
    parent = await _ensureFolder('Sync', parent);
    for (final segment in segments) {
      if (segment.trim().isEmpty) continue;
      parent = await _ensureFolder(segment, parent);
    }
    return parent;
  }

  /// The direct (non-recursive) contents of a folder — both files and
  /// sub-folders — as they exist in Drive right now.
  Future<List<drive.File>> listFolder(String folderId) async {
    final out = <drive.File>[];
    String? pageToken;
    do {
      final page = await _api.files.list(
        q: "'$folderId' in parents and trashed = false",
        $fields: 'nextPageToken,files(id,name,size,modifiedTime,mimeType)',
        pageSize: 200,
        pageToken: pageToken,
      );
      out.addAll(page.files ?? const <drive.File>[]);
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    return out;
  }

  /// One file's current metadata (name, size, modified time).
  Future<drive.File> getFileMeta(String fileId) async =>
      await _api.files.get(
            fileId,
            $fields: 'id,name,size,modifiedTime,mimeType',
          )
          as drive.File;

  /// Streams a file's bytes straight from Drive.
  Future<Stream<List<int>>> downloadFile(String fileId) async {
    final media =
        await _api.files.get(
              fileId,
              downloadOptions: drive.DownloadOptions.fullMedia,
            )
            as drive.Media;
    return media.stream;
  }

  /// Renames a file in place — used to set aside a conflicting copy (e.g.
  /// "report (conflict copy).docx") without discarding anything.
  Future<void> rename(String fileId, String newName) =>
      _api.files.update(drive.File()..name = newName, fileId);

  /// Every file DriveSync has ever put in Drive, across every device that has
  /// backed up to this account — read live from the API, newest first. Not
  /// cached: this reflects Drive's actual current state, including files
  /// deleted or renamed from the Drive web UI since the last local sync.
  Future<List<DriveFileInfo>> listAllUploads() async {
    final rootQuery = [
      "mimeType = 'application/vnd.google-apps.folder'",
      "name = '${DriveConfig.rootFolderName}'",
      'trashed = false',
      "'root' in parents",
    ].join(' and ');
    final rootResult = await _api.files.list(
      q: rootQuery,
      $fields: 'files(id)',
      pageSize: 1,
    );
    final rootId = rootResult.files?.isNotEmpty == true
        ? rootResult.files!.first.id
        : null;
    if (rootId == null) return const [];

    final deviceFolders = await _api.files.list(
      q:
          "mimeType = 'application/vnd.google-apps.folder' and trashed = false "
          "and '$rootId' in parents",
      $fields: 'files(id,name)',
      pageSize: 100,
    );

    final out = <DriveFileInfo>[];
    for (final folder in deviceFolders.files ?? const <drive.File>[]) {
      final deviceName = folder.name ?? 'Unknown device';
      String? pageToken;
      do {
        final page = await _api.files.list(
          q:
              "'${folder.id}' in parents and trashed = false and "
              "mimeType != 'application/vnd.google-apps.folder'",
          $fields:
              'nextPageToken,files(id,name,size,modifiedTime,webViewLink,iconLink)',
          pageSize: 200,
          pageToken: pageToken,
          orderBy: 'modifiedTime desc',
        );
        for (final f in page.files ?? const <drive.File>[]) {
          out.add(
            DriveFileInfo(
              id: f.id!,
              name: f.name ?? '(unnamed)',
              bytes: int.tryParse(f.size ?? '') ?? 0,
              modifiedTime:
                  f.modifiedTime ?? DateTime.fromMillisecondsSinceEpoch(0),
              deviceFolder: deviceName,
              webViewLink: f.webViewLink,
              iconLink: f.iconLink,
            ),
          );
        }
        pageToken = page.nextPageToken;
      } while (pageToken != null);
    }
    out.sort((a, b) => b.modifiedTime.compareTo(a.modifiedTime));
    return out;
  }

  // ------------------------------------------------------ smart optimize

  static const _folderMime = 'application/vnd.google-apps.folder';
  static const _shortcutMime = 'application/vnd.google-apps.shortcut';

  /// Every real file DriveSync created (no folders, no shortcuts), with the
  /// checksum and size needed to spot duplicates. `drive.file` scope means
  /// this never includes the user's other Drive files.
  Future<List<drive.File>> listAppFiles() async {
    final out = <drive.File>[];
    String? pageToken;
    do {
      final page = await _api.files.list(
        q:
            "trashed = false and mimeType != '$_folderMime' "
            "and mimeType != '$_shortcutMime'",
        $fields:
            'nextPageToken,files(id,name,size,md5Checksum,createdTime,'
            'mimeType,appProperties)',
        orderBy: 'createdTime',
        pageSize: 500,
        pageToken: pageToken,
      );
      out.addAll(page.files ?? const <drive.File>[]);
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    return out;
  }

  /// DriveSync's own shortcuts (the "By type" view), with their targets.
  Future<List<drive.File>> listShortcuts() async {
    final out = <drive.File>[];
    String? pageToken;
    do {
      final page = await _api.files.list(
        q: "trashed = false and mimeType = '$_shortcutMime'",
        $fields: 'nextPageToken,files(id,shortcutDetails(targetId))',
        pageSize: 500,
        pageToken: pageToken,
      );
      out.addAll(page.files ?? const <drive.File>[]);
      pageToken = page.nextPageToken;
    } while (pageToken != null);
    return out;
  }

  /// `DriveSync/By type/<typeName>`.
  Future<String> ensureByTypeFolder(String typeName) async {
    final root = await _ensureFolder(DriveConfig.rootFolderName, null);
    final byType = await _ensureFolder('By type', root);
    return _ensureFolder(typeName, byType);
  }

  /// A shortcut to [targetId] inside [parentId]. The original file stays put
  /// in its mirrored folder, so restores and re-upload checks keep working.
  Future<void> createShortcut({
    required String targetId,
    required String parentId,
    required String name,
  }) => _api.files.create(
    drive.File()
      ..name = name
      ..mimeType = _shortcutMime
      ..parents = [parentId]
      ..shortcutDetails = (drive.FileShortcutDetails()..targetId = targetId),
    $fields: 'id',
  );

  /// Adds/overwrites keys in a file's appProperties (other keys are kept).
  Future<void> setAppProperties(String fileId, Map<String, String> props) =>
      _api.files.update(drive.File()..appProperties = props, fileId);

  /// Replaces a file's bytes (new revision) and merges [props] in.
  Future<void> replaceContent({
    required String fileId,
    required List<int> bytes,
    required String mimeType,
    Map<String, String>? props,
  }) => _api.files.update(
    drive.File()..appProperties = props,
    fileId,
    uploadMedia: drive.Media(
      Stream.value(bytes),
      bytes.length,
      contentType: mimeType,
    ),
  );

  /// Downloads a whole file into memory — only used for photos being
  /// recompressed, which are capped in size by the caller.
  Future<List<int>> downloadBytes(String fileId) async {
    final stream = await downloadFile(fileId);
    final out = <int>[];
    await for (final chunk in stream) {
      out.addAll(chunk);
    }
    return out;
  }
}
