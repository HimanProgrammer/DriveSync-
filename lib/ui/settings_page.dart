import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../services/app_updater.dart';
import '../models/storage_models.dart';
import '../services/settings_service.dart';
import 'cleanup_page.dart';
import 'sync_folder_page.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final settings = state.settings;
    final s = settings.value;
    final scheme = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Card(
          child: Column(
            children: [
              // The headline control: Auto vs Manual.
              SwitchListTile(
                value: s.isAuto,
                onChanged: (on) =>
                    settings.setMode(on ? SyncMode.auto : SyncMode.manual),
                title: const Text('Auto mode'),
                subtitle: Text(
                  s.isAuto
                      ? 'DriveSync offloads large, older files to Drive by '
                            'itself once a volume passes '
                            '${(s.triggerFraction * 100).round()}% full.'
                      : 'Manual: files are only uploaded when you press '
                            '"Back up now".',
                ),
                secondary: Icon(
                  s.isAuto ? Icons.autorenew : Icons.pan_tool_alt_outlined,
                ),
              ),
              const Divider(height: 1),
              SegmentedButtonRow(mode: s.mode, onChanged: settings.setMode),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: ListTile(
            leading: const Icon(Icons.brightness_6_outlined),
            title: const Text('Appearance'),
            subtitle: Text(switch (s.themeMode) {
              AppThemeMode.system => 'Follows your device setting.',
              AppThemeMode.light => 'Light, regardless of device setting.',
              AppThemeMode.dark => 'Dark, regardless of device setting.',
            }),
            trailing: DropdownButton<AppThemeMode>(
              value: s.themeMode,
              underline: const SizedBox.shrink(),
              items: const [
                DropdownMenuItem(
                  value: AppThemeMode.system,
                  child: Text('System'),
                ),
                DropdownMenuItem(
                  value: AppThemeMode.light,
                  child: Text('Light'),
                ),
                DropdownMenuItem(value: AppThemeMode.dark, child: Text('Dark')),
              ],
              onChanged: (m) =>
                  m == null ? null : settings.update(s.copyWith(themeMode: m)),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Text('When Auto mode runs'),
              ),
              ListTile(
                title: const Text('Trigger at fullness'),
                subtitle: Slider(
                  value: s.triggerFraction,
                  min: 0.5,
                  max: 0.98,
                  divisions: 24,
                  label: '${(s.triggerFraction * 100).round()}%',
                  onChanged: (v) =>
                      settings.update(s.copyWith(triggerFraction: v)),
                ),
                trailing: Text('${(s.triggerFraction * 100).round()}%'),
              ),
              ListTile(
                title: const Text('Smallest file to offload'),
                subtitle: Slider(
                  value: (s.minFileBytes / (1024 * 1024)).clamp(1, 2048),
                  min: 1,
                  max: 2048,
                  divisions: 32,
                  label: formatBytes(s.minFileBytes),
                  onChanged: (mb) => settings.update(
                    s.copyWith(minFileBytes: (mb * 1024 * 1024).round()),
                  ),
                ),
                trailing: Text(formatBytes(s.minFileBytes)),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: UploadSpeedPicker(),
              ),
              SwitchListTile(
                value: s.wifiOnly,
                onChanged: (v) => settings.update(s.copyWith(wifiOnly: v)),
                title: const Text('Upload on Wi-Fi / unmetered networks only'),
                subtitle: const Text(
                  'Keeps automatic backups off your mobile data allowance.',
                ),
              ),
              if (!s.wifiOnly)
                _MobileDataLimitTile(state: state, settings: settings, s: s),
              if (!state.sync.canDeleteLocalFiles)
                ListTile(
                  leading: Icon(Icons.shield_outlined, color: scheme.primary),
                  title: const Text('Check uploaded, then delete the file'),
                  subtitle: const Text(
                    'Not available here — the web version cannot reach '
                    'files on your device. Backed-up files stay where they '
                    'are in addition to the copy in Drive.',
                  ),
                )
              else ...[
                SwitchListTile(
                  value: s.deleteLocalAfterUpload,
                  onChanged: (v) => v
                      ? _confirmDelete(context, settings, s)
                      : settings.update(
                          s.copyWith(deleteLocalAfterUpload: false),
                        ),
                  title: const Text('Check uploaded, then delete the file'),
                  subtitle: Text(
                    'Off by default. Once Drive confirms a file was received, '
                    'DriveSync offers to remove the local copy.',
                    style: TextStyle(
                      color: s.deleteLocalAfterUpload ? scheme.error : null,
                    ),
                  ),
                ),
                if (s.deleteLocalAfterUpload)
                  SwitchListTile(
                    value: s.confirmBeforeDelete,
                    onChanged: (v) =>
                        settings.update(s.copyWith(confirmBeforeDelete: v)),
                    title: const Text('Ask before deleting each file'),
                    subtitle: Text(
                      s.confirmBeforeDelete
                          ? 'A popup asks Delete or Keep for every uploaded file.'
                          : 'No popup — files are deleted automatically the '
                                'moment each upload is confirmed.',
                      style: TextStyle(
                        color: s.confirmBeforeDelete ? null : scheme.error,
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                value: s.autoMobileBackup,
                onChanged: (v) =>
                    settings.update(s.copyWith(autoMobileBackup: v)),
                title: const Text('Auto Mobile Backup'),
                subtitle: const Text(
                  'Sweep the camera roll every 10 minutes and send new photos '
                  'and videos to Drive. Uploads wait for an allowed connection.',
                ),
                secondary: const Icon(Icons.photo_camera_back_outlined),
              ),
              ListTile(
                leading: const Icon(Icons.history),
                title: const Text('Last media check'),
                subtitle: Text(
                  state.media.lastCheck == null
                      ? 'Not run yet on this device.'
                      : '${state.media.status ?? ''} '
                            '(${state.media.lastFoundCount} found)',
                ),
                trailing: TextButton(
                  onPressed: state.checkForNewMedia,
                  child: const Text('Check now'),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: Icon(
                  state.link.isOffline
                      ? Icons.cloud_off
                      : Icons.cloud_done_outlined,
                ),
                title: const Text('Connection'),
                subtitle: Text(
                  state.link.isOffline
                      ? 'Offline. Scans, saved results and queueing all still '
                            'work; uploads resume by themselves.'
                      : '${state.link.label} — automatic uploads '
                            '${state.link.canUpload(wifiOnly: s.wifiOnly).allowed ? 'allowed' : 'held back'}.',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const _SmartOptimizeCard(),
        const SizedBox(height: 16),
        Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text('File types to offload'),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final c in FileCategory.values)
                      FilterChip(
                        label: Text(c.label),
                        selected: s.categories.contains(c),
                        onSelected: (on) {
                          final next = {...s.categories};
                          on ? next.add(c) : next.remove(c);
                          settings.update(s.copyWith(categories: next));
                        },
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (state.syncFolder.isSupported) ...[
          const SizedBox(height: 16),
          Card(
            child: ListTile(
              leading: Icon(
                Icons.sync,
                color: state.syncFolder.enabled ? scheme.primary : null,
              ),
              title: const Text('Sync Folder'),
              subtitle: Text(
                state.syncFolder.enabled
                    ? 'On — mirroring ${state.syncFolder.localPath} with '
                          'Drive, deletions included.'
                    : 'Off — a OneDrive-style two-way mirror between one '
                          'local folder and Drive.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => Scaffold(
                    appBar: AppBar(title: const Text('Sync Folder')),
                    body: const SyncFolderPage(),
                  ),
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        _UpdatesCard(updater: state.updater),
        const SizedBox(height: 16),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.devices_outlined),
                title: const Text('This device'),
                subtitle: Text(state.deviceLabel),
              ),
              ListTile(
                leading: const Icon(Icons.sim_card_outlined),
                title: const Text('Carrier check'),
                subtitle: Text(
                  state.carrier.checked
                      ? state.carrier.geminiProMessage
                      : 'Not checked on this platform.',
                ),
                trailing: TextButton(
                  onPressed: state.refreshCarrier,
                  child: const Text('Re-check'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    SettingsService settings,
    Settings s,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete local files after upload?'),
        content: const Text(
          'Once Drive confirms a file was received, DriveSync will ask — with '
          'a popup, Delete or Keep — whether to remove that file from this '
          'device. You can turn off the popup and delete automatically '
          'instead, in the setting right below this one.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep local copies'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Turn on'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await settings.update(
        s.copyWith(deleteLocalAfterUpload: true, confirmBeforeDelete: true),
      );
    }
  }
}

/// Only shown once "Wi-Fi only" is off — a byte budget for the metered
/// uploads that setting now allows, so "I don't mind mobile data" doesn't
/// have to mean "unlimited mobile data".
class _MobileDataLimitTile extends StatelessWidget {
  const _MobileDataLimitTile({
    required this.state,
    required this.settings,
    required this.s,
  });

  final AppState state;
  final SettingsService settings;
  final Settings s;

  static const _optionsMb = [0, 100, 250, 500, 1024, 2048, 5120];

  String _labelFor(int mb) {
    if (mb == 0) return 'No limit';
    return mb >= 1024
        ? '${(mb / 1024).toStringAsFixed(mb % 1024 == 0 ? 0 : 1)} GB'
        : '$mb MB';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final used = state.sync.meteredBytesUsedThisCycle;
    final exceeded = state.sync.mobileDataLimitExceeded;

    return Column(
      children: [
        ListTile(
          title: const Text('Mobile data limit'),
          subtitle: Text(
            s.mobileDataLimitMb == 0
                ? 'DriveSync will use as much mobile data as needed.'
                : '${formatBytes(used)} used this month of '
                      '${_labelFor(s.mobileDataLimitMb)}.',
            style: TextStyle(color: exceeded ? scheme.error : null),
          ),
          trailing: DropdownButton<int>(
            value: s.mobileDataLimitMb,
            underline: const SizedBox.shrink(),
            items: [
              for (final mb in _optionsMb)
                DropdownMenuItem(value: mb, child: Text(_labelFor(mb))),
            ],
            onChanged: (mb) => mb == null
                ? null
                : settings.update(s.copyWith(mobileDataLimitMb: mb)),
          ),
        ),
        if (s.mobileDataLimitMb > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: (used / (s.mobileDataLimitMb * 1024 * 1024)).clamp(
                        0,
                        1,
                      ),
                      minHeight: 6,
                      backgroundColor: scheme.surfaceContainerHighest,
                      color: exceeded ? scheme.error : scheme.primary,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                TextButton(
                  onPressed: () => _confirmReset(context),
                  child: const Text('Reset counter'),
                ),
              ],
            ),
          ),
        if (exceeded)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  size: 18,
                  color: scheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Limit reached — new uploads over mobile data are held '
                    'back until Wi-Fi returns, the month rolls over, or you '
                    'raise the limit above.',
                    style: TextStyle(color: scheme.error),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _confirmReset(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reset mobile data counter?'),
        content: const Text(
          'This zeroes this month\'s usage count immediately, without '
          'waiting for the calendar to roll over. It does not affect '
          'anything already uploaded.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (ok == true) await state.sync.resetMobileDataUsage();
  }
}

/// The explicit Auto / Manual pair, for people who want to see both options
/// rather than reason about which way a switch points.
class SegmentedButtonRow extends StatelessWidget {
  const SegmentedButtonRow({
    super.key,
    required this.mode,
    required this.onChanged,
  });

  final SyncMode mode;
  final ValueChanged<SyncMode> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: SegmentedButton<SyncMode>(
      segments: const [
        ButtonSegment(
          value: SyncMode.auto,
          icon: Icon(Icons.autorenew),
          label: Text('Auto'),
        ),
        ButtonSegment(
          value: SyncMode.manual,
          icon: Icon(Icons.pan_tool_alt_outlined),
          label: Text('Manual'),
        ),
      ],
      selected: {mode},
      onSelectionChanged: (sel) => onChanged(sel.first),
    ),
  );
}

/// "App updates": current version, check, and download + install.
class _UpdatesCard extends StatelessWidget {
  const _UpdatesCard({required this.updater});
  final AppUpdater updater;

  @override
  Widget build(BuildContext context) {
    final u = updater;
    final busy =
        u.stage == UpdateStage.checking ||
        u.stage == UpdateStage.downloading ||
        u.stage == UpdateStage.installing;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.system_update_outlined),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'App updates',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Text(
                  u.currentVersion.isEmpty ? '' : 'v${u.currentVersion}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            if (u.message != null) ...[
              const SizedBox(height: 8),
              Text(
                u.message!,
                style: u.stage == UpdateStage.error
                    ? TextStyle(color: Theme.of(context).colorScheme.error)
                    : null,
              ),
            ],
            if (u.stage == UpdateStage.downloading) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: u.progress > 0 ? u.progress : null,
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: busy ? null : () => u.check(),
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('Check for updates'),
                ),
                if (u.stage == UpdateStage.available ||
                    (u.stage == UpdateStage.error && u.available != null))
                  FilledButton.icon(
                    onPressed: u.install,
                    icon: const Icon(Icons.download, size: 18),
                    label: Text(
                      kIsWeb
                          ? 'Reload to update'
                          : 'Download & install ${u.available!.version}',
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

/// "Upload speed": how many files go up at the same time. Shared by the
/// Settings and Backup screens.
class UploadSpeedPicker extends StatelessWidget {
  const UploadSpeedPicker({super.key});

  static const speeds = {3: 'Normal', 6: 'Fast', 10: 'Max'};

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppState>().settings;
    final n = settings.value.maxConcurrentUploads;
    final current = n >= 10 ? 10 : (n >= 5 ? 6 : 3);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Upload speed', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        SegmentedButton<int>(
          segments: [
            for (final e in speeds.entries)
              ButtonSegment(
                value: e.key,
                label: Text(e.value),
                icon: Icon(
                  e.key == 3
                      ? Icons.speed_outlined
                      : e.key == 6
                      ? Icons.bolt_outlined
                      : Icons.rocket_launch_outlined,
                ),
              ),
          ],
          selected: {current},
          showSelectedIcon: false,
          onSelectionChanged: (v) => settings.update(
            settings.value.copyWith(maxConcurrentUploads: v.first),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '$current files upload at the same time. Fast and Max finish big '
          'batches of photos much sooner; use Normal on a weak connection.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// Smart Optimize: tidies Drive in spare time (sort by type, remove
/// duplicates, compress photos) and lines up files to free space locally.
class _SmartOptimizeCard extends StatelessWidget {
  const _SmartOptimizeCard();

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final settings = state.settings;
    final s = settings.value;
    final opt = state.optimizer;
    final pending = state.sync.pendingDeletions.length;

    String when(DateTime t) {
      final d = DateTime.now().difference(t);
      if (d.inMinutes < 1) return 'just now';
      if (d.inHours < 1) return '${d.inMinutes} min ago';
      if (d.inDays < 1) return '${d.inHours} h ago';
      return '${d.inDays} day(s) ago';
    }

    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            value: s.smartOptimize,
            onChanged: (v) => settings.update(s.copyWith(smartOptimize: v)),
            secondary: const Icon(Icons.auto_fix_high_outlined),
            title: const Text('Smart Optimize'),
            subtitle: const Text(
              'In spare time on Wi-Fi: sorts uploads into "By type" folders '
              '(Photos, Videos, Documents…), moves duplicate copies to Drive '
              'trash, and lists backed-up files you can free up — folder by '
              'folder. Pauses whenever a backup or scan starts.',
            ),
          ),
          SwitchListTile(
            value: s.compressPhotos,
            onChanged: (v) => settings.update(s.copyWith(compressPhotos: v)),
            secondary: const Icon(Icons.photo_size_select_large_outlined),
            title: const Text('Compress large photos'),
            subtitle: const Text(
              'Shrinks JPEGs over 1.5 MB (max 3000 px, high quality) before '
              'upload and in Drive, saving space. Slight quality loss. '
              'Videos are not compressed.',
            ),
          ),
          ListTile(
            leading: opt.running
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.history_toggle_off),
            title: Text(opt.running ? 'Optimizing…' : 'Last optimize'),
            subtitle: Text(
              opt.running
                  ? (opt.status ?? '')
                  : opt.lastRun == null
                  ? (opt.lastSummary ?? 'Not run yet.')
                  : '${when(opt.lastRun!)} — ${opt.lastSummary ?? ''}',
            ),
            trailing: opt.running
                ? TextButton(onPressed: opt.stop, child: const Text('Stop'))
                : TextButton(
                    onPressed: state.sync.isConnected ? state.optimizeNow : null,
                    child: const Text('Optimize now'),
                  ),
          ),
          if (pending > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: FilledButton.tonalIcon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      appBar: AppBar(title: const Text('Free up space')),
                      body: const CleanupPage(),
                    ),
                  ),
                ),
                icon: const Icon(Icons.cleaning_services_outlined),
                label: Text('Free up space · review $pending file(s)'),
              ),
            ),
        ],
      ),
    );
  }
}
