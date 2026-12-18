import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_state.dart';
import '../services/app_updater.dart';
import 'backup_page.dart';
import 'browse_page.dart';
import 'dashboard_page.dart';
import 'deleted_files_page.dart';
import 'files_page.dart';
import 'history_page.dart';
import 'settings_page.dart';
import 'splash_screen.dart';
import 'widgets/auto_mode_dialog.dart';
import 'widgets/demo_tour.dart';
import 'widgets/drivesync_logo.dart';

/// Adaptive shell: a rail on desktop/tablet, a bottom bar on phones. Same
/// pages everywhere, so the Android app and the web dashboard stay in step.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  bool _promptScheduled = false;

  /// The tour shows once, on the very first launch. After it's finished or
  /// skipped it never comes back on its own — the (?) button replays it.
  bool _showTour = false;
  static const _kTourSeen = 'dv.tourSeen';

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      if (!mounted) return;
      if (!(prefs.getBool(_kTourSeen) ?? false)) {
        setState(() => _showTour = true);
      }
    });
  }

  void _finishTour() {
    setState(() => _showTour = false);
    SharedPreferences.getInstance().then((p) => p.setBool(_kTourSeen, true));
  }

  static const _destinations = <NavigationDestination>[
    NavigationDestination(
      icon: Icon(Icons.donut_small_outlined),
      selectedIcon: Icon(Icons.donut_small),
      label: 'Dashboard',
    ),
    NavigationDestination(
      icon: Icon(Icons.folder_outlined),
      selectedIcon: Icon(Icons.folder),
      label: 'Files',
    ),
    NavigationDestination(
      icon: Icon(Icons.cloud_upload_outlined),
      selectedIcon: Icon(Icons.cloud_upload),
      label: 'Backup',
    ),
    NavigationDestination(
      icon: Icon(Icons.history_outlined),
      selectedIcon: Icon(Icons.history),
      label: 'History',
    ),
    NavigationDestination(
      icon: Icon(Icons.delete_sweep_outlined),
      selectedIcon: Icon(Icons.delete_sweep),
      label: 'Deleted',
    ),
    NavigationDestination(
      icon: Icon(Icons.settings_outlined),
      selectedIcon: Icon(Icons.settings),
      label: 'Settings',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();

    if (state.busy && state.volumes.isEmpty) {
      return const DriveSyncSplash();
    }
    // The auto-mode choice waits until the tour is out of the way so the two
    // overlays never compete for the screen.
    if (!_showTour) _maybePromptForAutoMode(state);
    _maybeAskMobileData(state);
    _maybeAskFreeSpace(state);
    _maybeOfferUpdate(state);

    final pages = [
      const DashboardPage(),
      const _FilesTab(),
      const BackupPage(),
      const HistoryPage(),
      const DeletedFilesPage(),
      const SettingsPage(),
    ];
    final wide = MediaQuery.sizeOf(context).width >= 900;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const DriveSyncLogo(size: 26),
            const SizedBox(width: 10),
            const Text('DriveSync'),
            const SizedBox(width: 12),
            if (wide)
              Text(
                state.deviceLabel,
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
        ),
        actions: [
          _LinkChip(state: state),
          const SizedBox(width: 8),
          _ModeChip(auto: state.settings.value.isAuto),
          const SizedBox(width: 12),
          if (!_showTour)
            IconButton(
              tooltip: 'Show tour again',
              onPressed: () => setState(() => _showTour = true),
              icon: const Icon(Icons.help_outline),
            ),
        ],
      ),
      body: Stack(
        children: [
          Row(
            children: [
              if (wide)
                NavigationRail(
                  selectedIndex: _index,
                  onDestinationSelected: (i) => setState(() => _index = i),
                  labelType: NavigationRailLabelType.all,
                  destinations: [
                    for (final d in _destinations)
                      NavigationRailDestination(
                        icon: d.icon,
                        selectedIcon: d.selectedIcon,
                        label: Text(d.label),
                      ),
                  ],
                ),
              Expanded(child: pages[_index]),
            ],
          ),
          if (_showTour)
            DemoTour(
              wide: wide,
              onStepChanged: (i) => setState(() => _index = i),
              onFinished: _finishTour,
            ),
        ],
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: (i) => setState(() => _index = i),
              destinations: _destinations,
            ),
    );
  }

  /// Auto mode is opt-in and the choice is asked for exactly once, before any
  /// file is uploaded — never silently enabled.
  String? _offeredVersion;

  /// One popup per new version: "DriveSync X is available — Update now?"
  void _maybeOfferUpdate(AppState state) {
    final u = state.updater;
    final v = u.available?.version;
    if (u.stage != UpdateStage.available || v == null || v == _offeredVersion) {
      return;
    }
    _offeredVersion = v;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final now = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.system_update_outlined),
          title: Text('DriveSync $v is available'),
          content: Text(
            'You have ${u.currentVersion}. '
            '${kIsWeb ? 'Reload to get the new version.' : 'Download and install it now? Your settings and sign-in are kept.'}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Later'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Update now'),
            ),
          ],
        ),
      );
      if (now == true) await u.install();
    });
  }

  bool _mobileDialogOpen = false;
  bool _freeSpaceDialogOpen = false;

  /// "No Wi-Fi: upload now on mobile data, or later on Wi-Fi?"
  void _maybeAskMobileData(AppState state) {
    if (_mobileDialogOpen || !state.sync.needsMobileDataChoice) return;
    _mobileDialogOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final pending = state.sync.status.pendingCount;
      final now = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.signal_cellular_alt),
          title: const Text('No Wi-Fi'),
          content: Text(
            'Upload $pending file(s) now using mobile data, or wait and '
            'upload later on Wi-Fi?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Later (Wi-Fi)'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Upload now'),
            ),
          ],
        ),
      );
      _mobileDialogOpen = false;
      if (now == true) {
        await state.sync.uploadOnMobileDataNow();
      } else {
        state.sync.waitForWifi();
      }
    });
  }

  /// After a backup finishes: "Delete these from your phone: Now / Later?"
  void _maybeAskFreeSpace(AppState state) {
    final batch = state.sync.askToFreeSpace;
    if (_freeSpaceDialogOpen || batch.isEmpty || state.sync.status.running) {
      return;
    }
    _freeSpaceDialogOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final tasks = List.of(batch);
      state.sync.freeSpacePromptShown();
      final bytes = tasks.fold<int>(0, (a, t) => a + t.file.bytes);
      final mb = bytes / (1024 * 1024);
      final size = mb >= 1024
          ? '${(mb / 1024).toStringAsFixed(1)} GB'
          : '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
      final now = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.cloud_done_outlined),
          title: const Text('Upload complete'),
          content: Text(
            '${tasks.length} file(s) ($size) are now safe in Google Drive.\n\n'
            'Delete them from this phone to free up space? You can also do '
            'this later from the Backup tab.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Later'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Delete now'),
            ),
          ],
        ),
      );
      _freeSpaceDialogOpen = false;
      if (now == true) {
        final deleted = await state.sync.confirmDeleteMany(tasks);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              deleted == tasks.length
                  ? 'Freed $size — files deleted from this phone.'
                  : 'Deleted $deleted of ${tasks.length}. The rest changed '
                        'after uploading or could not be deleted, so they '
                        'were kept.',
            ),
          ),
        );
      }
    });
  }

  void _maybePromptForAutoMode(AppState state) {
    if (_promptScheduled || state.busy || !state.needsAutoModePrompt) return;
    _promptScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await showAutoModeDialog(context, state);
    });
  }
}

