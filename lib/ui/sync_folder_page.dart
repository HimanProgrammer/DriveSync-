import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../models/sync_folder_models.dart';
import '../services/file_opener.dart';
import 'trash_page.dart';

/// The OneDrive-style two-way Sync Folder: one local folder mirrored with one
/// Drive folder, deletions included in both directions. Deliberately
/// separate from the Backup tab's one-way upload queue.
class SyncFolderPage extends StatefulWidget {
  const SyncFolderPage({super.key});

  @override
  State<SyncFolderPage> createState() => _SyncFolderPageState();
}

class _SyncFolderPageState extends State<SyncFolderPage> {
  late final TextEditingController _pathController;

  @override
  void initState() {
    super.initState();
    final state = context.read<AppState>();
    _pathController = TextEditingController(
      text: state.syncFolder.localPath ?? state.syncFolder.suggestedLocalPath,
    );
  }

  @override
  void dispose() {
    _pathController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final folder = state.syncFolder;
    final scheme = Theme.of(context).colorScheme;

    if (!folder.isSupported) {
      return _Unsupported(scheme: scheme);
    }

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.sync, color: scheme.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Sync Folder',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    Switch(
                      value: folder.enabled,
                      onChanged: state.isConnected
                          ? (v) => v ? _enable(state) : folder.disable()
                          : null,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Keeps one folder on this device and "DriveSync/Sync" in '
                  'your Drive in sync automatically — like OneDrive. New or '
                  'changed files upload on their own, and deleting a file on '
                  'either side deletes it on the other too.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _pathController,
                  enabled: !folder.enabled,
                  decoration: const InputDecoration(
                    labelText: 'Local folder',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.cloud_queue),
                  title: const Text('Files On-Demand — save space'),
                  subtitle: const Text(
                    'Files from Drive show here but are not downloaded. '
                    'They open (and download) only when you tap them.',
                  ),
                  value: folder.filesOnDemand,
                  onChanged: folder.setFilesOnDemand,
                ),
                if (!state.isConnected) ...[
                  const SizedBox(height: 12),
                  Text(
                    'Connect Google Drive on the Dashboard first.',
                    style: TextStyle(color: scheme.error),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (folder.enabled) ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (folder.isSyncing)
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else
                        Icon(
                          Icons.check_circle_outline,
                          color: scheme.primary,
                          size: 18,
                        ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          folder.isSyncing
                              ? 'Syncing… (${folder.pendingCount} file(s) being checked)'
                              : folder.lastSyncAt == null
                              ? 'Not synced yet.'
                              : 'Last synced '
                                    '${DateFormat.yMMMd().add_jm().format(folder.lastSyncAt!)}',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  // Update all: every file, folder and subfolder, both ways.
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: folder.isSyncing
                            ? null
                            : () => _runAction(
                                'Updating all files and folders…',
                                () async =>
                                    _summaryText(await folder.updateAll()),
                              ),
                        icon: const Icon(Icons.sync, size: 18),
                        label: const Text('Update all now'),
                      ),
                      OutlinedButton.icon(
                        onPressed: folder.isSyncing
                            ? null
                            : () => _runAction(
                                'Downloading all files…',
                                () async =>
                                    _summaryText(await folder.downloadAll()),
                              ),
                        icon: const Icon(
                          Icons.download_for_offline_outlined,
                          size: 18,
                        ),
                        label: const Text('Download all'),
                      ),
                    ],
                  ),
                  if (folder.lastSummary.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Last update: ${_summaryText(folder.lastSummary)}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                  if (folder.lastError != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Last error: ${folder.lastError}',
                      style: TextStyle(color: scheme.error),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Trash'),
              subtitle: const Text('Restore deleted files or delete forever'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const TrashPage())),
            ),
          ),
          const SizedBox(height: 16),
          const _PendingUploadsCard(),
          const SizedBox(height: 16),
          _FilesCard(onAction: _runAction),
          const SizedBox(height: 16),
          Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Text('Recent activity'),
                ),
                if (folder.recentEvents.isEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: Text('Nothing synced yet.'),
                  )
                else
                  ...folder.recentEvents
                      .take(30)
                      .map((e) => _EventRow(event: e)),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _runAction(
    String busyText,
    Future<String?> Function() job,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(SnackBar(content: Text(busyText)));
    try {
      final done = await job();
      messenger.hideCurrentSnackBar();
      if (done != null) messenger.showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: Text('Failed: $e')));
    }
  }

  Future<void> _enable(AppState state) async {
    final path = _pathController.text.trim();
    if (path.isEmpty) return;
    // A folder in shared storage needs "All files access" on Android 11+;
    // without it Android refuses to create or read it (errno 13).
    if (state.needsStorageAccess) {
      await state.requestStorageAccess(force: true);
      if (!mounted) return;
      if (state.needsStorageAccess) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Turn on "All files access" for DriveSync, then come back and '
              'switch Sync Folder on.',
            ),
          ),
        );
        return;
      }
    }
    try {
      await state.syncFolder.enable(path);
    } catch (e) {
      if (!mounted) return;
      final denied = e.toString().contains('errno = 13');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            denied
                ? 'Android blocked access to this folder. Allow "All files '
                      'access" for DriveSync and try again.'
                : 'Could not enable sync: $e',
          ),
        ),
      );
    }
  }
}

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('No'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(action),
          ),
        ],
      ),
    ) ==
    true;

