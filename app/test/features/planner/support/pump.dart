import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:velorki/features/map/application/locate_on_open.dart';
import 'package:velorki/app/app_config.dart';
import 'package:velorki/app/router.dart';
import 'package:velorki/core/db/database.dart';
import 'package:velorki/features/map/application/map_stops_controller.dart';
import 'package:velorki/features/map/domain/map_controller.dart';
import 'package:velorki/features/map/testing/fake_stops_coverage.dart';
import 'package:velorki/features/map/presentation/first_start_location.dart';
import 'package:velorki/features/map/presentation/shared_map_host.dart';
import 'package:velorki/features/planner/data/routing_backend_provider.dart';
import 'package:velorki/features/planner/presentation/planner_map_host.dart';
import 'package:velorki/features/library/presentation/library_screen.dart';
import 'package:velorki/features/library/presentation/route_detail_screen.dart';
import 'package:velorki/features/planner/presentation/planner_screen.dart';
import 'package:velorki/features/recording/presentation/recording_screen.dart';
import 'package:velorki/features/recording/presentation/ride_detail_screen.dart';
import 'package:velorki/features/routing_tiles/data/segments_manifest_service.dart';
import 'package:velorki/features/search/data/photon_client.dart';
import 'package:velorki/features/settings/data/units.dart';
import 'package:velorki/features/weather/data/dwd_route_forecast.dart';
import 'package:velorki_brouter/velorki_brouter.dart' show SegmentsManifest;

import '../../../support/app.dart';
import '../../search/support/fake_http.dart';
import '../../weather/support/weather_fixtures.dart';
import 'fakes.dart';

export '../../../support/units.dart' show imperialUnits, metricUnits;

/// A map view that hands out [controller] as soon as it is built.
class TestMapView extends StatefulWidget {
  /// Creates the test map view.
  const TestMapView({
    required this.controller,
    required this.onReady,
    super.key,
  });

  /// The controller handed to the screen.
  final TestMapController controller;

  /// The screen's callback.
  final void Function(MapController controller) onReady;

  @override
  State<TestMapView> createState() => _TestMapViewState();
}

class _TestMapViewState extends State<TestMapView> {
  @override
  void initState() {
    super.initState();
    widget.onReady(widget.controller);
  }

  /// Where each pointer on the map went down.
  final Map<int, Offset> _down = <int, Offset>{};

  @override
  Widget build(BuildContext context) {
    final map = widget.controller;
    // Only listens: whatever the map view gets, it gets as the native view
    // would, and nothing it gets is taken from anything else.
    return Listener(
      onPointerDown: (event) {
        _down[event.pointer] = event.localPosition;
        map.touches++;
        map.mostFingers = math.max(map.mostFingers, _down.length);
      },
      onPointerMove: (event) => map.dragged += event.delta,
      onPointerUp: (event) {
        final down = _down.remove(event.pointer);
        if (down == null || !map.tapsAreTaps) return;
        if ((event.localPosition - down).distance < kTouchSlop) {
          map.onTap?.call(map.positionAt(event.localPosition));
        }
      },
      onPointerCancel: (event) => _down.remove(event.pointer),
      child: const ColoredBox(color: Color(0xFFDDDDDD)),
    );
  }
}

/// A [MapViewBuilder] that always produces [controller].
MapViewBuilder testMapViewBuilder(TestMapController controller) =>
    (onReady) => TestMapView(controller: controller, onReady: onReady);

/// The shell's shared map as [controller], usable from the first frame, for
/// a Plan or Record screen pumped without the shell around it.
class _SharedMapReady extends SharedMapController {
  _SharedMapReady(this.controller);

  final TestMapController controller;

  @override
  MapController? build() => controller;
}

/// A [LocateOnOpen] that never moves the map, for tests that are not about
/// it.
class StayPutOnOpen extends LocateOnOpen {
  /// Creates it.
  StayPutOnOpen(super.ref);

  /// How often the app was opened.
  int opens = 0;

  /// How often the map was touched.
  int touches = 0;

  @override
  Future<bool> opened() async {
    opens++;
    return false;
  }

  @override
  void touched() => touches++;
}

/// The first start's question for the location, already answered: a Plan
/// screen pumped without the shell has nobody to ask it.
class AskedOnFirstStart extends FirstStartLocationAsk {
  @override
  bool build() => false;
}

/// The first start's question for the location, still to come.
class _QuestionDue extends FirstStartLocationAsk {
  @override
  bool build() => true;
}

/// Everything a planner or library widget test needs.
class PlannerHarness {
  /// Wires the fakes together.
  PlannerHarness({
    FakeRoutingBackend? backend,
    String photonBody = photonFixture,
    this.withRoutingBackend = true,
    this.withGeocoder = true,
    this.locationQuestionDue = false,
    RoutingAvailability? routingAvailability,
  }) : routingAvailability =
           routingAvailability ??
           (withRoutingBackend
               ? RoutingAvailability.ready
               : RoutingAvailability.noData),
       backend = backend ?? FakeRoutingBackend(),
       photonAdapter = FakeHttpAdapter(body: photonBody),
       db = VelorkiDatabase.memory(),
       map = TestMapController();

  /// The routing server stand-in.
  final FakeRoutingBackend backend;

  /// Whether [routingBackendProvider] answers with [backend] or with `null`,
  /// which is the case of nothing to route with.
  final bool withRoutingBackend;

  /// What the planner hears of routing: ready with a backend, else no map
  /// data, unless a test says otherwise.
  final RoutingAvailability routingAvailability;

