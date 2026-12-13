import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/router.dart';
import '../../../core/units/units.dart' as core_units;
import '../../../core/plus/plus_gate.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../integrations/common/data/relay_client_provider.dart';
import '../../navigation/application/navigation_controller.dart';
import '../../planner/application/planner_controller.dart';
import '../../planner/presentation/route_format.dart' as format;
import '../../search/domain/search_group.dart';
import '../../search/presentation/search_field.dart'
    show poiKindIcon, gazetteerPoiKindLabel;
import '../../search/presentation/search_settings_screen.dart'
    show searchGroupLabel;
import '../../settings/data/units.dart';
import '../../shared/application/covering_sheets.dart';
import '../../shared/presentation/stat_tile.dart';
import '../../subscription/application/plus_access.dart';
import '../application/weather_map_binding.dart';
import '../data/cycle_map_layers.dart';
import '../data/map_preferences.dart';
import '../data/weather_map_preferences.dart';
import '../../shared/presentation/docking_sheet.dart';
import '../domain/cycle_map.dart';
import '../domain/stops_along_route.dart';
import '../domain/weather_map.dart';
import 'map_chrome.dart';
import 'rain_radar_dialog.dart';
import 'weather_time_row.dart'
    show weatherClockTime, weatherRainAt, weatherRainLabel;

/// The groups whose kinds the sheet offers as stops, in this order, each
/// with the kinds of it that are stops, or `null` when all of them are: a
/// pharmacy is a stop, a university is not.
const Map<SearchGroup, Set<String>?> stopGroups = <SearchGroup, Set<String>?>{
  SearchGroup.cyclingStops: null,
  SearchGroup.overnight: null,
  SearchGroup.nature: <String>{'picnic_site', 'viewpoint', 'beach'},
  SearchGroup.transport: null,
  SearchGroup.services: <String>{'pharmacy', 'hospital'},
  SearchGroup.landmarks: null,
};

/// The kinds of [group] the sheet offers: every kind of the group that
/// [stopGroups] names (all of them when it names none) and this build has a
/// label for, but a named building, which is no stop.
List<String> stopKindsOf(AppLocalizations l10n, SearchGroup group) {
  if (!stopGroups.containsKey(group)) return const <String>[];
  final only = stopGroups[group];
  return <String>[
    for (final entry in searchGroupOfPoiKind.entries)
      if (entry.value == group &&
          entry.key != 'building' &&
          (only == null || only.contains(entry.key)) &&
          gazetteerPoiKindLabel(l10n, entry.key) != null)
        entry.key,
  ];
}

/// Switches the rain radar [on] or off. Each time a rider the store says
/// has no Velorki Plus switches it on, in a build with the relay, a dialog
/// says what Plus adds ([showRainRadarDialog]): the radar comes on only
/// once they choose the free one; "See Plus" opens the Plus page and leaves
/// it off. Plus riders, riders the store has not answered for, and builds
/// without the relay are asked nothing.
Future<void> switchRainRadar(
  BuildContext context,
  WidgetRef ref, {
  required bool on,
}) async {
  final prefs = ref.read(weatherMapPreferencesProvider.notifier);
  if (on &&
      ref.read(relayClientProvider) != null &&
      ref.read(plusAccessProvider(PlusFeature.weather)) == PlusAccess.missing) {
    final answer = await showRainRadarDialog(context);
    switch (answer) {
      case RainRadarAnswer.useFree:
        break;
      case RainRadarAnswer.seePlus:
        if (context.mounted) unawaited(context.push(paywallRoute));
        return;
      case null:
        return;
    }
  }
  await prefs.setRadar(on);
}

/// Opens the map's Layers sheet: the cycle map, and where [offer] says so,
/// the stops.
Future<void> showLayersSheet(
  BuildContext context, {
  MapStopsOffer offer = MapStopsOffer.none,
}) => coverTabSheet(
  context,
  () => showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => ScrolledUnderLine(child: LayersSheet(offer: offer)),
  ),
);

/// What the map shows over its base: the cycle map overlay, and on the
/// shared map the stops, which kinds of them, along the route or in the
/// area where there is a route to be along (a planned one on Plan, a
/// followed one on a ride), and on a ride whether the next of them are
/// listed over the map.
class LayersSheet extends ConsumerWidget {
  /// Creates the sheet.
  const LayersSheet({this.offer = MapStopsOffer.none, super.key});

