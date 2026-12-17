import 'package:flutter/material.dart';
import 'package:googleapis/drive/v3.dart' as gdrive;
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';

/// DriveSync's files in Google Drive's trash: restore them, or delete them
/// forever. Drive empties its trash by itself after 30 days.
class TrashPage extends StatefulWidget {
  const TrashPage({super.key});

  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  List<gdrive.File>? _items;
  String? _error;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final drive = context.read<AppState>().drive;
    if (drive == null) {
      setState(() => _error = 'Connect Google Drive on the Dashboard first.');
      return;
    }
    setState(() => _error = null);
    try {
      final items = await drive.listTrash();
      if (mounted) setState(() => _items = items);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<bool> _confirm(String title, String body, String action) async =>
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

  Future<void> _act(gdrive.File f, {required bool forever}) async {
    final drive = context.read<AppState>().drive;
    if (drive == null) return;
    if (forever &&
        !await _confirm(
          'Delete "${f.name}" forever?',
          'This cannot be undone.',
          'Yes, delete forever',
        )) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy.add(f.id!));
    try {
      if (forever) {
        await drive.delete(f.id!);
      } else {
        await drive.restore(f.id!);
        // Brings it straight back into the Sync Folder list.
        if (!mounted) return;
        context.read<AppState>().syncFolder.syncNow();
      }
      setState(() => _items?.removeWhere((x) => x.id == f.id));
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            forever ? '"${f.name}" deleted forever.' : '"${f.name}" restored.',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Failed: $e')));
    } finally {
      if (mounted) setState(() => _busy.remove(f.id));
    }
  }

  Future<void> _emptyAll() async {
    final items = _items ?? const [];
    if (items.isEmpty) return;
    if (!await _confirm(
      'Empty DriveSync trash?',
      'Deletes all ${items.length} file(s) forever. This cannot be undone. '
          '(Only files DriveSync made — your other Drive trash is untouched.)',
      'Yes, empty trash',
    )) {
      return;
    }
    if (!mounted) return;
    final drive = context.read<AppState>().drive!;
    for (final f in List.of(items)) {
      try {
        await drive.delete(f.id!);
        if (mounted) setState(() => _items?.remove(f));
      } catch (_) {}
    }
  }

  String _size(String? raw) {
    final b = int.tryParse(raw ?? '');
    if (b == null) return '';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    if (b < 1024 * 1024 * 1024) {
      return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Trash'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _load,
            icon: const Icon(Icons.refresh),
          ),
          TextButton(
            onPressed: (items?.isEmpty ?? true) ? null : _emptyAll,
            child: const Text('Empty trash'),
          ),
        ],
      ),
      body: _error != null
          ? Center(child: Text(_error!))
          : items == null
          ? const Center(child: CircularProgressIndicator())
          : items.isEmpty
          ? const Center(child: Text('Trash is empty.'))
          : ListView(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Text(
                    'Files deleted from your Sync Folder go here. Google '
                    'Drive deletes them forever after 30 days.',
                  ),
                ),
                ...items.map((f) {
                  final busy = _busy.contains(f.id);
                  final when = f.trashedTime ?? f.modifiedTime;
                  return ListTile(
                    leading: const Icon(Icons.delete_outline),
                    title: Text(f.name ?? '', overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [
                        _size(f.size),
                        if (when != null)
                          'Deleted ${DateFormat.yMMMd().format(when.toLocal())}',
                      ].where((x) => x.isNotEmpty).join(' · '),
                    ),
                    trailing: busy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Restore',
                                icon: const Icon(Icons.restore),
                                onPressed: () => _act(f, forever: false),
                              ),
                              IconButton(
                                tooltip: 'Delete forever',
                                icon: const Icon(Icons.delete_forever),
                                onPressed: () => _act(f, forever: true),
                              ),
                            ],
                          ),
                  );
                }),
              ],
            ),
    );
  }
}
