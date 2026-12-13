import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/core/db/database.dart' show RouteSource;
import 'package:velorki/features/integrations/presentation/strava_brand.dart';
import 'package:velorki/features/library/presentation/route_detail_screen.dart';
import 'package:velorki/features/planner/data/route_repository.dart';
import 'package:velorki/features/planner/domain/route_profile.dart';
import 'package:velorki/features/planner/domain/routing_options.dart';
import 'package:velorki/features/planner/domain/saved_route.dart';
import 'package:velorki/features/planner/domain/waypoint.dart';
import 'package:velorki_geo/velorki_geo.dart';

import 'package:velorki/features/library/presentation/library_screen.dart';
import 'package:velorki/features/map/presentation/map_chrome.dart';
import 'package:velorki/features/map/presentation/visible_map_padding.dart';
import 'package:velorki/features/shared/presentation/docking_sheet.dart';

import '../../support/app.dart';
import '../../support/format.dart';
import '../planner/support/fakes.dart';
import '../planner/support/pump.dart';

const List<Waypoint> _waypoints = [
  Waypoint(pos: LatLng(48.0, 11.0), kind: WaypointKind.start),
  Waypoint(pos: LatLng(48.04, 11.04), kind: WaypointKind.end),
];

Future<SavedRoute> _seed(
  PlannerHarness h, {
  String name = 'Isar loop',
  double lengthM = 10000,
  RouteProfile profile = RouteProfile.trekking,
  RouteSource source = RouteSource.planned,
}) =>
    RouteRepository(
      h.db.routesDao,
      clock: () => DateTime.utc(2026, 9, 12, 10),
    ).savePlannedRoute(
      name: name,
      route: syntheticRoute(lengthM: lengthM),
      waypoints: _waypoints,
      options: RoutingOptions(profile: profile),
      source: source,
    );

