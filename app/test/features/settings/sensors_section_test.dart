import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:velorki/app/app_config.dart';
import 'package:velorki/features/sensors/data/health_gateway.dart';
import 'package:velorki/features/sensors/data/sensor_settings.dart';
import 'package:velorki/features/sensors/presentation/sensors_section.dart';
import 'package:velorki/features/sensors/data/watch_gateway.dart';
import 'package:velorki/features/sensors/testing/fake_health_gateway.dart';
import 'package:velorki/features/sensors/testing/fake_watch_gateway.dart';
import 'package:velorki/features/recording/data/recording_gateways.dart';

import '../../support/app.dart';
import '../recording/support/fakes.dart';

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  HealthGateway? gateway,
  WatchGateway? watch,
  NotificationPermissionGateway? notifications,
  Map<String, Object> initial = const <String, Object>{},
}) async {
  SharedPreferences.setMockInitialValues(initial);
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      healthGatewayProvider.overrideWithValue(gateway),
      watchGatewayProvider.overrideWithValue(watch),
      notificationPermissionProvider.overrideWithValue(
        notifications ?? FakeNotificationPermission(),
      ),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: testApp(home: const Scaffold(body: SensorsSection())),
    ),
  );
  await tester.pumpAndSettle();
  expectNoClippedText(tester);
  return container;
}

SwitchListTile _tile(WidgetTester tester, String title) =>
    tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, title));

