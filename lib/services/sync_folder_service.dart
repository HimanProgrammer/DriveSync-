import 'package:flutter/foundation.dart';

import '../models/sync_folder_models.dart';
import 'drive_service.dart';
import 'sync_folder_service_web.dart'
    if (dart.library.io) 'sync_folder_service_io.dart';

/// A OneDrive-style two-way mirror between one local folder and one Drive
/// folder: new or changed files copy across in whichever direction they
/// changed, and — unlike the one-way Backup feature — a delete on either side
/// deletes the other side's copy too, since that's what "in sync" means.
///
/// Windows desktop and Android. On web this is present but permanently
/// [isSupported] == false, so the rest of the app can hold a reference to it
/// unconditionally.
///
/// `implements Listenable` rather than `extends ChangeNotifier`: this is a
/// pure interface with a factory constructor, and concrete implementations
/// mix in the real `ChangeNotifier` themselves (`extends ChangeNotifier
/// implements SyncFolderService`) since a class can't both declare only a
/// factory constructor and be `extends`-ed.
abstract class SyncFolderService implements Listenable {
  factory SyncFolderService() => createSyncFolderService();

  bool get isSupported;

  bool get enabled;
  String? get localPath;

  /// A sensible starting folder to offer before the user has chosen one —
  /// e.g. `Documents\DriveSync` on Windows. Empty where there's no sane
  /// default (web).
  String get suggestedLocalPath;
  bool get isSyncing;
  DateTime? get lastSyncAt;
  String? get lastError;
  List<SyncFolderEvent> get recentEvents;

  /// Files currently believed to differ between the two sides — reset after
  /// each pass, non-empty only while `isSyncing`.
  int get pendingCount;

  /// Files On-Demand (like OneDrive): when on, files that exist only in
  /// Drive are listed but NOT downloaded — they take no space here until
  /// opened. Local new/changed files still upload as normal. Defaults on.
  bool get filesOnDemand;
  Future<void> setFilesOnDemand(bool value);

  /// Every file the Sync Folder knows about, on either side, sorted by path.
  List<SyncFileRecord> get files;

  /// Makes sure [relativePath] is on this device — downloading it from Drive
  /// first if it's online-only — and returns its absolute local path, ready
  /// to hand to the system "open with" handler.
  Future<String> ensureLocal(String relativePath);

  /// "Free up space": uploads any unsynced change first, then deletes the
  /// local copy and keeps the file in Drive as online-only.
  Future<void> freeUpSpace(String relativePath);

  /// Frees up every downloaded, synced, non-pinned file. Returns the bytes
  /// released.
  Future<int> freeUpAll();

  /// "Always keep on this device" on/off. Turning it on downloads the file.
  Future<void> setPinned(String relativePath, bool pinned);

  /// Local files Drive doesn't have yet (new, or changed since the last
  /// upload) — what the next pass will upload. Scans the folder on call.
  Future<List<String>> pendingUploads();

  /// Deletes the file from this device AND from Drive.
  Future<void> deleteEverywhere(String relativePath);

  /// "Update all": one full pass over every file, folder and subfolder —
  /// changed Drive files replace their downloaded copies, local changes
  /// upload. Returns what it did.
  Future<Map<SyncFolderAction, int>> updateAll();

  /// Like [updateAll], but also downloads every online-only file.
  Future<Map<SyncFolderAction, int>> downloadAll();

  /// What the last pass did.
  Map<SyncFolderAction, int> get lastSummary;

  void attachDrive(DriveService? drive);

  /// Turns syncing on for [localPath], creating it if it doesn't exist yet.
  /// A pass runs immediately, then on a timer and on local file-system
  /// events for as long as [enabled] stays true.
  Future<void> enable(String localPath);

  Future<void> disable();

  /// Forces an immediate pass instead of waiting for the timer or the next
  /// file-system event.
  Future<void> syncNow();

  void dispose();
}
