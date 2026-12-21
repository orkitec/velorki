import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:velorki/app/app_config.dart';
import 'package:velorki/features/navigation/application/navigation_controller.dart';
import 'package:velorki/features/navigation/domain/navigation_progress.dart';
import 'package:velorki/features/recording/application/ride_finish_request.dart';
import 'package:velorki/features/recording/data/live_activity.dart';
import 'package:velorki/features/recording/data/recording_service.dart';
import 'package:velorki/features/recording/domain/recording_snapshot.dart';
import 'package:velorki/features/sensors/application/sensor_hub.dart';
import 'package:velorki/features/sensors/application/watch_ride_bridge.dart';
import 'package:velorki/features/sensors/data/sensor_settings.dart';
import 'package:velorki/features/sensors/data/watch_gateway.dart';
import 'package:velorki/app/theme.dart';
import 'package:velorki/features/sensors/data/watch_protocol.dart';
import 'package:velorki/features/settings/data/appearance_controller.dart';
import 'package:velorki/features/sensors/data/watch_sensor_source.dart';
import 'package:velorki/features/sensors/testing/fake_watch_gateway.dart';
import 'package:velorki/features/settings/data/units.dart';
import 'package:velorki/l10n/generated/app_localizations.dart';
import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';

import '../recording/support/fakes.dart';

/// When the ride under test started.
final DateTime _start = DateTime.utc(2026, 9, 18, 10);

/// A turn to the left, somewhere along the route.
const TurnHint _left = TurnHint(
  pointIndex: 10,
  kind: TurnKind.left,
  distanceToNextM: 500,
);

RecordingSnapshot _snapshot({
  double distanceM = 3200,
  Duration elapsed = const Duration(seconds: 42),
  double speedMps = 5,
  RecordingStatus status = RecordingStatus.active,
}) => RecordingSnapshot(
  rideId: 'ride-1',
  status: status,
  startedAt: _start,
  distanceM: distanceM,
  elapsed: elapsed,
  speedMps: speedMps,
  lastPosition: const LatLng(48, 11),
);

/// A navigator that reports whatever the test puts in it; the real one needs a
/// route and a stream of fixes to say anything.
class _StubNavigation extends NavigationController {
  _StubNavigation(this._progress);

  NavigationProgress? _progress;

  @override
  NavigationProgress? build() => _progress;

  /// Reports [progress] from now on.
  void emit(NavigationProgress? progress) {
    _progress = progress;
    state = progress;
  }
}

/// A clock the test winds forward by hand.
class _Clock {
  DateTime now = _start;

  void advance(Duration by) => now = now.add(by);
}

/// The bridge with a fake watch on one side and a fake recorder on the other.
class _Harness {
  _Harness._(
    this.container,
    this.service,
    this.navigation,
    this.watch,
    this.clock,
  );

