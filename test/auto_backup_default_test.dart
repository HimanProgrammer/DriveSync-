import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:drivesync/services/settings_service.dart';

void main() {
  test('old install with backup off is switched on once', () async {
    SharedPreferences.setMockInitialValues({'dv.autoMobileBackup': false});
    var s = await SettingsService.load();
    expect(s.value.autoMobileBackup, isTrue);
    await s.update(s.value.copyWith(autoMobileBackup: false));
    s = await SettingsService.load();
    expect(s.value.autoMobileBackup, isFalse); // user choice sticks afterwards
  });
  test('fresh install defaults on', () async {
    SharedPreferences.setMockInitialValues({});
    expect((await SettingsService.load()).value.autoMobileBackup, isTrue);
  });
}
