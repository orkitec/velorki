import 'package:flutter/foundation.dart' show visibleForTesting;

import 'dart:async';

import 'package:logging/logging.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../domain/sensor_reading.dart';
import '../domain/sensor_snapshot.dart';
import '../domain/sensor_source.dart';

part 'sensor_hub.g.dart';

final Logger _log = Logger('velorki.sensors');

/// The clock sensor freshness is judged against.
///
/// A provider so tests can wind time forward without waiting out real seconds,
/// the same reason the watch bridge has one.
@Riverpod(keepAlive: true)
DateTime Function() sensorClock(Ref ref) => DateTime.now;

/// Every paired sensor, resolved into one reading per kind.
///
/// Sources register themselves here and the hub decides which of them a rider
/// actually sees: for each kind the reading of the highest-priority source that
/// has reported inside [sensorStaleness] wins, so a watch takes over from a
/// health store and hands back to it when it is put away. The recorder talks
/// to nothing else.
///
/// Two sources of the same priority do not take turns. The one a kind is
/// taken from keeps it for as long as it reports, and the other is the
/// fallback for when it falls silent: two sensors on one crank report a few
/// hundred milliseconds apart, and the cadence would otherwise hop between
/// their two numbers on every packet. Cadence has one preference inside a
/// priority: a
/// source that also measures power, since the watts beside it come off the
/// same crank.
///
/// The resolution is redone at the moment of each incoming reading, against
/// that reading's own timestamp rather than a wall clock: a source that has
/// fallen silent cannot announce it, but the source that takes over from it
/// arrives with the very timestamp the decision has to be made at.
@Riverpod(keepAlive: true)
class SensorHub extends _$SensorHub {
  final Map<String, SensorSource> _sources = <String, SensorSource>{};
  final Map<String, StreamSubscription<SensorReading>> _subscriptions =
      <String, StreamSubscription<SensorReading>>{};

  /// The latest reading of every kind, per source.
  final Map<String, Map<SensorKind, SensorReading>> _latest =
      <String, Map<SensorKind, SensorReading>>{};

  /// The source each kind is taken from at the moment, which is what keeps
  /// it there while an equal reports beside it.
  final Map<SensorKind, String> _holders = <SensorKind, String>{};

  @override
  SensorSnapshot build() {
    ref.onDispose(() {
      for (final subscription in _subscriptions.values) {
        unawaited(subscription.cancel());
      }
      _subscriptions.clear();
      _sources.clear();
      _latest.clear();
      _holders.clear();
    });
    return SensorSnapshot.empty;
  }

  /// The registered sources, in no particular order.
  @visibleForTesting
  Iterable<SensorSource> get sources => _sources.values;

  /// Adds [source] and subscribes to its readings.
  ///
  /// A source registered under an id that is already taken replaces the one
  /// that was there, which is what re-pairing the same device does.
  void register(SensorSource source) {
    unregister(source.id);
    _sources[source.id] = source;
    _subscriptions[source.id] = source.readings.listen(
      _onReading,
      // One misbehaving sensor must not take the others down with it, and it
      // certainly must not take the recording down.
      onError: (Object error, StackTrace stackTrace) =>
          _log.warning('sensor ${source.id} failed', error, stackTrace),
    );
  }

  /// Removes the source with [id] and forgets what it reported.
  void unregister(String id) {
    final subscription = _subscriptions.remove(id);
    if (subscription != null) unawaited(subscription.cancel());
    final known = _sources.remove(id) != null;
    final had = _latest.remove(id) != null;
    if (known || had) _publish(_now());
  }

  /// Recomputes the snapshot as it stands at [now] and publishes it.
  ///
  /// The screens do not need this — every reading publishes on its own — but a
  /// caller that wants the staleness applied without waiting for the next
  /// reading does.
  void refresh([DateTime? now]) => _publish(now ?? _now());

  void _onReading(SensorReading reading) {
    if (!_sources.containsKey(reading.sourceId)) return;
    (_latest[reading.sourceId] ??=
            <SensorKind, SensorReading>{})[reading.kind] =
        reading;
    _publish(reading.at);
  }

  /// The instant the resolution is made against when no reading supplies one.
  DateTime _now() => ref.read(sensorClockProvider)();

  /// How much the source with [id] is trusted for [kind]: its priority, and
  /// inside a priority a power meter ahead of the rest for cadence.
  int _rank(SensorKind kind, String id) {
    final source = _sources[id];
    if (source == null) return 0;
    final besidePower =
        kind == SensorKind.cadence && source.kinds.contains(SensorKind.power);
    return source.priority * 2 + (besidePower ? 1 : 0);
  }

  /// The reading of [kind] the rider sees, out of the fresh [candidates], one
  /// per source: the best ranked, and among equals the one the kind is
  /// already taken from, else the newest.
  SensorReading _pick(SensorKind kind, List<SensorReading> candidates) {
    var best = -1;
    for (final reading in candidates) {
      final rank = _rank(kind, reading.sourceId);
      if (rank > best) best = rank;
    }
    final holder = _holders[kind];
    SensorReading? newest;
    for (final reading in candidates) {
      if (_rank(kind, reading.sourceId) != best) continue;
      if (reading.sourceId == holder) return reading;
      if (newest == null || reading.at.isAfter(newest.at)) newest = reading;
    }
    return newest!;
  }

  void _publish(DateTime now) {
    final fresh = <SensorKind, List<SensorReading>>{};
    final live = <String>{};
    for (final entry in _latest.entries) {
      for (final reading in entry.value.values) {
        if (now.difference(reading.at).abs() > sensorStaleness) continue;
        live.add(entry.key);
        (fresh[reading.kind] ??= <SensorReading>[]).add(reading);
      }
    }
    final winners = <SensorKind, SensorReading>{
      for (final entry in fresh.entries)
        entry.key: _pick(entry.key, entry.value),
    };
    // A kind nobody reports any more has no holder either, so whoever reports
    // it next is picked afresh.
    _holders
      ..clear()
      ..addAll(<SensorKind, String>{
        for (final entry in winners.entries) entry.key: entry.value.sourceId,
      });

    final heartRate = winners[SensorKind.heartRate];
    final cadence = winners[SensorKind.cadence];
    final speed = winners[SensorKind.speed];
    final power = winners[SensorKind.power];
    state = SensorSnapshot(
      heartRateBpm: heartRate?.rounded,
      cadenceRpm: cadence?.rounded,
      speedMps: speed?.value,
      powerW: power?.rounded,
      heartRateAt: heartRate?.at,
      cadenceAt: cadence?.at,
      speedAt: speed?.at,
      powerAt: power?.at,
      liveSourceIds: Set<String>.unmodifiable(live),
    );
  }
}
