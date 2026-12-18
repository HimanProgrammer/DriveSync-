import 'package:drivesync/app_state.dart';
import 'package:drivesync/services/offline_cache.dart';
import 'package:drivesync/services/settings_service.dart';
import 'package:drivesync/ui/browse_page.dart';
import 'package:drivesync/ui/settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late AppState state;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    state = AppState(
      settings: await SettingsService.load(),
      cache: await OfflineCache.load(),
    );
  });

  Future<void> pumpPhone(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1080, 2200);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(home: Scaffold(body: child)),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('Folders & files lays out on a phone', (tester) async {
    await pumpPhone(tester, const BrowsePage());
    expect(tester.takeException(), isNull);
  });

  testWidgets('Upload speed picker lays out on a phone', (tester) async {
    await pumpPhone(tester, const UploadSpeedPicker());
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Max'));
    await tester.pump();
    expect(state.settings.value.maxConcurrentUploads, 10);
    state.media.stop();
  });
}