void main() {
  // The widget suite runs as Android, so the store is Health Connect.
  final String healthTitle = l10n.settingsSensorsHealthConnect;
  // And the watch is a Wear OS one, named as any watch is.
  final String watchTitle = l10n.settingsSensorsWatch;

  testWidgets('starts off, and the write switch is dead with it', (
    tester,
  ) async {
    await _pump(tester, gateway: FakeHealthGateway());

    expect(find.text(healthTitle), findsOneWidget);
    expect(find.text(l10n.settingsSensorsHealthHint), findsOneWidget);
    expect(_tile(tester, healthTitle).value, isFalse);
    expect(_tile(tester, l10n.settingsSensorsHealthWrite).value, isTrue);
    expect(_tile(tester, l10n.settingsSensorsHealthWrite).onChanged, isNull);
  });

  testWidgets('switching it on asks the store and persists', (tester) async {
    final gateway = FakeHealthGateway();
    final container = await _pump(tester, gateway: gateway);

    await tester.tap(find.text(healthTitle));
    await tester.pumpAndSettle();

    expect(gateway.authorizations, <bool>[true], reason: 'asked to write too');
    expect(container.read(sensorSettingsProvider).health, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('sensors.health'), isTrue);
    expect(_tile(tester, l10n.settingsSensorsHealthWrite).onChanged, isNotNull);
  });

  testWidgets('an operating system that refuses leaves the switch off', (
    tester,
  ) async {
    final gateway = FakeHealthGateway(grants: false);
    final container = await _pump(tester, gateway: gateway);

    await tester.tap(find.text(healthTitle));
    await tester.pumpAndSettle();

    expect(container.read(sensorSettingsProvider).health, isFalse);
    expect(_tile(tester, healthTitle).value, isFalse);
    expect(find.text(l10n.settingsSensorsHealthDenied), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('sensors.health'), isNull);
  });

  testWidgets('switching it off asks nothing and clears the key', (
    tester,
  ) async {
    final gateway = FakeHealthGateway();
    final container = await _pump(
      tester,
      gateway: gateway,
      initial: const <String, Object>{'sensors.health': true},
    );
    expect(_tile(tester, healthTitle).value, isTrue);

    await tester.tap(find.text(healthTitle));
    await tester.pumpAndSettle();

    expect(gateway.authorizations, isEmpty);
    expect(container.read(sensorSettingsProvider).health, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('sensors.health'), isNull, reason: 'the default');
  });

  testWidgets('switching the writing off persists', (tester) async {
    final container = await _pump(
      tester,
      gateway: FakeHealthGateway(),
      initial: const <String, Object>{'sensors.health': true},
    );

    await tester.tap(find.text(l10n.settingsSensorsHealthWrite));
    await tester.pumpAndSettle();

    expect(container.read(sensorSettingsProvider).healthWrite, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('sensors.health.write'), isFalse);
  });

  testWidgets('a phone without Health Connect keeps the rows, greyed out and '
      'saying why', (tester) async {
    final gateway = FakeHealthGateway(available: false);
    final container = await _pump(
      tester,
      gateway: gateway,
      // Even a switch left on from before reads off: there is nothing to
      // read from or write to.
      initial: const <String, Object>{'sensors.health': true},
    );

    expect(_tile(tester, healthTitle).value, isFalse);
    expect(_tile(tester, healthTitle).onChanged, isNull);
    expect(
      find.text(l10n.settingsSensorsHealthMissing(healthTitle)),
      findsOneWidget,
    );
    expect(find.text(l10n.settingsSensorsHealthHint), findsNothing);
    expect(_tile(tester, l10n.settingsSensorsHealthWrite).onChanged, isNull);

    await tester.tap(find.text(healthTitle));
    await tester.pumpAndSettle();
    expect(gateway.authorizations, isEmpty, reason: 'no prompt to refuse');
    expect(find.text(l10n.settingsSensorsHealthDenied), findsNothing);
    expect(container.read(sensorSettingsProvider).health, isTrue);
  });

  testWidgets('a platform without a health store shows nothing', (
    tester,
  ) async {
    await _pump(tester);

    expect(find.byType(SwitchListTile), findsNothing);
  });

  testWidgets('no watch paired, no watch switch', (tester) async {
    await _pump(tester, gateway: FakeHealthGateway());

    expect(find.text(watchTitle), findsNothing);
  });

  testWidgets('a paired watch is offered, and switching it on asks only to '
      'post notifications', (tester) async {
    final watch = FakeWatchGateway();
    addTearDown(watch.dispose);
    final notifications = FakeNotificationPermission(granted: false);
    final container = await _pump(
      tester,
      gateway: FakeHealthGateway(),
      watch: watch,
      notifications: notifications,
    );
    expect(find.text(l10n.settingsSensorsWatchHint), findsOneWidget);
    expect(_tile(tester, watchTitle).value, isFalse);

    await tester.tap(find.text(watchTitle));
    await tester.pumpAndSettle();

    expect(container.read(sensorSettingsProvider).watch, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('sensors.watch'), isTrue);
    // The one thing asked for: a refusal leaves the switch on regardless.
    expect(notifications.requests, 1);
    expect(watch.sent, isEmpty);
  });

  testWidgets('switching the watch off is written down as a choice, so the '
      'watch app being there does not put it back on', (tester) async {
    final watch = FakeWatchGateway();
    addTearDown(watch.dispose);
    final container = await _pump(
      tester,
      gateway: FakeHealthGateway(),
      watch: watch,
      notifications: FakeNotificationPermission(granted: true),
    );
    await tester.tap(find.text(watchTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.text(watchTitle));
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('sensors.watch'), isFalse);
    container.read(sensorSettingsProvider.notifier).adoptWatchApp();
    expect(container.read(sensorSettingsProvider).watch, isFalse);
    expect(container.read(sensorSettingsProvider).watchChosen, isTrue);
  });

  testWidgets('resting the sensor at pauses is offered under the watch, and '
      'only while the watch is on', (tester) async {
    final watch = FakeWatchGateway();
    addTearDown(watch.dispose);
    final container = await _pump(
      tester,
      gateway: FakeHealthGateway(),
      watch: watch,
    );
    expect(find.text(l10n.settingsSensorsWatchRestHint), findsOneWidget);
    expect(_tile(tester, l10n.settingsSensorsWatchRest).onChanged, isNull);

    await tester.tap(find.text(watchTitle));
    await tester.pumpAndSettle();
    expect(_tile(tester, l10n.settingsSensorsWatchRest).onChanged, isNotNull);
    expect(_tile(tester, l10n.settingsSensorsWatchRest).value, isFalse);

    await tester.tap(find.text(l10n.settingsSensorsWatchRest));
    await tester.pumpAndSettle();

    expect(container.read(sensorSettingsProvider).watchRest, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('sensors.watch.rest'), isTrue);

    // Off again removes the key rather than storing the default.
    await tester.tap(find.text(l10n.settingsSensorsWatchRest));
    await tester.pumpAndSettle();
    expect(prefs.getBool('sensors.watch.rest'), isNull);
  });

  testWidgets('a watch that is not paired is not offered', (tester) async {
    final watch = FakeWatchGateway(paired: false);
    addTearDown(watch.dispose);
    await _pump(tester, gateway: FakeHealthGateway(), watch: watch);

    expect(find.text(watchTitle), findsNothing);
  });

  testWidgets('on an iPhone the switch names the Apple Watch', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final watch = FakeWatchGateway();
    addTearDown(watch.dispose);
    await _pump(tester, gateway: FakeHealthGateway(), watch: watch);

    expect(find.text(l10n.settingsSensorsAppleWatch), findsOneWidget);
    expect(find.text(watchTitle), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });
}
