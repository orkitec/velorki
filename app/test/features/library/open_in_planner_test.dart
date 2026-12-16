import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/app/router.dart';
import 'package:velorki/core/db/tables/routes.dart';
import 'package:velorki/features/planner/application/planner_controller.dart';
import 'package:velorki/features/planner/data/route_repository.dart';
import 'package:velorki/features/planner/domain/route_poi.dart';
import 'package:velorki/features/shared/application/active_tab.dart';
import 'package:velorki_geo/velorki_geo.dart';

import '../../support/app.dart';
import '../planner/support/fakes.dart';
import '../planner/support/pump.dart';

const LatLng _a = LatLng(48.0, 11.0);
const LatLng _b = LatLng(48.1, 11.1);
const LatLng _c = LatLng(48.2, 11.2);

Future<void> _tapTab(WidgetTester tester, String label) async {
  await tester.tap(find.widgetWithText(NavigationDestination, label));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a three-point route saved from Plan comes back whole from '
      'the Library, via point and details included', (tester) async {
    final h = await pumpApp(tester, initialLocation: plannerRoute);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(NavigationBar)),
    );
    final planner = container.read(plannerControllerProvider.notifier);
    // A route that runs through all three points, so each of them is beside
    // the line and earns a line on the card's cue sheet.
    h.backend.result = syntheticRoute(points: 25);

    // Three taps on the map, a name and a note on the middle one.
    h.map.onTap!(_a);
    h.map.onTap!(_b);
    h.map.onTap!(_c);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    planner.setWaypointDetails(
      1,
      name: 'Bakery',
      poiKind: PoiKind.food,
      note: 'Croissants',
    );
    await tester.pumpAndSettle();
    expect(h.map.waypoints, hasLength(3));

    await tester.tap(find.widgetWithText(OutlinedButton, l10n.plannerSave));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'Three points',
    );
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, l10n.commonSave),
      ),
    );
    await tester.pumpAndSettle();

    // Another plan in between, so the reload has something to restore.
    planner.clear();
    await tester.pumpAndSettle();
    expect(h.map.waypoints, isEmpty);

    await _tapTab(tester, l10n.tabLibrary);
    await tester.tap(find.text('Three points'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(l10n.routeDetailOpenInPlanner));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.routeDetailOpenInPlanner));
    await tester.pumpAndSettle();

    expect(container.read(activeTabProvider), plannerRoute);
    final waypoints = container.read(plannerControllerProvider).waypoints;
    expect(waypoints.map((w) => w.pos), [_a, _b, _c]);
    expect(waypoints[1].name, 'Bakery');
    expect(waypoints[1].poiKind, PoiKind.food);
    expect(waypoints[1].note, 'Croissants');
    // Drawn on the shared map: three markers, the named one labelled.
    expect(h.map.waypoints.map((w) => w.position), [_a, _b, _c]);
    expect(h.map.waypoints.map((w) => w.label), [null, 'Bakery', null]);
    // Two legs when it was planned, and nothing since.
    expect(h.backend.callCount, 2, reason: 'the stored route is shown as is');

    // Details on the route as stored need no Save: name the start, leave
    // for the Library, and the card already lists it, note and all.
    planner.setWaypointDetails(0, name: 'Home', note: 'Start here');
    await tester.pumpAndSettle();
    await _tapTab(tester, l10n.tabLibrary);
    await tester.tap(find.text('Three points'));
    await tester.pumpAndSettle();
    // The cue sheet names the points; a tap on a line shows its note.
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Bakery'), findsOneWidget);
    await tester.ensureVisible(find.text('Home'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.text('Start here'), findsOneWidget);
    await tester.ensureVisible(find.text('Bakery'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bakery'));
    await tester.pumpAndSettle();
    expect(find.text('Croissants'), findsOneWidget);

    await tester.ensureVisible(find.text(l10n.routeDetailOpenInPlanner));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.routeDetailOpenInPlanner));
    await tester.pumpAndSettle();
    final again = container.read(plannerControllerProvider).waypoints;
    expect(again.map((w) => w.name), ['Home', 'Bakery', null]);
    expect(again.map((w) => w.note), ['Start here', 'Croissants', null]);
    expect(h.map.waypoints.map((w) => w.label), ['Home', 'Bakery', null]);
    expect(h.backend.callCount, 2, reason: 'nothing routed for details');
    await unmountApp(tester);
  });

  testWidgets('an imported route\'s points on the track open as named '
      'waypoints, off the track they stay points of interest, and the names '
      'survive a save and a re-open', (tester) async {
    final h = PlannerHarness();
    final track = <TrackPoint>[
      for (var i = 0; i < 200; i++)
        TrackPoint(
          LatLng(48 + i * 0.0005, 11 + (i.isEven ? 0 : 0.003) * (i % 3)),
        ),
    ];
    final repository = RouteRepository(
      h.db.routesDao,
      clock: () => DateTime.utc(2026, 9, 12, 10),
    );
    final saved = await repository.saveImportedRoute(
      name: 'Imported course',
      points: track,
      source: RouteSource.importedGpx,
      pois: [
        RoutePoi(
          pos: track[40].pos,
          name: 'Tap',
          kind: PoiKind.water,
          description: 'Fill up',
        ),
        RoutePoi(pos: track[160].pos, name: 'Bakery', kind: PoiKind.food),
        RoutePoi(
          pos: LatLng(track[100].pos.lat, track[100].pos.lon + 0.05),
          name: 'Castle',
        ),
      ],
    );
    await pumpApp(
      tester,
      initialLocation: routeDetailLocation(saved.id),
      harness: h,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(l10n.routeDetailOpenInPlanner));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.routeDetailOpenInPlanner));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(NavigationBar)),
    );
    final planner = container.read(plannerControllerProvider.notifier);
    final waypoints = container.read(plannerControllerProvider).waypoints;
    final named = waypoints.where((w) => w.hasDetails).toList();
    expect(named.map((w) => w.name), ['Tap', 'Bakery']);
    expect(named.map((w) => w.poiKind), [PoiKind.water, PoiKind.food]);
    expect(named.map((w) => w.note), ['Fill up', null]);
    expect(waypoints, hasLength(4), reason: 'the ends and the two named');
    // On the map the named markers wear their names.
    expect(h.map.waypoints.map((w) => w.label).nonNulls, ['Tap', 'Bakery']);
    expect(h.backend.callCount, 0, reason: 'nothing routed on opening');

    // Saved again and reopened: the names are the plan's own now, and the
    // castle is still the route's point of interest.
    await tester.tap(find.widgetWithText(OutlinedButton, l10n.plannerSave));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, l10n.commonSave),
      ),
    );
    await tester.pumpAndSettle();
    final resaved = await repository.routeById(saved.id);
    expect(resaved!.pois.map((p) => p.name), ['Castle']);
    planner.clear();
    await tester.pumpAndSettle();

    await _tapTab(tester, l10n.tabLibrary);
    await tester.tap(find.text('Imported course'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(l10n.routeDetailOpenInPlanner));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.routeDetailOpenInPlanner));
    await tester.pumpAndSettle();
    final again = container.read(plannerControllerProvider).waypoints;
    expect(again.map((w) => w.pos), waypoints.map((w) => w.pos));
    // The file's line between them is still the file's own.
    expect(
      container.read(plannerControllerProvider).legs.map((l) => l!.kept),
      everyElement(isTrue),
    );
    final namedAgain = again.where((w) => w.hasDetails).toList();
    expect(namedAgain.map((w) => w.name), ['Tap', 'Bakery']);
    expect(namedAgain.map((w) => w.note), ['Fill up', null]);
    expect(namedAgain.map((w) => w.poiKind), [PoiKind.water, PoiKind.food]);
    await unmountApp(tester);
  });

  testWidgets('an imported route opens in the planner with its ends and '
      'the file\'s whole line as one leg', (tester) async {
    final h = PlannerHarness();
    final track = <TrackPoint>[
      for (var i = 0; i < 200; i++)
        TrackPoint(
          LatLng(48 + i * 0.0005, 11 + (i.isEven ? 0 : 0.003) * (i % 3)),
        ),
    ];
    final saved =
        await RouteRepository(
          h.db.routesDao,
          clock: () => DateTime.utc(2026, 9, 12, 10),
        ).saveImportedRoute(
          name: 'Imported course',
          points: track,
          source: RouteSource.importedGpx,
        );
    expect(saved.waypoints, hasLength(2));
    await pumpApp(
      tester,
      initialLocation: routeDetailLocation(saved.id),
      harness: h,
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text(l10n.routeDetailOpenInPlanner));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.routeDetailOpenInPlanner));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(NavigationBar)),
    );
    final waypoints = container.read(plannerControllerProvider).waypoints;
    expect(waypoints.map((w) => w.pos), [track.first.pos, track.last.pos]);
    expect(h.map.waypoints, hasLength(2));
    final state = container.read(plannerControllerProvider);
    expect(state.legs.single!.kept, isTrue);
    expect(state.result!.geometry, track);
    expect(h.backend.callCount, 0, reason: 'nothing routed on opening');
    await unmountApp(tester);
  });
}