  static Future<_Harness> create({
    bool enabled = true,
    bool reachable = true,
    bool rest = false,
    bool switchedOffByRider = false,
    bool appInstalled = false,
    NavigationProgress? progress,
  }) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      if (enabled) 'sensors.watch': true,
      if (switchedOffByRider) 'sensors.watch': false,
      if (rest) 'sensors.watch.rest': true,
    });
    final prefs = await SharedPreferences.getInstance();
    final service = FakeRecordingService();
    final navigation = _StubNavigation(progress);
    final watch = FakeWatchGateway(
      reachable: reachable,
      appInstalled: appInstalled,
    );
    final clock = _Clock();
    final container = ProviderContainer(
      overrides: <Override>[
        sharedPreferencesProvider.overrideWithValue(prefs),
        // The figures go to the watch already formatted, so the test has to
        // pin the units and the language the same way the app does.
        localeCountryProvider.overrideWithValue(null),
        recordingServiceProvider.overrideWithValue(service),
        navigationControllerProvider.overrideWith(() => navigation),
        navigationLocalizationsProvider.overrideWithValue(
          lookupAppLocalizations(const Locale('en')),
        ),
        watchGatewayProvider.overrideWithValue(watch),
        watchClockProvider.overrideWithValue(() => clock.now),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(service.dispose);
    addTearDown(watch.dispose);
    // `bootstrap()` does exactly this: a provider nobody reads is one that
    // never exists, and then it observes nothing.
    container.read(watchRideBridgeProvider);
    final harness = _Harness._(container, service, navigation, watch, clock);
    await harness.settle();
    return harness;
  }

  final ProviderContainer container;
  final FakeRecordingService service;
  final _StubNavigation navigation;
  final FakeWatchGateway watch;
  final _Clock clock;

  /// Pushes one snapshot through the recorder and lets the bridge react.
  Future<void> record(RecordingSnapshot snapshot) async {
    service.emit(snapshot);
    await settle();
  }

  /// Ends the ride, as the record screen does when the rider saves.
  Future<void> finish() => record(
    RecordingSnapshot(
      rideId: 'ride-1',
      status: RecordingStatus.idle,
      startedAt: _start,
    ),
  );

  /// Plays the watch: sends [message] as if it had come off the wrist.
  Future<void> fromWatch(Map<String, Object?> message) async {
    watch.receive(message);
    await settle();
  }

  /// Taps a button on the wrist.
  Future<void> tap(String command) => fromWatch(<String, Object?>{
    watchTypeKey: watchCommandType,
    watchCommandKey: command,
  });

  /// The last context the watch was given, or `null` when it was given none.
  Map<String, Object?>? get lastContext =>
      watch.contexts.isEmpty ? null : watch.contexts.last;

  /// Everything the phone asked the watch to do with its workout, in order.
  List<Object?> get workouts => <Object?>[
    for (final message in watch.sent)
      if (message[watchTypeKey] == watchWorkoutType)
        message[watchWorkoutActionKey],
  ];

  /// Lets the streams deliver and the bridge's queue drain.
  Future<void> settle() async {
    for (var i = 0; i < 3; i++) {
      await Future<void>.delayed(Duration.zero);
      await container.read(watchRideBridgeProvider.notifier).settled;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the watch as a sensor', () {
    test('turns what the wrist measures into a reading in the hub', () async {
      final harness = await _Harness.create();
      final at = _start.add(const Duration(minutes: 1));

      await harness.fromWatch(<String, Object?>{
        watchTypeKey: watchHeartRateType,
        watchBpmKey: 150,
        watchAtKey: at.millisecondsSinceEpoch,
      });

      final snapshot = harness.container.read(sensorHubProvider);
      expect(snapshot.heartRateBpm, 150);
      expect(snapshot.heartRateAt, at);
      expect(snapshot.liveSourceIds, contains(watchSensorSourceId));
    });

    test('registers nothing at all while the switch is off', () async {
      final harness = await _Harness.create(enabled: false);

      await harness.record(_snapshot());
      await harness.fromWatch(<String, Object?>{
        watchTypeKey: watchHeartRateType,
        watchBpmKey: 150,
        watchAtKey: _start.millisecondsSinceEpoch,
      });

      expect(harness.container.read(sensorHubProvider).heartRateBpm, isNull);
      expect(harness.watch.contexts, isEmpty);
      expect(harness.watch.launches, 0);
      // The one thing the wrist is told: why nothing comes of what it sends.
      expect(harness.watch.sent, <Object?>[
        <String, Object?>{watchTypeKey: watchSwitchedOffType},
      ]);
    });

    test('is given up when the switch goes off mid-ride', () async {
      final harness = await _Harness.create();
      await harness.record(_snapshot());

      await harness.container
          .read(sensorSettingsProvider.notifier)
          .setWatch(false);
      await harness.settle();

      // The watch is told to stop measuring, and its readings no longer
      // reach the hub.
      expect(harness.workouts, <Object?>[watchWorkoutStart, watchWorkoutStop]);
      await harness.fromWatch(<String, Object?>{
        watchTypeKey: watchHeartRateType,
        watchBpmKey: 150,
        watchAtKey: _start.millisecondsSinceEpoch,
      });
      expect(harness.container.read(sensorHubProvider).heartRateBpm, isNull);
    });
  });

  group('a switch the rider never touched', () {
    test('is on when the watch has the app', () async {
      final harness = await _Harness.create(enabled: false, appInstalled: true);
      final settings = harness.container.read(sensorSettingsProvider);

      expect(settings.watch, isTrue);
      expect(settings.watchChosen, isFalse);
      // Nothing is written: the stored preferences stay the rider's choices.
      final prefs = harness.container.read(sharedPreferencesProvider);
      expect(prefs.containsKey('sensors.watch'), isFalse);

      // And it is the whole link, not a label: the ride reaches the wrist.
      await harness.record(_snapshot());
      expect(harness.workouts, <Object?>[watchWorkoutStart]);
      expect(harness.lastContext?[watchStatusKey], watchStatusActive);
    });

    test('stays off when the watch has no app', () async {
      final harness = await _Harness.create(enabled: false);

      expect(harness.container.read(sensorSettingsProvider).watch, isFalse);
      await harness.record(_snapshot());
      expect(harness.workouts, isEmpty);
      expect(harness.watch.contexts, isEmpty);
    });

    test(
      'goes on when the watch calls and turns out to have the app',
      () async {
        // Asked too early at the start, before the session with the watch
        // was up: the answer was no.
        final harness = await _Harness.create(enabled: false);
        harness.watch.appInstalled = true;

        await harness.tap(watchCommandStart);

        expect(harness.container.read(sensorSettingsProvider).watch, isTrue);
        expect(
          harness.watch.sent,
          isNot(contains(containsPair(watchTypeKey, watchSwitchedOffType))),
        );
      },
    );
  });

  group('a switch the rider turned off', () {
    test('stays off though the watch has the app', () async {
      final harness = await _Harness.create(
        enabled: false,
        switchedOffByRider: true,
        appInstalled: true,
      );
      final settings = harness.container.read(sensorSettingsProvider);

      expect(settings.watch, isFalse);
      expect(settings.watchChosen, isTrue);
      await harness.record(_snapshot());
      expect(harness.workouts, isEmpty);
      expect(harness.watch.contexts, isEmpty);
      expect(harness.watch.launches, 0);
    });

    test('is written down when it is turned off after the default put it '
        'on', () async {
      final harness = await _Harness.create(enabled: false, appInstalled: true);

      await harness.container
          .read(sensorSettingsProvider.notifier)
          .setWatch(false);
      await harness.settle();

      final prefs = harness.container.read(sharedPreferencesProvider);
      expect(prefs.getBool('sensors.watch'), isFalse);
      final settings = harness.container.read(sensorSettingsProvider);
      expect(settings.watch, isFalse);
      expect(settings.watchChosen, isTrue);
    });

    test('tells a watch that sends a heart rate, once in a while', () async {
      final harness = await _Harness.create(
        enabled: false,
        switchedOffByRider: true,
        appInstalled: true,
      );
      Future<void> beat() => harness.fromWatch(<String, Object?>{
        watchTypeKey: watchHeartRateType,
        watchBpmKey: 150,
        watchAtKey: harness.clock.now.millisecondsSinceEpoch,
      });
      List<Object?> answers() => <Object?>[
        for (final message in harness.watch.sent)
          if (message[watchTypeKey] == watchSwitchedOffType) message,
      ];

      // A measuring watch sends one a second.
      for (var i = 0; i < 5; i++) {
        await beat();
        harness.clock.advance(const Duration(seconds: 1));
      }
      expect(answers(), hasLength(1));
      expect(harness.container.read(sensorHubProvider).heartRateBpm, isNull);

      harness.clock.advance(watchSwitchedOffGap);
      await beat();
      expect(answers(), hasLength(2));
    });

    test('tells a watch whose Start was tapped, and starts no ride', () async {
      final harness = await _Harness.create(
        enabled: false,
        switchedOffByRider: true,
      );

      await harness.tap(watchCommandStart);

      expect(harness.watch.sent, <Object?>[
        <String, Object?>{watchTypeKey: watchSwitchedOffType},
      ]);
      expect(harness.service.calls, isEmpty);
    });

    test('says nothing to what is neither a command nor a reading', () async {
      final harness = await _Harness.create(
        enabled: false,
        switchedOffByRider: true,
      );

      await harness.fromWatch(<String, Object?>{
        watchTypeKey: watchHeartRateStoppedType,
      });

      expect(harness.watch.sent, isEmpty);
    });

    test('stops saying so once it is on again', () async {
      final harness = await _Harness.create(
        enabled: false,
        switchedOffByRider: true,
      );
      await harness.container
          .read(sensorSettingsProvider.notifier)
          .setWatch(true);
      await harness.settle();

      await harness.fromWatch(<String, Object?>{
        watchTypeKey: watchHeartRateType,
        watchBpmKey: 150,
        watchAtKey: _start.millisecondsSinceEpoch,
      });

      expect(harness.container.read(sensorHubProvider).heartRateBpm, 150);
      expect(
        harness.watch.sent,
        isNot(contains(containsPair(watchTypeKey, watchSwitchedOffType))),
      );
    });
  });

  group('the hint that the watch is off', () {
    test('is raised when a ride starts, once, on a phone whose watch has the '
        'app', () async {
      final harness = await _Harness.create(
        enabled: false,
        switchedOffByRider: true,
        appInstalled: true,
      );
      bool hint() => harness.container.read(watchOffHintProvider);
      expect(hint(), isFalse, reason: 'no ride yet');

      await harness.record(_snapshot());
      expect(hint(), isTrue);

      harness.container.read(watchOffHintProvider.notifier).dismiss();
      await harness.finish();
      await harness.record(_snapshot());
      expect(hint(), isFalse, reason: 'shown once, ever');
      final prefs = harness.container.read(sharedPreferencesProvider);
      expect(prefs.getBool('sensors.watch.offHint'), isTrue);
    });

    test('is not raised without the watch app', () async {
      final harness = await _Harness.create(
        enabled: false,
        switchedOffByRider: true,
      );

      await harness.record(_snapshot());

      expect(harness.container.read(watchOffHintProvider), isFalse);
    });

    test('is not raised while the switch is on', () async {
      final harness = await _Harness.create(appInstalled: true);

      await harness.record(_snapshot());

      expect(harness.container.read(watchOffHintProvider), isFalse);
    });
  });

  group('the buttons on the wrist', () {
    test('start a ride with the notification the record screen uses', () async {
      final harness = await _Harness.create();

      await harness.tap(watchCommandStart);

      expect(harness.service.calls, <String>['start(null)']);
    });

    test('a start from the wrist is announced on the phone, so a tap brings '
        'the app up', () async {
      final harness = await _Harness.create();

      await harness.tap(watchCommandStart);

      expect(harness.watch.notifications, <(String, String)>[
        (
          'Ride started from your watch',
          'Open Velorki once so the phone records your track.',
        ),
      ]);
    });

    test('a start from the wrist is counted, so the app can show the ride, '
        'and a repeat of it is not', () async {
      final harness = await _Harness.create();
      expect(harness.container.read(watchRideStartsProvider), 0);

      await harness.tap(watchCommandStart);
      expect(harness.container.read(watchRideStartsProvider), 1);

      // The watch resends until the phone confirms; the recorder is already
      // running, so nothing happens twice.
      await harness.record(_snapshot());
      await harness.tap(watchCommandStart);
      expect(harness.service.calls, <String>['start(null)']);
      expect(harness.container.read(watchRideStartsProvider), 1);
    });

    test('pause and resume the recorder', () async {
      final harness = await _Harness.create();
      await harness.record(_snapshot());

      await harness.tap(watchCommandPause);
      await harness.record(_snapshot(status: RecordingStatus.paused));
      await harness.tap(watchCommandResume);

      expect(harness.service.calls, <String>['pause', 'resume']);
    });

    test('stop the recording and leave the ride for the save sheet', () async {
      final harness = await _Harness.create();
      await harness.record(_snapshot());

      await harness.tap(watchCommandStop);

      // Nothing is saved from the wrist: the ride is named on a sheet, so the
      // recorder is put down and the screen is asked to finish it.
      expect(harness.service.calls, <String>['pause']);
      expect(harness.service.savedNames, isEmpty);
      expect(harness.container.read(rideFinishRequestProvider), isTrue);
    });

    test('are ignored when they make no sense', () async {
      final harness = await _Harness.create();

      // Nothing is being recorded, so there is nothing to pause or stop.
      await harness.tap(watchCommandPause);
      await harness.tap(watchCommandResume);
      await harness.tap(watchCommandStop);

      expect(harness.service.calls, isEmpty);
      expect(harness.container.read(rideFinishRequestProvider), isFalse);
    });
  });

  group('the workout on the watch', () {
    test('is started with the ride and ended with it', () async {
      final harness = await _Harness.create();

      await harness.record(_snapshot());
      expect(harness.workouts, <Object?>[watchWorkoutStart]);

      await harness.finish();
      expect(harness.workouts, <Object?>[watchWorkoutStart, watchWorkoutStop]);
    });

    test('is launched through HealthKit while the watch app is not running, '
        'and still ended with the ride', () async {
      final harness = await _Harness.create(reachable: false);

      await harness.record(_snapshot());

      expect(harness.workouts, isEmpty, reason: 'no message to a closed app');
      expect(harness.watch.launches, 1);

      await harness.finish();
      expect(harness.workouts, <Object?>[watchWorkoutStop]);
    });

    test(
      'is launched again when the watch falls silent mid-ride, not '
      'while the ride is paused, and not more than every two minutes',
      () async {
        final harness = await _Harness.create(reachable: false);
        await harness.record(_snapshot());
        expect(harness.watch.launches, 1);

        // Readings arrive; the clock moves; nothing to do.
        harness.clock.advance(const Duration(seconds: 30));
        await harness.fromWatch(<String, Object?>{
          watchTypeKey: watchHeartRateType,
          watchBpmKey: 140,
          watchAtKey: harness.clock.now.millisecondsSinceEpoch,
        });
        await harness.record(_snapshot());
        expect(harness.watch.launches, 1);

        // Fifty seconds without a reading, but the ride's own launch was
        // less than two minutes ago: not yet.
        harness.clock.advance(const Duration(seconds: 50));
        await harness.record(_snapshot());
        expect(harness.watch.launches, 1);

        // Two minutes and more since the launch, still silent: again.
        harness.clock.advance(const Duration(seconds: 60));
        await harness.record(_snapshot());
        expect(harness.watch.launches, 2);

        // A minute later, still silent: the last launch was too recent.
        harness.clock.advance(const Duration(seconds: 60));
        await harness.record(_snapshot());
        expect(harness.watch.launches, 2);

        // Paused, the silence is expected, however long.
        harness.clock.advance(const Duration(minutes: 3));
        await harness.record(_snapshot(status: RecordingStatus.paused));
        expect(harness.watch.launches, 2);

        // Riding again, still nothing from the wrist: once more.
        await harness.record(_snapshot());
        expect(harness.watch.launches, 3);
      },
    );

    test(
      'is left alone across a pause while the sensor is not resting',
      () async {
        final harness = await _Harness.create();
        await harness.record(_snapshot());

        await harness.record(_snapshot(status: RecordingStatus.paused));
        await harness.record(_snapshot());

        expect(harness.workouts, <Object?>[watchWorkoutStart]);
        expect(harness.watch.launches, 0);
        expect(harness.lastContext![watchRestKey], isFalse);
      },
    );

    test('with the rest switch on, is asked for again the moment the ride '
        'goes on after a pause', () async {
      final harness = await _Harness.create(rest: true);
      await harness.record(_snapshot());
      expect(harness.workouts, <Object?>[watchWorkoutStart]);
      expect(harness.lastContext![watchRestKey], isTrue);

      // The pause itself is the watch's business: the context says so, and
      // the watch ends its own session.
      await harness.record(_snapshot(status: RecordingStatus.paused));
      expect(harness.workouts, <Object?>[watchWorkoutStart]);

      await harness.record(_snapshot());
      expect(harness.workouts, <Object?>[watchWorkoutStart, watchWorkoutStart]);

      // Nothing more while the ride simply goes on.
      await harness.record(_snapshot(distanceM: 4000));
      expect(harness.workouts, <Object?>[watchWorkoutStart, watchWorkoutStart]);
    });

    test('with the rest switch on, a suspended watch app is launched again '
        'through HealthKit when the ride goes on', () async {
      final harness = await _Harness.create(rest: true, reachable: false);
      await harness.record(_snapshot());
      expect(harness.watch.launches, 1);

      await harness.record(_snapshot(status: RecordingStatus.paused));
      expect(harness.watch.launches, 1);

      // Straight away, not after the watchdog's three quarters of a minute.
      await harness.record(_snapshot());
      expect(harness.watch.launches, 2);
      expect(harness.workouts, isEmpty);

      // And the watchdog still counts from this wake-up.
      harness.clock.advance(const Duration(seconds: 50));
      await harness.record(_snapshot());
      expect(harness.watch.launches, 2);
      harness.clock.advance(const Duration(seconds: 80));
      await harness.record(_snapshot());
      expect(harness.watch.launches, 3);
    });

    test('is launched once for one ride', () async {
      final harness = await _Harness.create(reachable: false);

      await harness.record(_snapshot());
      await harness.record(_snapshot());

      expect(harness.watch.launches, 1);
    });

    test('a launch watchOS refuses leaves nothing owed at the end', () async {
      final harness = await _Harness.create(reachable: false);
      harness.watch.launchSucceeds = false;

      await harness.record(_snapshot());
      await harness.finish();

      expect(harness.workouts, isEmpty);
    });

    test('is not stopped twice when the rider stopped it first', () async {
      final harness = await _Harness.create();
      await harness.record(_snapshot());

      await harness.fromWatch(<String, Object?>{
        watchTypeKey: watchHeartRateStoppedType,
      });
      await harness.finish();

      expect(harness.workouts, <Object?>[watchWorkoutStart]);
    });
  });

  group('what the watch shows', () {
    test('is the ride, formatted as the lock screen has it', () async {
      final harness = await _Harness.create(
        progress: const NavigationProgress(next: _left, distanceToNextM: 150),
      );

      await harness.record(_snapshot());

      expect(harness.lastContext, <String, Object?>{
        watchStatusKey: watchStatusActive,
        watchDistanceKey: '3.2 km',
        watchElapsedKey: '00:42',
        watchSpeedKey: '18.0 km/h',
        watchTurnIconKey: 'arrow.turn.up.left',
        watchTurnLabelKey: 'Turn left',
        watchTurnDistanceKey: '150 m',
        watchOffRouteKey: false,
        watchCueKey: 0,
        watchAccentKey: '#C8F542',
        watchRestKey: false,
      });
    });

    test('carries the accent the rider picked, so the wrist matches', () async {
      final harness = await _Harness.create();
      await harness.record(_snapshot());
      await harness.container
          .read(appearanceSettingProvider.notifier)
          .setAccent(AccentPreset.ember);
      await harness.settle();
      expect(harness.lastContext?[watchAccentKey], '#FF7A45');
    });

    test('goes out the moment the ride is paused', () async {
      final harness = await _Harness.create();
      await harness.record(_snapshot());
      final before = harness.watch.contexts.length;

      // No second has passed, but the status is what the rider is looking at.
      await harness.record(_snapshot(status: RecordingStatus.paused));

      expect(harness.watch.contexts, hasLength(before + 1));
      expect(harness.lastContext?[watchStatusKey], watchStatusPaused);
    });

    test('waits out the throttle for the figures', () async {
      final harness = await _Harness.create();
      await harness.record(_snapshot());
      final before = harness.watch.contexts.length;

      harness.clock.advance(const Duration(seconds: 1));
      await harness.record(_snapshot(distanceM: 3300));
      expect(harness.watch.contexts, hasLength(before));

      harness.clock.advance(watchContextThrottle);
      await harness.record(_snapshot(distanceM: 3400));
      expect(harness.watch.contexts, hasLength(before + 1));
      expect(harness.lastContext?[watchDistanceKey], '3.4 km');
    });

    test('carries a cue straight to the wrist', () async {
      final harness = await _Harness.create(
        progress: const NavigationProgress(
          next: _left,
          distanceToNextM: 150,
          offRoute: true,
        ),
      );
      await harness.record(_snapshot());
      final before = harness.watch.contexts.length;

      final cue = _start.add(const Duration(minutes: 2));
      harness.container.read(navigationCueProvider.notifier).fire(cue);
      await harness.settle();

      expect(harness.watch.contexts, hasLength(before + 1));
      expect(harness.lastContext?[watchCueKey], cue.millisecondsSinceEpoch);
      // Which haptic it is worth is the watch's decision, from this.
      expect(harness.lastContext?[watchOffRouteKey], isTrue);
    });

    test('says a ride is over once it is', () async {
      final harness = await _Harness.create();
      await harness.record(_snapshot());

      await harness.finish();

      expect(harness.lastContext?[watchStatusKey], watchStatusIdle);
      expect(harness.lastContext?[watchDistanceKey], '');
    });
  });

  // test/fixtures/watch/messages.json is the one description of the protocol
  // both watch apps are held to: the Wear OS app's JVM tests decode and
  // encode the same file, so a change here that the watch does not follow
  // fails over there, and the other way round.
  group('the shared fixture', () {
    final fixture = jsonDecode(
      File('test/fixtures/watch/messages.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final fromWatch = fixture['watchToPhone']! as Map<String, Object?>;
    final toWatch = fixture['phoneToWatch']! as Map<String, Object?>;
    Map<String, Object?> message(Map<String, Object?> from, String name) =>
        from[name]! as Map<String, Object?>;

    test('is the context a watch with no ride is given', () async {
      final harness = await _Harness.create();
      expect(harness.lastContext, message(toWatch, 'contextIdle'));
    });

    test('is the context of a ride with a turn ahead', () async {
      final harness = await _Harness.create(
        progress: const NavigationProgress(next: _left, distanceToNextM: 150),
      );
      await harness.record(_snapshot());
      expect(harness.lastContext, message(toWatch, 'contextActive'));
    });

    test('is the context of a paused ride with the sensor resting', () async {
      final harness = await _Harness.create(
        rest: true,
        progress: const NavigationProgress(next: _left, distanceToNextM: 150),
      );
      await harness.record(_snapshot(status: RecordingStatus.paused));
      expect(harness.lastContext, message(toWatch, 'contextPaused'));
    });

    test(
      'is the context of a rider off the route, with a cue to feel',
      () async {
        final harness = await _Harness.create(
          progress: const NavigationProgress(
            next: _left,
            distanceToNextM: 150,
            offRoute: true,
          ),
        );
        await harness.record(_snapshot());
        harness.container
            .read(navigationCueProvider.notifier)
            .fire(_start.add(const Duration(minutes: 2)));
        await harness.settle();
        expect(harness.lastContext, message(toWatch, 'contextOffRoute'));
      },
    );

    test('is what the phone asks of the workout', () async {
      final harness = await _Harness.create();
      await harness.record(_snapshot());
      await harness.finish();
      expect(harness.watch.sent, <Map<String, Object?>>[
        message(toWatch, 'workoutStart'),
        message(toWatch, 'workoutStop'),
      ]);
    });

    test('is what the phone answers a watch while its switch is off', () async {
      final harness = await _Harness.create(
        enabled: false,
        switchedOffByRider: true,
      );
      await harness.tap(watchCommandStart);
      expect(harness.watch.sent, <Map<String, Object?>>[
        message(toWatch, 'switchedOff'),
      ]);
    });

    test('is a heart rate the hub takes', () async {
      final harness = await _Harness.create();
      final reading = message(fromWatch, 'heartRate');
      await harness.fromWatch(reading);
      final snapshot = harness.container.read(sensorHubProvider);
      expect(snapshot.heartRateBpm, reading[watchBpmKey]);
      expect(snapshot.heartRateAt?.millisecondsSinceEpoch, reading[watchAtKey]);
    });

    test(
      'is every button on the wrist, each one driving the recorder',
      () async {
        final harness = await _Harness.create();
        final commands = (fromWatch['commands']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(commands.map((command) => command[watchCommandKey]), <String>[
          watchCommandStart,
          watchCommandPause,
          watchCommandResume,
          watchCommandStop,
        ]);

        await harness.fromWatch(commands[0]);
        await harness.record(_snapshot());
        await harness.fromWatch(commands[1]);
        await harness.record(_snapshot(status: RecordingStatus.paused));
        await harness.fromWatch(commands[2]);
        await harness.record(_snapshot());
        await harness.fromWatch(commands[3]);

        expect(harness.service.calls, <String>[
          'start(null)',
          'pause',
          'resume',
          'pause',
        ]);
        expect(harness.container.read(rideFinishRequestProvider), isTrue);
      },
    );

    test('is the rider stopping the heart rate on the wrist', () async {
      final harness = await _Harness.create();
      await harness.record(_snapshot());
      await harness.fromWatch(message(fromWatch, 'heartRateStopped'));
      // The phone owes the watch no stop for a workout it already ended.
      await harness.finish();
      expect(harness.workouts, <Object?>[watchWorkoutStart]);
    });

    test('names every turn icon the phone can send', () {
      expect(
        fixture['turnIcons'],
        unorderedEquals(<String>{
          for (final kind in TurnKind.values) turnSymbol(kind),
          offRouteSymbol,
        }),
      );
    });
  });
}