/// "3 downloaded (changed in Drive), 1 uploaded…" for a pass summary.
String _summaryText(Map<SyncFolderAction, int> m) {
  if (m.isEmpty) return 'Everything was already up to date.';
  int n(List<SyncFolderAction> a) => a.fold(0, (s, x) => s + (m[x] ?? 0));
  final parts = <String>[
    if (n([SyncFolderAction.downloadChanged]) > 0)
      '${n([SyncFolderAction.downloadChanged])} updated from Drive',
    if (n([SyncFolderAction.downloadNew, SyncFolderAction.downloadedOnOpen]) >
        0)
      '${n([SyncFolderAction.downloadNew, SyncFolderAction.downloadedOnOpen])} downloaded',
    if (n([SyncFolderAction.uploadNew, SyncFolderAction.uploadChanged]) > 0)
      '${n([SyncFolderAction.uploadNew, SyncFolderAction.uploadChanged])} uploaded',
    if (n([SyncFolderAction.deleteLocal, SyncFolderAction.deleteRemote]) > 0)
      '${n([SyncFolderAction.deleteLocal, SyncFolderAction.deleteRemote])} deleted',
    if (n([SyncFolderAction.madeOnlineOnly]) > 0)
      '${n([SyncFolderAction.madeOnlineOnly])} new online-only',
    if (n([SyncFolderAction.conflictKeepBoth]) > 0)
      '${n([SyncFolderAction.conflictKeepBoth])} conflicts (kept both)',
  ];
  return parts.isEmpty
      ? 'Everything was already up to date.'
      : parts.join(', ');
}

String _fmtBytes(int b) {
  if (b < 1024) return '$b B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var v = b / 1024;
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v < 10 ? 1 : 0)} ${units[i]}';
}

typedef _ActionRunner =
    Future<void> Function(String busyText, Future<String?> Function() job);

/// The OneDrive-style file list: cloud icon = online-only (no space used),
/// tick = on this device, pin = always kept on this device.
class _FilesCard extends StatefulWidget {
  const _FilesCard({required this.onAction});
  final _ActionRunner onAction;

  @override
  State<_FilesCard> createState() => _FilesCardState();
}

class _FilesCardState extends State<_FilesCard> {
  String _query = '';
  static const _maxShown = 300;