  /// What the sheet offers about stops.
  final MapStopsOffer offer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cyclosm = ref.watch(cyclosmOverlayProvider);
    final cycleMap = ref.watch(cycleMapPreferencesProvider);
    final cycleMapPrefs = ref.read(cycleMapPreferencesProvider.notifier);
    final weather = ref.watch(weatherMapPreferencesProvider);
    final weatherPrefs = ref.read(weatherMapPreferencesProvider.notifier);
    final weatherSources = ref.watch(weatherMapSourcesProvider);
    final opacity = ref.watch(weatherMapOpacityProvider);
    final opacityPrefs = ref.read(weatherMapOpacityProvider.notifier);
    final stops = ref.watch(mapStopsPreferencesProvider);
    final preferences = ref.read(mapStopsPreferencesProvider.notifier);
    final units = ref.watch(unitSystemProvider);
    // A route to be along: the plan on Plan, the route followed on a ride.
    final hasRoute = switch (offer) {
      MapStopsOffer.none => false,
      MapStopsOffer.plan => ref.watch(
        plannerControllerProvider.select((s) => s.result != null),
      ),
      MapStopsOffer.ride => ref.watch(activeGuidedRouteProvider) != null,
    };
    return SingleChildScrollView(
      padding: EdgeInsets.only(
        bottom: 16 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(l10n.mapLayers, style: theme.textTheme.titleMedium),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.directions_bike),
            title: Text(l10n.mapLayersCycleMap),
            subtitle: Text(l10n.mapLayersCycleMapSubtitle),
            value: cycleMap.shown,
            onChanged: (value) => unawaited(cycleMapPrefs.setShown(value)),
          ),
          // What the cycle map draws folds away with it, as the stops'
          // kinds do; each chip shows its line, so the chips are the legend.
          AnimatedSize(
            duration: const Duration(milliseconds: 350),
            reverseDuration: const Duration(milliseconds: 250),
            curve: Curves.easeInOutCubic,
            alignment: Alignment.topCenter,
            child: !cycleMap.shown
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final part in CycleMapPart.values)
                          FilterChip(
                            avatar: CycleMapPartSample(part: part),
                            label: Text(cycleMapPartLabel(l10n, part)),
                            showCheckmark: false,
                            selected: cycleMap.parts.contains(part),
                            onSelected: (value) => unawaited(
                              cycleMapPrefs.setPart(part, shown: value),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.public),
            title: Text(l10n.mapLayersOnlineCycleMap),
            subtitle: Text(l10n.mapLayersOnlineCycleMapSubtitle),
            value: cyclosm,
            onChanged: (value) =>
                unawaited(ref.read(cyclosmOverlayProvider.notifier).set(value)),
          ),
          // The weather, straight from the public services that make it;
          // a switch whose services a build or the mirror turned off goes.
          if (weatherKindAvailable(weatherSources, WeatherKind.radar))
            SwitchListTile(
              secondary: const Icon(Icons.water_drop_outlined),
              title: Text(l10n.mapLayersRainRadar),
              subtitle: _RainSubtitle(on: weather.radar),
              value: weather.radar,
              onChanged: (value) =>
                  unawaited(switchRainRadar(context, ref, on: value)),
            ),
          if (weatherKindAvailable(weatherSources, WeatherKind.radar))
            _OpacitySlider(
              key: radarOpacityKey,
              shown: weather.radar,
              value: opacity.radar,
              onChanged: (value, {required save}) =>
                  unawaited(opacityPrefs.setRadar(value, save: save)),
            ),
          if (weatherKindAvailable(weatherSources, WeatherKind.clouds))
            SwitchListTile(
              secondary: const Icon(Icons.cloud_outlined),
              title: Text(l10n.mapLayersClouds),
              subtitle: _CloudsSubtitle(on: weather.clouds),
              value: weather.clouds,
              onChanged: (value) => unawaited(weatherPrefs.setClouds(value)),
            ),
          if (weatherKindAvailable(weatherSources, WeatherKind.clouds))
            _OpacitySlider(
              key: cloudsOpacityKey,
              shown: weather.clouds,
              value: opacity.clouds,
              onChanged: (value, {required save}) =>
                  unawaited(opacityPrefs.setClouds(value, save: save)),
            ),
          if (weatherKindAvailable(weatherSources, WeatherKind.wind))
            SwitchListTile(
              secondary: const Icon(Icons.air),
              title: Text(l10n.mapLayersWind),
              subtitle: Text(l10n.mapLayersWindSubtitle),
              value: weather.wind,
              onChanged: (value) => unawaited(weatherPrefs.setWind(value)),
            ),
          if (offer != MapStopsOffer.none) ...[
            SwitchListTile(
              secondary: const Icon(Icons.local_cafe_outlined),
              title: Text(l10n.mapLayersStops),
              subtitle: Text(l10n.mapLayersStopsSubtitle),
              value: stops.shown,
              onChanged: (value) => unawaited(preferences.setShown(value)),
            ),
            // The choices that only mean something with stops on fold away
            // with the switch, as dependent settings do; what was picked is
            // kept for the next time.
            AnimatedSize(
              // Unfolding a screenful of choices wants a moment; folding
              // them away may be quicker.
              duration: const Duration(milliseconds: 350),
              reverseDuration: const Duration(milliseconds: 250),
              curve: Curves.easeInOutCubic,
              alignment: Alignment.topCenter,
              child: !stops.shown
                  ? const SizedBox(width: double.infinity)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Always there with stops on, so the setting has
                        // one place: without a route to be along, "Along
                        // the route" says it waits for one, and the map
                        // shows the stops on screen meanwhile.
                        RadioGroup<bool>(
                          groupValue: stops.alongRoute,
                          onChanged: (value) {
                            if (value != null) {
                              unawaited(preferences.setAlongRoute(value));
                            }
                          },
                          child: Column(
                            children: [
                              RadioListTile<bool>(
                                value: true,
                                title: Text(l10n.mapLayersAlongRoute),
                                subtitle: Text(
                                  (offer == MapStopsOffer.plan
                                          ? l10n.mapLayersAlongRoutePlanHint(
                                              format.formatDistance(
                                                l10n,
                                                units,
                                                stopsCorridorM,
                                              ),
                                            )
                                          : l10n.mapLayersAlongRouteRideHint(
                                              format.formatDistance(
                                                l10n,
                                                units,
                                                stopsCorridorM,
                                              ),
                                              stopsReachLabel(l10n, units),
                                            )) +
                                      (hasRoute
                                          ? ''
                                          : '\n${l10n.mapLayersAlongRouteNoRoute}'),
                                ),
                              ),
                              RadioListTile<bool>(
                                value: false,
                                title: Text(l10n.mapLayersInArea),
                                subtitle: Text(l10n.mapLayersInAreaHint),
                              ),
                            ],
                          ),
                        ),
                        // The line of next stops is the ride screen's own.
                        if (offer == MapStopsOffer.ride)
                          SwitchListTile(
                            title: Text(l10n.mapLayersStopsLine),
                            subtitle: Text(l10n.mapLayersStopsLineHint),
                            value: stops.aheadLine,
                            onChanged: (value) =>
                                unawaited(preferences.setAheadLine(value)),
                          ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final group in stopGroups.keys)
                              if (stopKindsOf(l10n, group) case final kinds
                                  when kinds.isNotEmpty) ...[
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    16,
                                    20,
                                    8,
                                  ),
                                  child: SectionCaption(
                                    searchGroupLabel(l10n, group),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                  ),
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      for (final kind in kinds)
                                        FilterChip(
                                          // A selected chip is the accent colour:
                                          // its icon goes with the label on it, not
                                          // with Material's default for the state.
                                          avatar: Icon(
                                            poiKindIcon(kind),
                                            size: 18,
                                            color: stops.kinds.contains(kind)
                                                ? Theme.of(context)
                                                      .colorScheme
                                                      .onPrimary
                                                : null,
                                          ),
                                          label: Text(
                                            gazetteerPoiKindLabel(l10n, kind)!,
                                          ),
                                          showCheckmark: false,
                                          selected: stops.kinds.contains(kind),
                                          onSelected: (value) => unawaited(
                                            preferences.setKind(
                                              kind,
                                              shown: value,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                          ],
                        ),
                      ],
                    ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The Clouds switch's subtitle: where the layer exists, and while it is on
/// the moment of the cloud image in view, where the service names one.
/// The rain's subtitle and, while it is on, the moment it shows: the only
/// place the Library tab, which has no time control, says it.
class _RainSubtitle extends ConsumerWidget {
  const _RainSubtitle({required this.on});

  final bool on;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    if (!on) return Text(l10n.mapLayersRainRadarSubtitle);
    final offset = ref.watch(weatherRadarOffsetProvider);
    final rain = weatherRainAt(
      ref.watch(weatherMapSourcesProvider),
      ref.watch(sharedWeatherMapStatusProvider),
      offset,
    );
    if (rain == null) return Text(l10n.mapLayersRainRadarSubtitle);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(l10n.mapLayersRainRadarSubtitle),
        Text(weatherRainLabel(context, offset, rain), key: rainImageTimeKey),
      ],
    );
  }
}