  /// Whether the first start's question for the location is still to come
  /// when the screen opens; answered already by default, since a Plan screen
  /// pumped without the shell has nobody to ask it.
  final bool locationQuestionDue;

  /// Whether [photonClientProvider] answers with a client or with `null`,
  /// which is the "no Photon URL configured" case.
  final bool withGeocoder;

  /// The geocoder's HTTP stand-in.
  final FakeHttpAdapter photonAdapter;

  /// An in-memory database.
  final VelorkiDatabase db;

  /// The map the screens draw on.
  final TestMapController map;

  /// Where stops can be shown: everywhere, unless a test says otherwise.
  final FakeStopsCoverage stopsCoverage = FakeStopsCoverage();

  /// The free forecast's service: every route's weather section asks it,
  /// so no screen here reaches the network for it.
  FakeDwdClient dwd = FakeDwdClient();

  /// What builds every map instead of a bare [TestMapView] over [map], for a
  /// test that needs something drawn over it.
  MapViewBuilder? mapViewBuilder;

  /// The overrides to hand to a [ProviderScope].
  List<Override> overrides(SharedPreferences prefs) => [
    sharedPreferencesProvider.overrideWithValue(prefs),
    // The test host says en-US, which would open every suite in miles. The
    // expectations here are written in metric, so the country says nothing
    // and a test that wants imperial overrides it itself.
    localeCountryProvider.overrideWithValue(null),
    routingBackendProvider.overrideWithValue(
      withRoutingBackend ? backend : null,
    ),
    routingAvailabilityProvider.overrideWithValue(routingAvailability),
    photonClientProvider.overrideWithValue(
      withGeocoder
          ? PhotonClient('https://photon.test', dio: fakeDio(photonAdapter))
          : null,
    ),
    // Every map the harness sees is [map]: the shell's shared one under the
    // Plan and Record tabs, and the one a detail or preview screen builds.
    mapViewBuilderProvider.overrideWithValue(
      mapViewBuilder ?? testMapViewBuilder(map),
    ),
    sharedMapControllerProvider.overrideWith(() => _SharedMapReady(map)),
    // The move to the rider on opening waits for a real fix; these tests
    // place the camera themselves.
    locateOnOpenProvider.overrideWith(StayPutOnOpen.new),
    velorkiDatabaseProvider.overrideWithValue(db),
    mapStopsCoverageProvider.overrideWithValue(stopsCoverage),
    dwdForecastClientProvider.overrideWithValue(dwd),
    firstStartLocationAskProvider.overrideWith(
      locationQuestionDue ? _QuestionDue.new : AskedOnFirstStart.new,
    ),
  ];
}

/// A tile mirror that cannot be reached: a download started from a chip
/// fails at once, where the real one would wait on the network.
class NoMirror extends SegmentsManifestSource {
  @override
  Future<SegmentsManifest> build() async => throw StateError('no mirror');
}

/// Puts the tile mirror out of reach; see [NoMirror].
final Override noMirrorOverride = segmentsManifestSourceProvider.overrideWith(
  NoMirror.new,
);

/// What the shell puts around the tabs over the map and the cards' content,
/// which have no scaffold of their own: the one that shows their snack bars
/// and keeps them their full height under the keyboard. Every other screen
/// brings its own.
Widget hostScreen(Widget child) =>
    child is PlannerScreen ||
        child is RecordingScreen ||
        child is LibraryScreen ||
        child is RouteDetailScreen ||
        child is RideDetailScreen
    ? Scaffold(resizeToAvoidBottomInset: false, body: child)
    : child;

/// Pumps [child] inside a localised [MaterialApp] with the harness' overrides.
Future<PlannerHarness> pumpScreen(
  WidgetTester tester,
  Widget child, {
  PlannerHarness? harness,
  List<Override> extraOverrides = const <Override>[],
  Size surfaceSize = const Size(1000, 2000),
}) async {
  final h = harness ?? PlannerHarness();
  await tester.binding.setSurfaceSize(surfaceSize);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(h.db.close);

  SharedPreferences.setMockInitialValues(mapLayersOff);
  final prefs = await SharedPreferences.getInstance();

  await tester.pumpWidget(
    ProviderScope(
      overrides: [...h.overrides(prefs), ...extraOverrides],
      child: testApp(home: hostScreen(child)),
    ),
  );
  await tester.pump();
  expectNoClippedText(tester);
  return h;
}

/// Pumps the whole app shell at [initialLocation], for tests that navigate.
Future<PlannerHarness> pumpApp(
  WidgetTester tester, {
  String initialLocation = libraryRoute,
  PlannerHarness? harness,
  List<Override> extraOverrides = const <Override>[],
  Size surfaceSize = const Size(1000, 2000),
}) async {
  final h = harness ?? PlannerHarness();
  await tester.binding.setSurfaceSize(surfaceSize);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(h.db.close);

  SharedPreferences.setMockInitialValues(mapLayersOff);
  final prefs = await SharedPreferences.getInstance();

  await tester.pumpWidget(
    ProviderScope(
      overrides: [...h.overrides(prefs), ...extraOverrides],
      child: testRouterApp(
        routerConfig: createRouter(initialLocation: initialLocation),
      ),
    ),
  );
  await tester.pump();
  expectNoClippedText(tester);
  return h;
}

/// A dio that never reaches the network, for tests that do not care.
Dio unusedDio() => fakeDio(FakeHttpAdapter());

/// Unmounts the app and lets the database streams finish closing.
///
/// Drift schedules a zero-duration timer when the last listener of a stream
/// query goes away; without this the test framework reports it as a pending
/// timer after the tree is torn down.
Future<void> unmountApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}
