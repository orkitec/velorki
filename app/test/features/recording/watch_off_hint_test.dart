import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:velorki/features/recording/presentation/recording_screen.dart';
import 'package:velorki/features/sensors/application/watch_ride_bridge.dart';
import 'package:velorki/features/sensors/presentation/sensors_section.dart';

import '../../support/app.dart';
import 'support/pump.dart';

/// The Record tab's one line about a watch that is switched off.
///
/// When it is raised is the bridge's business and is tested there
/// (`watch_ride_bridge_test.dart`); this is what the rider sees of it.
void main() {
  ProviderContainer containerOf(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(RecordingScreen)));

  testWidgets('nothing is said while the hint is not raised', (tester) async {
    await pumpRecordingApp(tester);

    expect(find.text(l10n.recordingWatchOff), findsNothing);
  });

  testWidgets('says that the watch is off and leads to its switch', (
    tester,
  ) async {
    await pumpRecordingApp(tester);
    final container = containerOf(tester);

    container.read(watchOffHintProvider.notifier).raise();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.text(l10n.recordingWatchOff), findsOneWidget);
    // Taken down as it is shown, so coming back to the tab does not say it
    // twice.
    expect(container.read(watchOffHintProvider), isFalse);

    await tester.tap(find.widgetWithText(SnackBarAction, l10n.settingsSensors));
    await tester.pumpAndSettle();

    expect(find.byType(SensorsSection), findsOneWidget);
  });

  testWidgets('a hint raised before the tab was built is still shown', (
    tester,
  ) async {
    // A ride that was running when the app came up: the bridge raised the
    // hint before there was a Record tab to listen.
    await pumpRecordingApp(
      tester,
      extraOverrides: [watchOffHintProvider.overrideWith(_Raised.new)],
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.text(l10n.recordingWatchOff), findsOneWidget);
  });
}

class _Raised extends WatchOffHint {
  @override
  bool build() => true;
}