void main() {
  testWidgets('an empty library explains itself', (tester) async {
    await pumpApp(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining(l10n.libraryEmpty), findsOneWidget);
    await unmountApp(tester);
  });

  testWidgets('saved routes are listed with date, distance and ascent', (
    tester,
  ) async {
    final h = PlannerHarness();
    await _seed(h);
    await pumpApp(tester, harness: h);
    await tester.pumpAndSettle();

    expect(find.text('Isar loop'), findsOneWidget);
    expect(
      find.text(
        l10n.libraryRouteSubtitle(
          testDate(DateTime.utc(2026, 9, 12, 10).toLocal()),
          testDistance(10000),
          testHeight(120),
        ),
      ),
      findsOneWidget,
    );
    await unmountApp(tester);
  });

  testWidgets('a route from Strava carries Strava\'s logo, others do not', (
    tester,
  ) async {
    final h = PlannerHarness();
    await _seed(h, name: 'Sunday loop', source: RouteSource.strava);
    await _seed(h);
    await pumpApp(tester, harness: h);
    await tester.pumpAndSettle();

    final logo = find.byType(PoweredByStrava);
    expect(logo, findsOneWidget);
    expect(
      find.ancestor(
        of: logo,
        matching: find.widgetWithText(RouteRow, 'Sunday loop'),
      ),
      findsOneWidget,
    );
    await unmountApp(tester);
  });

  testWidgets('the menu deletes a route and the snack bar undoes it', (
    tester,
  ) async {
    final h = PlannerHarness();
    await _seed(h);
    await pumpApp(tester, harness: h);
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.commonDelete));
    await tester.pumpAndSettle();

    expect(find.text('Isar loop'), findsNothing);
    expect(find.text(l10n.libraryRouteDeleted('Isar loop')), findsOneWidget);

    await tester.tap(find.text(l10n.commonUndo));
    await tester.pumpAndSettle();

    expect(find.text('Isar loop'), findsOneWidget);
    await unmountApp(tester);
  });

  testWidgets('the delete snack bar goes away by itself', (tester) async {
    final h = PlannerHarness();
    await _seed(h);
    await pumpApp(tester, harness: h);
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.commonDelete));
    await tester.pumpAndSettle();
    expect(find.text(l10n.libraryRouteDeleted('Isar loop')), findsOneWidget);

    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.text(l10n.libraryRouteDeleted('Isar loop')), findsNothing);
    await unmountApp(tester);
  });

  testWidgets('swiping a row away deletes it', (tester) async {
    final h = PlannerHarness();
    await _seed(h);
    await pumpApp(tester, harness: h);
    await tester.pumpAndSettle();

    await tester.drag(find.text('Isar loop'), const Offset(-600, 0));
    await tester.pumpAndSettle();

    expect(await h.db.routesDao.allRoutes(), isEmpty);
    await unmountApp(tester);
  });

  testWidgets('renaming writes the new name', (tester) async {
    final h = PlannerHarness();
    await _seed(h);
    await pumpApp(tester, harness: h);
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.commonRename));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'Ammersee',
    );
    await tester.tap(find.widgetWithText(FilledButton, l10n.commonSave));
    await tester.pumpAndSettle();

    expect(find.text('Ammersee'), findsOneWidget);
    expect((await h.db.routesDao.allRoutes()).single.name, 'Ammersee');
    await unmountApp(tester);
  });

  testWidgets('tapping a route opens it in the card, under a header with a '
      'back arrow', (tester) async {
    final h = PlannerHarness();
    final saved = await _seed(h, profile: RouteProfile.gravel);
    await pumpApp(tester, harness: h);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Isar loop'));
    await tester.pumpAndSettle();

    // The list is gone; the name is the card's title now.
    expect(find.text('Isar loop'), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);
    expect(find.text(l10n.libraryRoutes), findsNothing);
    expect(find.text(testDistance(10000)), findsOneWidget);
    expect(find.text(testHeight(120)), findsOneWidget);
    expect(find.text(testHeight(80)), findsOneWidget);
    // 10 km at the gravel profile's 16 km/h.
    expect(
      find.text(testDuration(const Duration(minutes: 37))),
      findsOneWidget,
    );
    expect(find.textContaining(l10n.profileGravel), findsWidgets);

    // The route is drawn on the shared map, and the camera fitted to it
    // above the card: the bottom inset is the card at rest.
    expect(h.map.lines[libraryRouteLineId], hasLength(saved.geometry.length));
    expect(h.map.fittedBounds, isNotNull);
    final height = MediaQuery.sizeOf(tester.element(find.byType(LibraryScreen)))
        .height;
    expect(
      h.map.fittedPadding!.bottom,
      greaterThan(sheetRestingExtent(height) * height),
    );
    // Exactly the visible map with the card at rest: air above the card,
    // clear of the column at the right.
    expect(
      h.map.fittedPadding,
      visibleMapPadding(
        tester.element(find.byType(LibraryScreen)),
        chromeTop: defaultMapControlsTop,
      ),
    );

    expect(find.text(l10n.routeDetailOpenInPlanner), findsOneWidget);
    // The export menu itself is covered by
    // test/features/import_export/route_export_test.dart.
    expect(
      find.widgetWithText(OutlinedButton, l10n.routeDetailExport),
      findsOneWidget,
    );

    // The arrow brings the list back, and the route comes off the map.
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text(l10n.libraryRoutes), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
    expect(h.map.lines, isNot(contains(libraryRouteLineId)));
    expect(h.map.waypoints, isEmpty);
    expect(h.map.pois, isEmpty);
    expect(h.map.turnMarkers, isEmpty);
    await unmountApp(tester);
  });

  testWidgets('a route opened from a tall list rests, and the list comes '
      'back at its own height', (tester) async {
    final h = PlannerHarness();
    await _seed(h, name: 'One');
    await _seed(h, name: 'Two');
    await _seed(h, name: 'Three');
    await pumpApp(tester, harness: h);
    await tester.pumpAndSettle();

    double extent() => tester
        .widget<DockingSheetShell>(
          find
              .descendant(
                of: find.byType(LibraryScreen),
                matching: find.byType(DockingSheetShell),
              )
              .first,
        )
        .extent;
    final height = MediaQuery.sizeOf(tester.element(find.byType(LibraryScreen)))
        .height;
    final resting = sheetRestingExtent(height);
    final max = tester
        .widget<DraggableScrollableSheet>(
          find
              .descendant(
                of: find.byType(LibraryScreen),
                matching: find.byType(DraggableScrollableSheet),
              )
              .first,
        )
        .maxChildSize;
    // Three rows: the list opened to the top.
    expect(extent(), closeTo(max, 0.01));

    // The row is tapped in the shell, as the rider does; the card swaps to
    // the route in place and settles to the resting height over the map.
    await tester.tap(find.text('Two'));
    await tester.pumpAndSettle();
    expect(find.byType(BackButton), findsOneWidget);
    expect(extent(), closeTo(resting, 0.01));

    // Back: the list is long, so it rises to the top again.
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text(l10n.libraryRoutes), findsOneWidget);
    expect(extent(), closeTo(max, 0.01));

    // A list the rider pulled down to rest is remembered: after a detail it
    // comes back there, not to the top.
    // A timed drag, so the release carries a downward velocity and the
    // sheet snaps to the resting height below rather than back to the top.
    await tester.timedDragFrom(
      tester.getCenter(find.byType(SheetHandle)),
      Offset(0, height * 0.4),
      const Duration(milliseconds: 300),
    );
    await tester.pumpAndSettle();
    expect(extent(), closeTo(resting, 0.01));
    await tester.tap(find.text('Three'));
    await tester.pumpAndSettle();
    expect(extent(), closeTo(resting, 0.01));
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(extent(), closeTo(resting, 0.01));
    await unmountApp(tester);
  });
}
