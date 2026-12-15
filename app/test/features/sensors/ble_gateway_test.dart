import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/features/sensors/data/ble_gateway.dart';

void main() {
  group('supported platforms', () {
    test('the phones have a radio', () {
      expect(bleSupportedOn(TargetPlatform.iOS), isTrue);
      expect(bleSupportedOn(TargetPlatform.android), isTrue);
    });

    test('the desktop builds are left without one', () {
      expect(bleSupportedOn(TargetPlatform.macOS), isFalse);
      expect(bleSupportedOn(TargetPlatform.linux), isFalse);
      expect(bleSupportedOn(TargetPlatform.windows), isFalse);
    });
  });
}
