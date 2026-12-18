import 'package:drivesync/services/app_updater.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('isNewer compares versions numerically', () {
    expect(isNewer('1.2.4', '1.2.3'), isTrue);
    expect(isNewer('1.10.0', '1.9.9'), isTrue);
    expect(isNewer('1.2.3', '1.2.3'), isFalse);
    expect(isNewer('1.2.3', '1.2.4'), isFalse);
    expect(isNewer('2.0.0+1', '1.99.99'), isTrue);
    expect(isNewer('v1.3', '1.2.9'), isTrue);
  });
}
