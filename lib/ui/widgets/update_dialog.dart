import 'package:flutter/material.dart';
import 'package:ota_update/ota_update.dart';

import '../../services/update_service.dart';

/// Offers a newer APK, then downloads it and hands it to Android's installer.
Future<void> showUpdateDialog(BuildContext context, AppUpdate update) async {
  final install = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(Icons.system_update),
      title: const Text('Update available'),
      content: const Text(
        'A new version of DriveSync is ready. Download and install it now? '
        'Your settings and backups are kept.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Later'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Update'),
        ),
      ],
    ),
  );
  if (install != true || !context.mounted) return;

  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(
    const SnackBar(content: Text('Downloading update…')),
  );
  try {
    OtaUpdate()
        .execute(update.apkUrl, destinationFilename: 'DriveSync-update.apk')
        .listen((event) {
          final failed = switch (event.status) {
            OtaStatus.DOWNLOADING || OtaStatus.INSTALLING => false,
            OtaStatus.INSTALLATION_DONE => false,
            _ => true,
          };
          if (failed) {
            messenger.showSnackBar(
              SnackBar(
                content: Text(
                  'Update failed (${event.status.name}). '
                  'Allow DriveSync to install apps, then try again.',
                ),
              ),
            );
          }
        });
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Update failed: $e')));
  }
}
