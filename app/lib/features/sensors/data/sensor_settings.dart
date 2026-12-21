import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/app_config.dart';
import '../domain/ble_profiles.dart';

const String _prefsHealth = 'sensors.health';
const String _prefsHealthWrite = 'sensors.health.write';
const String _prefsWatch = 'sensors.watch';
const String _prefsWatchRest = 'sensors.watch.rest';

/// Whether Velorki talks to the platform's health store at all, whether
/// finished rides are saved there as workouts, whether the rider's watch is
/// part of the ride, and what a wheel sensor is measuring.
class SensorSettings {
  /// Creates the settings. Health is off until the rider switches it on,
  /// and once it is on, rides are saved unless they say otherwise. The watch
  /// is off too, except for a rider who has put Velorki's app on it and
  /// never touched the switch (see [SensorSettingsController.adoptWatchApp]).
  const SensorSettings({
    this.health = false,
    this.healthWrite = true,
    this.watch = false,
    this.watchChosen = false,
    this.watchRest = false,
    this.wheelCircumferenceMm = defaultWheelCircumferenceMm,
  });

  /// Nothing is switched on: no permission has been asked for, nothing reads
  /// or writes the health store, and no watch is spoken to.
  static const SensorSettings off = SensorSettings();

  /// Whether heart rate is read from Apple Health or Health Connect.
  final bool health;

  /// Whether a finished ride is written back as a cycling workout. Only has
  /// an effect while [health] is on.
  final bool healthWrite;

  /// Whether the paired Apple Watch measures and steers the ride.
  final bool watch;

  /// Whether the rider has moved the watch switch, either way. Until then
  /// [watch] follows the wrist: on when Velorki's app is on the watch.
  final bool watchChosen;

  /// Whether the watch ends its workout at every pause and is woken again
  /// when the ride goes on, so the sensor rests at every stop. Off, the
  /// workout pauses with the ride and the sensor keeps its cadence. Only
  /// has an effect while [watch] is on.
  final bool watchRest;

  /// How far the bike rolls in one wheel turn, in millimetres. A wheel sensor
  /// counts revolutions and nothing else, so this is the whole difference
  /// between its count and a speed.
  final int wheelCircumferenceMm;

  /// [wheelCircumferenceMm] in metres, which is the unit a speed is derived
  /// in.
  double get wheelCircumferenceM => wheelCircumferenceMm / 1000;

  /// A copy with the named fields replaced.
  SensorSettings copyWith({
    bool? health,
    bool? healthWrite,
    bool? watch,
    bool? watchChosen,
    bool? watchRest,
    int? wheelCircumferenceMm,
  }) => SensorSettings(
    health: health ?? this.health,
    healthWrite: healthWrite ?? this.healthWrite,
    watch: watch ?? this.watch,
    watchChosen: watchChosen ?? this.watchChosen,
    watchRest: watchRest ?? this.watchRest,
    wheelCircumferenceMm: wheelCircumferenceMm ?? this.wheelCircumferenceMm,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SensorSettings &&
          other.health == health &&
          other.healthWrite == healthWrite &&
          other.watch == watch &&
          other.watchChosen == watchChosen &&
          other.watchRest == watchRest &&
          other.wheelCircumferenceMm == wheelCircumferenceMm;

  @override
  int get hashCode => Object.hash(
    health,
    healthWrite,
    watch,
    watchChosen,
    watchRest,
    wheelCircumferenceMm,
  );

  @override
  String toString() =>
      'SensorSettings(health: $health, healthWrite: $healthWrite, '
      'watch: $watch, watchRest: $watchRest, '
      'wheel: $wheelCircumferenceMm mm)';
}

/// The sensor settings, kept in shared_preferences.
///
/// A key is removed rather than written when a setting goes back to its
/// default, so the stored preferences only ever hold the choices the rider
/// actually made — and an app that has never been to this section holds
/// nothing at all, which is what "everything optional" means here.
///
/// The watch switch is the one with three states, because its default
/// depends on the wrist: on for a rider whose watch has Velorki's app, off
/// for everyone else. So both of its positions are written, and no key means
/// the rider has not chosen.
class SensorSettingsController extends Notifier<SensorSettings> {
  /// Whether the watch is known to have Velorki's app on it, which is what
  /// the switch stands at until the rider moves it.
  bool _watchAppInstalled = false;

