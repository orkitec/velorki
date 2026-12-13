// A swipe up from the bottom edge is the system's: on an iPhone it opens
// the app switcher, and iOS hands the start of that touch to the app before
// taking it over, which flung the tab's sheet open. The real home gesture
// cannot be scripted; this drags from inside the home indicator's zone and
// checks the app's part: the sheet stays where it was.
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:velorki/features/map/presentation/map_attribution.dart';
import 'package:velorki/features/recording/presentation/recording_screen.dart';
import 'package:velorki/features/shared/presentation/docking_sheet.dart';
import 'package:velorki/features/shared/presentation/floating_bar.dart';
import 'package:velorki/features/shared/presentation/gesture_zone_guard.dart';
import 'package:velorki/features/shared/presentation/stat_tile.dart';

import 'support/harness.dart';

/// Where the sheet's top is and how far its content is scrolled.
(double, double) _sheetState(WidgetTester tester) {
  final content = tester.state<ScrollableState>(
    find
        .descendant(
          of: find.byType(SheetContentScroll),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  return (
    tester.getRect(find.byType(DockingSheetShell)).top,
    content.position.pixels,
  );
}

/// The bar's [index]th tab.
Finder _tab(int index) => find
    .descendant(
      of: find.byType(NavigationBar),
      matching: find.byType(NavigationDestination),
    )
    .at(index);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a drag from the bottom edge leaves the sheet where it was, '
      'one from above the edge still moves it, and the bar still taps', (
    tester,
  ) async {
    await pumpApp(tester);
    final zone = systemGestureZoneHeight(
      MediaQueryData.fromView(tester.view),
      defaultTargetPlatform,
    );
    debugPrint('VELORKI_ITEST bottom gesture zone $zone');
    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    final x = size.width / 2;

    // Plan's sheet at rest, with its content at the top.
    await tapAndPump(tester, _tab(0));
    final rest = _sheetState(tester);

    if (zone > 10) {
      // A quick swipe, as the home gesture is.
      await tester.timedDragFrom(
        Offset(x, size.height - 10),
        Offset(0, -size.height / 2),
        const Duration(milliseconds: 150),
      );
      await pumpFor(tester, const Duration(seconds: 1));
      expect(_sheetState(tester), rest);
    }

    await tester.timedDragFrom(
      Offset(x, size.height - zone - 4),
      Offset(0, -size.height / 2),
      const Duration(milliseconds: 150),
    );
    await pumpFor(tester, const Duration(seconds: 1));
    expect(_sheetState(tester), isNot(rest));

    // With the sheet docked into the bar, the map's attribution chip is in
    // view in the band under the bar: in the zone where there is one; where
    // there is none (a home button, three-button navigation) the bar stands
    // higher and the chip sits on the safe area's edge under it. Its credit
    // is text only: a tap on it opens nothing, and without a zone the map
    // under it gets the tap (in the zone the guard keeps it from
    // everything). The round (i) beside it opens the credits. Measured is
    // the credit's pill, not the (i)'s finger-sized target above it.
    await tester.dragFrom(
      tester.getCenter(find.byType(SheetHandle)),
      Offset(0, size.height),
    );
    await pumpFor(tester, const Duration(seconds: 1));
    final chip = find.byType(MapAttributionChip);
    final chipRect = tester.getRect(
      find.descendant(of: chip, matching: find.byType(GlassPanel)).first,
    );
    final bar = tester.getRect(
      find
          .descendant(
            of: find.byType(FloatingBarShell),
            matching: find.byType(Container),
          )
          .first,
    );
    expect(chipRect.top, greaterThanOrEqualTo(bar.bottom));
    if (zone > 0) {
      expect(chipRect.bottom, greaterThan(size.height - zone));
    } else {
      final safe =
          tester.view.viewPadding.bottom / tester.view.devicePixelRatio;
      expect(chipRect.bottom, lessThanOrEqualTo(size.height - safe));
      expect(chipRect.bottom, greaterThan(size.height - safe - 12));
    }
    final hit = HitTestResult();
    tester.binding.hitTestInView(hit, chipRect.center, tester.view.viewId);
    final chipObjects = {
      tester.renderObject(chip),
      for (final e
          in find
              .descendant(
                of: chip,
                matching: find.byWidgetPredicate((_) => true),
              )
              .evaluate())
        e.renderObject,
    };
    expect(hit.path.where((e) => chipObjects.contains(e.target)), isEmpty);
    if (zone == 0) {
      expect(
        hit.path.any(
          (e) =>
              e.target is PlatformViewRenderBox ||
              e.target is RenderAndroidView ||
              e.target is RenderUiKitView,
        ),
        isTrue,
        reason: 'the map under the chip gets the tap',
      );
    }
    // In the zone a tap on the chip must open nothing. Without one the tap
    // is the map's, shown above, and a tap on the planner's map does what
    // it always does (a point, a place card) in the bar's way.
    if (zone > 0) {
      await tester.tapAt(chipRect.center);
      await pumpFor(tester, const Duration(seconds: 1));
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(MapCreditsSheet), findsNothing);
    }
    // The (i) opens the credits, in the zone too.
    await tester.tapAt(
      tester.getCenter(
        find.descendant(of: chip, matching: find.byIcon(Icons.info_outline)),
      ),
    );
    await pumpFor(tester, const Duration(seconds: 1));
    expect(find.byType(MapCreditsSheet), findsOneWidget);
    Navigator.of(tester.element(find.byType(MapCreditsSheet))).pop();
    await pumpFor(tester, const Duration(seconds: 1));

    await tapAndPump(tester, _tab(1));
    await pumpFor(tester, const Duration(seconds: 1));
    expect(find.byType(RecordingScreen), findsOneWidget);
    await unmountApp(tester);
  });
}
