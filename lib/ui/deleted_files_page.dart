import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../models/storage_models.dart';
import '../models/sync_models.dart';
import 'widgets/local_thumb.dart';

/// "Deleted files": every file that's safe in Google Drive, and what happened
/// to its copy on this device — deleted, still here (waiting for a decision),
/// kept, or couldn't be deleted. List or grid, like History.
class DeletedFilesPage extends StatefulWidget {
  const DeletedFilesPage({super.key});

  @override
  State<DeletedFilesPage> createState() => _DeletedFilesPageState();
}

enum _Filter { all, deleted, notDeleted }

enum _Status { deleted, onDevice, kept, failed }

class _Item {
  _Item({
    required this.file,
    required this.status,
    this.at,
    this.reason,
    this.task,
    this.record,
  });
  final FileEntry file;
  final _Status status;
  final DateTime? at;
  final String? reason;
  final SyncTask? task; // still on device, waiting
  final DeletionRecord? record; // decided earlier
}

class _DeletedFilesPageState extends State<DeletedFilesPage> {
  _Filter _filter = _Filter.all;
  bool _grid = false;

  List<_Item> _items(AppState state) {
    final waiting = state.sync.pendingDeletions;
    final waitingPaths = waiting.map((t) => t.file.path).toSet();
    return [
      for (final t in waiting)
        _Item(file: t.file, status: _Status.onDevice, task: t),
      for (final r in state.sync.deletionLog)
        if (!waitingPaths.contains(r.file.path))
          _Item(
            file: r.file,
            status: switch (r.status) {
              PhoneCopyStatus.deleted => _Status.deleted,
              PhoneCopyStatus.kept => _Status.kept,
              PhoneCopyStatus.failed => _Status.failed,
            },
            at: r.at,
            reason: r.reason,
            record: r,
          ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final all = _items(state);
    final deleted = all.where((i) => i.status == _Status.deleted).toList();
    final notDeleted = all.where((i) => i.status != _Status.deleted).toList();
    final shown = switch (_filter) {
      _Filter.all => all,
      _Filter.deleted => deleted,
      _Filter.notDeleted => notDeleted,
    };
    final freed = deleted.fold<int>(0, (a, i) => a + i.file.bytes);
    final waiting = state.sync.pendingDeletions;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 8, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Deleted files',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              Text(
                '${deleted.length} deleted · ${formatBytes(freed)} freed',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              IconButton(
                tooltip: _grid ? 'Switch to list' : 'Switch to grid',
                onPressed: () => setState(() => _grid = !_grid),
                icon: Icon(
                  _grid ? Icons.view_list_outlined : Icons.grid_view_outlined,
                ),
              ),
            ],
          ),
        ),
        if (!state.sync.canDeleteLocalFiles)
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 4, 20, 0),
            child: Text(
              'Deleting copies after upload works in the Android app and the '
              'Windows app. The web version can only show this list.',
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ChoiceChip(
                label: Text('All (${all.length})'),
                selected: _filter == _Filter.all,
                onSelected: (_) => setState(() => _filter = _Filter.all),
              ),
              ChoiceChip(
                avatar: const Icon(Icons.delete_outline, size: 18),
                label: Text('Deleted (${deleted.length})'),
                selected: _filter == _Filter.deleted,
                onSelected: (_) => setState(() => _filter = _Filter.deleted),
              ),
              ChoiceChip(
                avatar: const Icon(Icons.smartphone, size: 18),
                label: Text('Not deleted (${notDeleted.length})'),
                selected: _filter == _Filter.notDeleted,
                onSelected: (_) => setState(() => _filter = _Filter.notDeleted),
              ),
              if (waiting.isNotEmpty && state.sync.canDeleteLocalFiles)
                FilledButton.icon(
                  onPressed: () => _deleteAllWaiting(context, state),
                  icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                  label: Text('Delete ${waiting.length} from device'),
                ),
            ],
          ),
        ),
        Expanded(
          child: shown.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      all.isEmpty
                          ? 'Nothing yet. After a backup, files that are safe '
                                'in Google Drive show here — and whether their '
                                'copy on this device was deleted.'
                          : 'No files in this view.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : _grid
              ? GridView.builder(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 200,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: 0.78,
                  ),
                  itemCount: shown.length,
                  itemBuilder: (c, i) => _Tile(item: shown[i]),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
                  itemCount: shown.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (c, i) => _Row(item: shown[i]),
                ),
        ),
      ],
    );
  }

  Future<void> _deleteAllWaiting(BuildContext context, AppState state) async {
    final tasks = List.of(state.sync.pendingDeletions);
    final bytes = tasks.fold<int>(0, (a, t) => a + t.file.bytes);
    final ok = await _confirmDelete(
      context,
      '${tasks.length} file(s) (${formatBytes(bytes)})',
    );
    if (!ok || !context.mounted) return;
    final deleted = await state.sync.confirmDeleteMany(tasks);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Deleted $deleted of ${tasks.length} from device.'),
      ),
    );
  }
}

