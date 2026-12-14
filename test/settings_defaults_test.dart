import 'package:drivesync/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('a fresh install starts with Auto mode and Auto Mobile Backup on',
      () async {
    SharedPreferences.setMockInitialValues({});
    final s = (await SettingsService.load()).value;
    expect(s.isAuto, isTrue);
    expect(s.autoMobileBackup, isTrue);
  });

  test('an older install saved as Manual is switched to Auto once', () async {
    SharedPreferences.setMockInitialValues({
      'dv.mode': 'manual',
      'dv.autoMobileBackup': false,
    });
    final s = (await SettingsService.load()).value;
    expect(s.isAuto, isTrue);
    expect(s.autoMobileBackup, isTrue);
  });

  test('turning Auto off afterwards sticks across launches', () async {
    SharedPreferences.setMockInitialValues({
      'dv.mode': 'manual',
      'dv.autoMobileBackup': false,
      'dv.autoDefaultsApplied': true,
    });
    final s = (await SettingsService.load()).value;
    expect(s.isAuto, isFalse);
    expect(s.autoMobileBackup, isFalse);
  });
}