  @override
  SensorSettings build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    return SensorSettings(
      health: prefs.getBool(_prefsHealth) ?? false,
      healthWrite: prefs.getBool(_prefsHealthWrite) ?? true,
      watch: prefs.getBool(_prefsWatch) ?? _watchAppInstalled,
      watchChosen: prefs.containsKey(_prefsWatch),
      watchRest: prefs.getBool(_prefsWatchRest) ?? false,
      wheelCircumferenceMm:
          prefs.getInt(prefsWheelCircumferenceMm) ??
          defaultWheelCircumferenceMm,
    );
  }

  /// Switches the health store on or off.
  ///
  /// Switching it on is the rider's consent to the OS prompt, and nothing
  /// else asks for one: the caller has already been told by the store whether
  /// access was granted.
  Future<void> setHealth(bool value) async {
    await _write(_prefsHealth, value, defaultValue: false);
    state = state.copyWith(health: value);
  }

  /// Switches saving finished rides as workouts on or off.
  Future<void> setHealthWrite(bool value) async {
    await _write(_prefsHealthWrite, value, defaultValue: true);
    state = state.copyWith(healthWrite: value);
  }

  /// Switches the watch on or off.
  ///
  /// Switching it on is what registers the watch with the hub and lets the
  /// two apps talk; until then nothing reaches the wrist, and the watch app
  /// asks the OS on the watch for nothing. Written either way: off is a
  /// choice too, and it has to outlast [adoptWatchApp].
  Future<void> setWatch(bool value) async {
    await ref.read(sharedPreferencesProvider).setBool(_prefsWatch, value);
    state = state.copyWith(watch: value, watchChosen: true);
  }

  /// The watch has Velorki's app on it: the switch is on from here, unless
  /// the rider has chosen.
  ///
  /// Putting the app on the watch is the rider's yes. A watch app that
  /// measures a pulse the phone then ignores, because of a switch nobody
  /// mentioned, is a ride without a heart rate. Nothing is written: the
  /// stored preferences stay the rider's own choices, and a watch app taken
  /// off again is a switch that is off again at the next start. No prompt
  /// follows from this, on the phone or the watch.
  void adoptWatchApp() {
    _watchAppInstalled = true;
    if (!state.watchChosen && !state.watch) {
      state = state.copyWith(watch: true);
    }
  }

  /// Switches resting the watch's sensor at every pause on or off.
  Future<void> setWatchRest(bool value) async {
    await _write(_prefsWatchRest, value, defaultValue: false);
    state = state.copyWith(watchRest: value);
  }

  /// Sets the wheel a speed sensor is on, in millimetres.
  ///
  /// Clamped to something a bicycle could actually have, because the number is
  /// typed by hand and a stray digit would turn a ride into a flight.
  Future<void> setWheelCircumferenceMm(int value) async {
    final wheel = value.clamp(minWheelCircumferenceMm, maxWheelCircumferenceMm);
    final prefs = ref.read(sharedPreferencesProvider);
    if (wheel == defaultWheelCircumferenceMm) {
      await prefs.remove(prefsWheelCircumferenceMm);
    } else {
      await prefs.setInt(prefsWheelCircumferenceMm, wheel);
    }
    state = state.copyWith(wheelCircumferenceMm: wheel);
  }

  Future<void> _write(
    String key,
    bool value, {
    required bool defaultValue,
  }) async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (value == defaultValue) {
      await prefs.remove(key);
    } else {
      await prefs.setBool(key, value);
    }
  }
}

/// The sensor settings.
final sensorSettingsProvider =
    NotifierProvider<SensorSettingsController, SensorSettings>(
      SensorSettingsController.new,
    );