Future<bool> _confirmDelete(BuildContext context, String what) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete $what from this device?'),
        content: const Text(
          'They are already safe in Google Drive. Only the copy on this '
          'device is deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('No'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Yes, delete'),
          ),
        ],
      ),
    ) ==
    true;

({IconData icon, String label, Color Function(ColorScheme) color}) _look(
  _Status s,
) => switch (s) {
  _Status.deleted => (
    icon: Icons.check_circle,
    label: 'Deleted from device',
    color: (c) => Colors.green.shade700,
  ),
  _Status.onDevice => (
    icon: Icons.smartphone,
    label: 'Not deleted · on device',
    color: (c) => c.primary,
  ),
  _Status.kept => (
    icon: Icons.bookmark_outline,
    label: 'Not deleted · kept',
    color: (c) => c.onSurfaceVariant,
  ),
  _Status.failed => (
    icon: Icons.error_outline,
    label: 'Not deleted · error',
    color: (c) => c.error,
  ),
};

IconData _iconFor(FileCategory c) => switch (c) {
  FileCategory.images => Icons.image_outlined,
  FileCategory.videos => Icons.movie_outlined,
  FileCategory.audio => Icons.music_note_outlined,
  FileCategory.documents => Icons.description_outlined,
  FileCategory.archives => Icons.inventory_2_outlined,
  _ => Icons.insert_drive_file_outlined,
};

Widget _thumb(_Item item, double size, BuildContext context) {
  final icon = Icon(
    _iconFor(item.file.category),
    size: size * 0.55,
    color: Theme.of(context).colorScheme.onSurfaceVariant,
  );
  // Deleted files are gone from the device — no preview to load.
  if (item.status == _Status.deleted ||
      item.file.category != FileCategory.images) {
    return SizedBox(
      width: size,
      height: size,
      child: Center(child: icon),
    );
  }
  return ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: localThumb(item.file.path, size, icon),
  );
}

List<PopupMenuEntry<String>> _menu(_Item item, AppState state) => [
  if (item.status != _Status.deleted && state.sync.canDeleteLocalFiles)
    const PopupMenuItem(value: 'delete', child: Text('Delete from device')),
  if (item.status == _Status.onDevice)
    const PopupMenuItem(value: 'keep', child: Text('Keep on device')),
];

Future<void> _act(
  BuildContext context,
  AppState state,
  _Item item,
  String v,
) async {
  if (v == 'keep' && item.task != null) {
    state.sync.keepFile(item.task!);
    return;
  }
  if (v != 'delete') return;
  if (!await _confirmDelete(context, '"${item.file.name}"')) return;
  if (item.task != null) {
    await state.sync.confirmDelete(item.task!);
  } else if (item.record != null) {
    await state.sync.deleteFromRecord(item.record!);
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.item});
  final _Item item;

  @override
  Widget build(BuildContext context) {
    final state = context.read<AppState>();
    final scheme = Theme.of(context).colorScheme;
    final look = _look(item.status);
    final menu = _menu(item, state);
    final when = item.at == null
        ? ''
        : ' · ${DateFormat.yMMMd().add_jm().format(item.at!)}';
    return ListTile(
      leading: _thumb(item, 44, context),
      title: Text(item.file.name, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${formatBytes(item.file.bytes)} · ${look.label}$when'
        '${item.reason == null ? '' : '\n${item.reason}'}',
        style: TextStyle(color: look.color(scheme)),
      ),
      isThreeLine: item.reason != null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(look.icon, color: look.color(scheme), size: 20),
          if (menu.isNotEmpty)
            PopupMenuButton<String>(
              itemBuilder: (_) => menu,
              onSelected: (v) => _act(context, state, item, v),
            ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.item});
  final _Item item;

  @override
  Widget build(BuildContext context) {
    final state = context.read<AppState>();
    final scheme = Theme.of(context).colorScheme;
    final look = _look(item.status);
    final menu = _menu(item, state);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: LayoutBuilder(
                      builder: (c, box) => Center(
                        child: _thumb(item, box.biggest.shortestSide, context),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 0,
                    right: 0,
                    child: Icon(look.icon, color: look.color(scheme)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              item.file.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            Text(
              formatBytes(item.file.bytes),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    look.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: look.color(scheme)),
                  ),
                ),
                if (menu.isNotEmpty)
                  SizedBox(
                    width: 32,
                    height: 32,
                    child: PopupMenuButton<String>(
                      padding: EdgeInsets.zero,
                      iconSize: 18,
                      itemBuilder: (_) => menu,
                      onSelected: (v) => _act(context, state, item, v),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