  @override
  Widget build(BuildContext context) {
    final folder = context.watch<AppState>().syncFolder;
    final scheme = Theme.of(context).colorScheme;
    final all = folder.files;
    final online = all.where((f) => f.onlineOnly).toList();
    final local = all.where((f) => !f.onlineOnly).toList();
    final cloudBytes = online.fold<int>(0, (s, f) => s + (f.remoteSize ?? 0));
    final localBytes = local.fold<int>(0, (s, f) => s + (f.localSize ?? 0));
    final q = _query.toLowerCase();
    final shown = q.isEmpty
        ? all
        : all.where((f) => f.relativePath.toLowerCase().contains(q)).toList();

    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Row(
              children: [
                const Expanded(child: Text('Files')),
                TextButton.icon(
                  icon: const Icon(Icons.cloud_done_outlined, size: 18),
                  label: const Text('Free up space'),
                  onPressed: local.every((f) => f.pinned || f.remoteId == null)
                      ? null
                      : () async {
                          final ok = await _confirm(
                            context,
                            title: 'Free up space?',
                            body:
                                'Deletes the downloaded copies of all uploaded '
                                'files from this device (${_fmtBytes(localBytes)}). '
                                'They stay safe in Google Drive and download '
                                'again when you open them.',
                            action: 'Yes, free up',
                          );
                          if (!ok) return;
                          await widget.onAction('Freeing up space…', () async {
                            final freed = await folder.freeUpAll();
                            return 'Freed ${_fmtBytes(freed)} — files are safe '
                                'in Drive.';
                          });
                        },
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              '${online.length} online-only (${_fmtBytes(cloudBytes)} not '
              'using space) · ${local.length} on this device '
              '(${_fmtBytes(localBytes)})',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          if (all.length > 8)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: TextField(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Search files',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
          const SizedBox(height: 6),
          if (all.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Text('No files yet — they appear after the first sync.'),
            )
          else
            ...shown
                .take(_maxShown)
                .map(
                  (f) => _FileRow(
                    record: f,
                    scheme: scheme,
                    onAction: widget.onAction,
                  ),
                ),
          if (shown.length > _maxShown)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Showing $_maxShown of ${shown.length} — search to narrow down.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({
    required this.record,
    required this.scheme,
    required this.onAction,
  });
  final SyncFileRecord record;
  final ColorScheme scheme;
  final _ActionRunner onAction;

  @override
  Widget build(BuildContext context) {
    final folder = context.read<AppState>().syncFolder;
    final f = record;
    final (icon, status) = f.onlineOnly
        ? (Icons.cloud_outlined, 'Online-only')
        : f.pinned
        ? (Icons.push_pin, 'Uploaded · always on this device')
        : f.remoteId == null
        ? (Icons.cloud_upload_outlined, 'Waiting to upload')
        : (Icons.check_circle_outline, 'Uploaded · on this device');
    final size = f.onlineOnly ? f.remoteSize : (f.localSize ?? f.remoteSize);

    Future<void> open() => onAction(
      f.onlineOnly ? 'Downloading ${f.name}…' : 'Opening ${f.name}…',
      () async {
        final path = await folder.ensureLocal(f.relativePath);
        await openLocalFile(path);
        return null;
      },
    );

    return ListTile(
      dense: true,
      leading: Icon(icon, size: 20, color: scheme.primary),
      title: Text(f.relativePath, overflow: TextOverflow.ellipsis),
      subtitle: Text(size == null ? status : '$status · ${_fmtBytes(size)}'),
      onTap: open,
      trailing: PopupMenuButton<String>(
        onSelected: (v) {
          switch (v) {
            case 'open':
              open();
            case 'pin':
              onAction('Keeping ${f.name} on this device…', () async {
                await folder.setPinned(f.relativePath, true);
                return '${f.name} will always stay on this device.';
              });
            case 'unpin':
              onAction('Updating…', () async {
                await folder.setPinned(f.relativePath, false);
                return null;
              });
            case 'delete':
              () async {
                final ok = await _confirm(
                  context,
                  title: 'Delete ${f.name}?',
                  body:
                      'This deletes it from this device AND from Google '
                      "Drive. It stays in Drive's trash for 30 days.",
                  action: 'Yes, delete',
                );
                if (!ok) return;
                await onAction('Deleting ${f.name}…', () async {
                  await folder.deleteEverywhere(f.relativePath);
                  return '${f.name} deleted.';
                });
              }();
            case 'free':
              () async {
                final ok = await _confirm(
                  context,
                  title: 'Delete ${f.name} from this device?',
                  body:
                      'It stays safe in Google Drive and downloads again '
                      'when you open it.',
                  action: 'Yes, delete from device',
                );
                if (!ok) return;
                await onAction('Freeing up space…', () async {
                  await folder.freeUpSpace(f.relativePath);
                  return '${f.name} is now online-only.';
                });
              }();
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'open', child: Text('Open')),
          if (!f.pinned)
            const PopupMenuItem(
              value: 'pin',
              child: Text('Always keep on this device'),
            )
          else
            const PopupMenuItem(
              value: 'unpin',
              child: Text('Stop always keeping on device'),
            ),
          if (!f.onlineOnly && f.remoteId != null)
            const PopupMenuItem(
              value: 'free',
              child: Text('Free up space (delete from device only)'),
            ),
          const PopupMenuItem(
            value: 'delete',
            child: Text('Delete everywhere'),
          ),
        ],
      ),
    );
  }
}

/// Files on this device that Drive doesn't have yet.
class _PendingUploadsCard extends StatefulWidget {
  const _PendingUploadsCard();

  @override
  State<_PendingUploadsCard> createState() => _PendingUploadsCardState();
}

class _PendingUploadsCardState extends State<_PendingUploadsCard> {
  List<String> _pending = const [];
  bool? _wasSyncing;

  Future<void> _refresh() async {
    final list = await context.read<AppState>().syncFolder.pendingUploads();
    if (mounted) setState(() => _pending = list);
  }

  @override
  Widget build(BuildContext context) {
    final folder = context.watch<AppState>().syncFolder;
    // Re-scan whenever a sync pass starts or finishes.
    if (_wasSyncing != folder.isSyncing) {
      _wasSyncing = folder.isSyncing;
      WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    }
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
            child: Row(
              children: [
                Expanded(child: Text('Waiting to upload (${_pending.length})')),
                IconButton(
                  tooltip: 'Refresh',
                  icon: const Icon(Icons.refresh, size: 20),
                  onPressed: _refresh,
                ),
                TextButton(
                  onPressed: _pending.isEmpty || folder.isSyncing
                      ? null
                      : folder.syncNow,
                  child: const Text('Upload now'),
                ),
              ],
            ),
          ),
          if (_pending.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Text('Everything on this device is uploaded.'),
            )
          else ...[
            ..._pending
                .take(100)
                .map(
                  (path) => ListTile(
                    dense: true,
                    leading: const Icon(Icons.cloud_upload_outlined, size: 20),
                    title: Text(path, overflow: TextOverflow.ellipsis),
                  ),
                ),
            if (_pending.length > 100)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text('…and ${_pending.length - 100} more'),
              ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}

class _EventRow extends StatelessWidget {
  const _EventRow({required this.event});
  final SyncFolderEvent event;

  IconData get _icon => switch (event.action) {
    SyncFolderAction.uploadNew ||
    SyncFolderAction.uploadChanged => Icons.cloud_upload_outlined,
    SyncFolderAction.downloadNew ||
    SyncFolderAction.downloadChanged => Icons.cloud_download_outlined,
    SyncFolderAction.deleteLocal ||
    SyncFolderAction.deleteRemote => Icons.delete_outline,
    SyncFolderAction.conflictKeepBoth => Icons.call_split,
    SyncFolderAction.madeOnlineOnly => Icons.cloud_outlined,
    SyncFolderAction.freedUpSpace => Icons.cloud_done_outlined,
    SyncFolderAction.downloadedOnOpen => Icons.download_done,
    SyncFolderAction.unchanged => Icons.check,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      dense: true,
      leading: Icon(_icon, size: 18, color: event.failed ? scheme.error : null),
      title: Text(event.relativePath, overflow: TextOverflow.ellipsis),
      subtitle: Text(event.error ?? event.label),
      trailing: Text(
        DateFormat.jm().format(event.at),
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
}

class _Unsupported extends StatelessWidget {
  const _Unsupported({required this.scheme});
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sync_disabled, size: 48, color: scheme.outline),
            const SizedBox(height: 14),
            Text(
              'Not available here',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            const Text(
              'Sync Folder works on Windows desktop and Android. Use the '
              'Backup tab on this platform for one-way uploads to Drive.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    ),
  );
}