/// Offline / mobile-data / online, so it is always obvious why an upload is
/// waiting rather than running.
class _LinkChip extends StatelessWidget {
  const _LinkChip({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final offline = state.link.isOffline;
    final metered = state.link.isMetered;
    return Tooltip(
      message: offline
          ? 'Offline — showing saved results. Uploads resume automatically.'
          : metered
          ? 'On mobile data'
          : 'Online',
      child: Chip(
        avatar: Icon(
          offline
              ? Icons.cloud_off
              : metered
              ? Icons.signal_cellular_alt
              : Icons.wifi,
          size: 18,
          color: offline ? scheme.onErrorContainer : scheme.onSurfaceVariant,
        ),
        label: Text(state.link.label),
        backgroundColor: offline
            ? scheme.errorContainer
            : scheme.surfaceContainerHighest,
        side: BorderSide.none,
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({required this.auto});
  final bool auto;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Chip(
      avatar: Icon(
        auto ? Icons.autorenew : Icons.pan_tool_alt_outlined,
        size: 18,
        color: auto ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
      ),
      label: Text(auto ? 'Auto' : 'Manual'),
      backgroundColor: auto
          ? scheme.primaryContainer
          : scheme.surfaceContainerHighest,
      side: BorderSide.none,
    );
  }
}

/// Files tab: browse every folder with checkboxes on folders and files
/// (a ticked folder backs up everything inside it, subfolders included), or
/// the scan's "Largest files" shortlist.
class _FilesTab extends StatelessWidget {
  const _FilesTab();

  @override
  Widget build(BuildContext context) => const DefaultTabController(
    length: 2,
    child: Column(
      children: [
        TabBar(
          tabs: [
            Tab(
              icon: Icon(Icons.folder_open_outlined),
              text: 'Folders & files',
            ),
            Tab(icon: Icon(Icons.sort), text: 'Largest files'),
          ],
        ),
        Expanded(
          child: TabBarView(
            physics: NeverScrollableScrollPhysics(),
            children: [BrowsePage(), FilesPage()],
          ),
        ),
      ],
    ),
  );
}