class _CloudsSubtitle extends ConsumerWidget {
  const _CloudsSubtitle({required this.on});

  final bool on;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final frame = on
        ? ref.watch(sharedWeatherMapStatusProvider).cloudsFrame
        : null;
    if (frame == null) return Text(l10n.mapLayersCloudsSubtitle);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(l10n.mapLayersCloudsSubtitle),
        Text(
          l10n.mapWeatherCloudsAt(weatherClockTime(context, frame)),
          key: cloudsImageTimeKey,
        ),
      ],
    );
  }
}

/// How opaque a weather layer is drawn, under its switch while that is on:
/// from [weatherOpacityMin] to all of its opacity in steps of 5 %, live
/// while dragged and remembered when let go.
class _OpacitySlider extends StatelessWidget {
  const _OpacitySlider({
    required this.shown,
    required this.value,
    required this.onChanged,
    super.key,
  });

  final bool shown;
  final double value;
  final void Function(double value, {required bool save}) onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    String percent(double v) => l10n.mapLayersOpacityValue((v * 100).round());
    return AnimatedSize(
      duration: const Duration(milliseconds: 350),
      reverseDuration: const Duration(milliseconds: 250),
      curve: Curves.easeInOutCubic,
      alignment: Alignment.topCenter,
      child: !shown
          ? const SizedBox(width: double.infinity)
          : Padding(
              // Under the switch's title, past its icon.
              padding: const EdgeInsets.fromLTRB(56, 0, 16, 4),
              child: Row(
                children: [
                  ExcludeSemantics(
                    child: Text(
                      l10n.mapLayersOpacity,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Semantics(
                      label: l10n.mapLayersOpacity,
                      child: Slider(
                        value: value,
                        min: weatherOpacityMin,
                        divisions: ((1 - weatherOpacityMin) / 0.05).round(),
                        semanticFormatterCallback: percent,
                        onChanged: (v) => onChanged(v, save: false),
                        onChangeEnd: (v) => onChanged(v, save: true),
                      ),
                    ),
                  ),
                  ExcludeSemantics(
                    child: Text(
                      percent(value),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

/// How far ahead a ride looks for stops, in whole units: "50 km", "31 mi".
String stopsReachLabel(AppLocalizations l10n, UnitSystem system) {
  final reach = core_units.formatDistance(system, stopsAheadMaxM);
  return format.formatMeasure(
    l10n,
    core_units.Measure(reach.value, reach.unit),
  );
}

/// The keys of the rain's and the clouds' opacity sliders in the Layers
/// sheet, for the tests.
const Key radarOpacityKey = ValueKey<String>('layers-radar-opacity');
const Key cloudsOpacityKey = ValueKey<String>('layers-clouds-opacity');

/// The key of the rain's moment in the Layers sheet, for the tests.
const Key rainImageTimeKey = ValueKey<String>('layers-rain-time');

/// The key of the cloud image's time in the Layers sheet, for the tests.
const Key cloudsImageTimeKey = ValueKey<String>('layers-clouds-time');

/// What [part] is called in the Layers sheet.
String cycleMapPartLabel(AppLocalizations l10n, CycleMapPart part) =>
    switch (part) {
      CycleMapPart.infrastructure => l10n.mapCyclePartInfrastructure,
      CycleMapPart.paths => l10n.mapCyclePartPaths,
      CycleMapPart.contraflow => l10n.mapCyclePartContraflow,
      CycleMapPart.directions => l10n.mapCyclePartDirections,
      CycleMapPart.onewayStreets => l10n.mapCyclePartOnewayStreets,
      CycleMapPart.routesNational => l10n.mapCyclePartRoutesNational,
      CycleMapPart.routesRegional => l10n.mapCyclePartRoutesRegional,
      CycleMapPart.routesLocal => l10n.mapCyclePartRoutesLocal,
      CycleMapPart.surface => l10n.mapCyclePartSurface,
      CycleMapPart.barriers => l10n.mapCyclePartBarriers,
      CycleMapPart.traffic => l10n.mapCyclePartTraffic,
      CycleMapPart.mtb => l10n.mapCyclePartMtb,
      CycleMapPart.climbs => l10n.mapCyclePartClimbs,
    };

/// A short stroke of how the cycle map draws [part], in the colours of the
/// map under the sheet: the chip's legend.
class CycleMapPartSample extends StatelessWidget {
  /// Creates the sample.
  const CycleMapPartSample({required this.part, super.key});

  /// The part drawn.
  final CycleMapPart part;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).brightness == Brightness.dark
        ? CycleMapColors.dark
        : CycleMapColors.light;
    return SizedBox.square(
      dimension: 18,
      child: CustomPaint(painter: _SamplePainter(part, colors)),
    );
  }
}

class _SamplePainter extends CustomPainter {
  _SamplePainter(this.part, this.colors);

  final CycleMapPart part;
  final CycleMapColors colors;

  static Color _hex(String hex) =>
      Color(int.parse('FF${hex.substring(1, 7)}', radix: 16));

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    void stroke(String color, double width, {double dash = 0, double gap = 0}) {
      line
        ..color = _hex(color)
        ..strokeWidth = width;
      if (dash == 0) {
        canvas.drawLine(Offset(1, y), Offset(size.width - 1, y), line);
        return;
      }
      for (var x = 1.0; x < size.width - 1; x += dash + gap) {
        canvas.drawLine(
          Offset(x, y),
          Offset((x + dash).clamp(0, size.width - 1), y),
          line,
        );
      }
    }

    switch (part) {
      case CycleMapPart.infrastructure:
        stroke(colors.infrastructure, 3);
      case CycleMapPart.paths:
        stroke(colors.shared, 2.5, dash: 4, gap: 3);
      case CycleMapPart.contraflow:
        stroke(colors.infrastructure, 2);
        final arrow = Paint()
          ..color = _hex(colors.infrastructure)
          ..style = PaintingStyle.fill;
        canvas
          ..drawPath(
            Path()
              ..moveTo(1, y)
              ..lineTo(6, y - 4)
              ..lineTo(6, y + 4)
              ..close(),
            arrow,
          )
          ..drawPath(
            Path()
              ..moveTo(size.width - 1, y)
              ..lineTo(size.width - 6, y - 4)
              ..lineTo(size.width - 6, y + 4)
              ..close(),
            arrow,
          );
      case CycleMapPart.onewayStreets:
        canvas.drawPath(
          Path()
            ..moveTo(size.width / 2 - 3, y - 5)
            ..lineTo(size.width / 2 + 3, y)
            ..lineTo(size.width / 2 - 3, y + 5),
          Paint()
            ..color = _hex(colors.trafficArrow)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.6
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      case CycleMapPart.directions:
        stroke(colors.infrastructure, 2);
        canvas.drawPath(
          Path()
            ..moveTo(size.width / 2 - 3, y - 5)
            ..lineTo(size.width / 2 + 3, y)
            ..lineTo(size.width / 2 - 3, y + 5),
          Paint()
            ..color = _hex(colors.infrastructure)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.6
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      case CycleMapPart.routesNational:
        stroke(colors.routeNational, 7);
      case CycleMapPart.routesRegional:
        stroke(colors.routeRegional, 6);
      case CycleMapPart.routesLocal:
        stroke(colors.routeLocal, 5);
      case CycleMapPart.surface:
        stroke(colors.unpaved, 2.5, dash: 3, gap: 3);
      case CycleMapPart.traffic:
        line
          ..color = _hex(colors.limit30).withValues(alpha: 0.5)
          ..strokeWidth = 9;
        canvas.drawLine(Offset(1, y), Offset(size.width - 1, y), line);
      case CycleMapPart.climbs:
        final third = (size.width - 2) / 3;
        for (final (i, color) in [
          colors.climb6,
          colors.climb10,
          colors.climb15,
        ].indexed) {
          line
            ..color = _hex(color)
            ..strokeWidth = 5;
          canvas.drawLine(
            Offset(1 + i * third, y),
            Offset(1 + (i + 1) * third, y),
            line,
          );
        }
      case CycleMapPart.mtb:
        stroke(colors.mtbMedium, 6, dash: 1.2, gap: 3);
      case CycleMapPart.barriers:
        canvas
          ..drawCircle(
            Offset(size.width / 2, y),
            5,
            Paint()..color = _hex(colors.outline),
          )
          ..drawCircle(
            Offset(size.width / 2, y),
            4,
            Paint()..color = _hex(colors.barrier),
          );
    }
  }

  @override
  bool shouldRepaint(_SamplePainter old) =>
      old.part != part || old.colors != colors;
}
