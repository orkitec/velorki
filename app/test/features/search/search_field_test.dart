import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/app/app_config.dart';
import 'package:velorki/app/shell_layout.dart';
import 'package:velorki/features/search/data/gazetteer_store.dart';
import 'package:velorki/features/search/data/photon_client.dart';
import 'package:velorki/features/search/domain/search_result.dart';
import 'package:velorki/features/search/presentation/search_field.dart';
import 'package:velorki/features/shared/presentation/adaptive_docking_sheet.dart';
import 'package:velorki_geo/velorki_geo.dart';

import '../../support/app.dart';
import '../../support/format.dart';
import '../planner/support/pump.dart';
import 'support/fake_http.dart';
import 'support/gazetteer_fixture.dart';

/// A map centre inside `E5_N45`, the tile the fixture gazetteer covers.
const LatLng inTheTile = LatLng(47.1410, 9.5209);

/// A map centre in `E10_N45`, which no gazetteer here covers.
const LatLng outsideTheTile = LatLng(48.1374, 11.5755);

void main() {
  group('kinds, icons and labels', _kindTable);

  testWidgets('nothing is sent below three characters', (tester) async {
    final h = await pumpScreen(
      tester,
      Scaffold(body: SearchField(onSelected: (_) {})),
    );

    await tester.enterText(find.byType(TextField), 'mu');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(h.photonAdapter.requests, isEmpty);
  });

  testWidgets('three characters ask where to search after the debounce, and '
      'once picked online Photon is asked once', (tester) async {
    final selected = <SearchResult>[];
    final h = await pumpScreen(
      tester,
      Scaffold(body: SearchField(onSelected: selected.add)),
    );

    await tester.enterText(find.byType(TextField), 'mun');
    await tester.pump(const Duration(milliseconds: 100));
    expect(h.photonAdapter.requests, isEmpty);

    await tester.enterText(find.byType(TextField), 'munich');
    await tester.pump(const Duration(milliseconds: 100));
    expect(h.photonAdapter.requests, isEmpty);

    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    // Nothing downloaded and no map centre: the list asks, and nothing has
    // left the phone yet.
    expect(h.photonAdapter.requests, isEmpty);
    expect(find.text(l10n.searchOnlineFor('munich')), findsOneWidget);
    expect(find.text(l10n.searchInDownloaded), findsNothing);
    expect(find.text(l10n.searchAreaNotDownloaded), findsNothing);

    await pickOnlineSearch(tester, 'munich');

    expect(h.photonAdapter.requests, hasLength(1));
    expect(h.photonAdapter.lastUri.queryParameters['q'], 'munich');
    expect(
      h.photonAdapter.lastUri.queryParameters['lang'],
      PhotonClient.photonLanguage(testLocale.toLanguageTag()),
    );
    expect(find.text('Munich'), findsOneWidget);
    expect(find.text('Cafe Kosmos'), findsOneWidget);

    await tester.tap(find.text('Cafe Kosmos'));
    await tester.pumpAndSettle();

    expect(selected.single.name, 'Cafe Kosmos');
    // The list collapses once a place was chosen.
    expect(find.text('Munich'), findsNothing);
  });

  for (final side in RailSide.values) {
    testWidgets('sideways, rail on the ${side.name}, the list is as wide as '
        'upright from the field\'s far edge, however narrow the field', (
      tester,
    ) async {
      debugShellLayoutOverride = ShellLayout(sideRail: true, side: side);
      final left = side == RailSide.left;
      await pumpScreen(
        tester,
        Scaffold(
          body: Align(
            // The far side, away from the rail.
            alignment: left ? Alignment.topRight : Alignment.topLeft,
            child: SizedBox(width: 200, child: SearchField(onSelected: (_) {})),
          ),
        ),
        surfaceSize: const Size(874, 402),
      );

      await searchOnlineFor(tester, 'munich');
      expect(find.text('Munich'), findsOneWidget);

      final field = tester.getRect(find.byType(SearchField));
      final list = tester.getRect(
        find
            .descendant(
              of: find.byType(CompositedTransformFollower),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(list.width, greaterThanOrEqualTo(sidewaysSheetContentWidth));
      expect(list.top, closeTo(field.bottom, 1));
      // The field reaches the screen's edge; the list keeps 12 inside the
      // safe area there, where the camera's island is.
      final padding = MediaQuery.viewPaddingOf(
        tester.element(find.byType(SearchField)),
      );
      final safe = left ? padding.right : padding.left;
      if (left) {
        expect(list.right, closeTo(field.right - safe - 12, 1));
      } else {
        expect(list.left, closeTo(field.left + safe + 12, 1));
      }
    });
  }

  testWidgets('upright the list is as wide as the field', (tester) async {
    await pumpScreen(
      tester,
      Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 300, child: SearchField(onSelected: (_) {})),
        ),
      ),
    );

    await searchOnlineFor(tester, 'munich');
    expect(find.text('Munich'), findsOneWidget);

    final field = tester.getRect(find.byType(SearchField));
    final list = tester.getRect(
      find
          .descendant(
            of: find.byType(CompositedTransformFollower),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(list.width, closeTo(field.width, 1));
    expect(list.left, closeTo(field.left, 1));
  });

  testWidgets('an empty answer says so and clearing resets the field', (
    tester,
  ) async {
    await pumpScreen(
      tester,
      Scaffold(body: SearchField(onSelected: (_) {})),
      harness: PlannerHarness(
        photonBody: '{"type":"FeatureCollection","features":[]}',
      ),
    );

    await searchOnlineFor(tester, 'nowhere');

    expect(find.text(l10n.searchNoResults), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    expect(find.text(l10n.searchNoResults), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  testWidgets('without a geocoder, a tile mirror or downloaded data the '
      'field says the build has no map data, not that a server is '
      'missing', (tester) async {
    await pumpScreen(
      tester,
      Scaffold(body: SearchField(onSelected: (_) {})),
      harness: PlannerHarness(withGeocoder: false),
      extraOverrides: [appConfigProvider.overrideWithValue(const AppConfig())],
    );

    expect(find.text(l10n.searchNoMapData), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
  });

  testWidgets('without a geocoder but with a tile mirror the field takes '
      'text with its usual hint: the downloaded areas answer', (tester) async {
    await pumpScreen(
      tester,
      Scaffold(body: SearchField(onSelected: (_) {})),
      harness: PlannerHarness(withGeocoder: false),
      extraOverrides: [
        appConfigProvider.overrideWithValue(
          const AppConfig(segmentsUrl: 'https://mirror.test/latest.json'),
        ),
      ],
    );

    expect(find.text(l10n.searchNoMapData), findsNothing);
    expect(find.text(l10n.searchHint), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isTrue);
  });

  group('with a gazetteer on the device', () {
    late Directory dir;

    setUp(() {
      final root = Directory.systemTemp.createTempSync('velorki-field');
      addTearDown(() {
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      dir = Directory('${root.path}/gazetteer')..createSync(recursive: true);
    });

    /// The store override, over a fixture unless [empty].
    List<Override> storeOverride({
      bool empty = false,
      List<GazPoi> extraPois = const <GazPoi>[],
    }) {
      if (!empty) {
        buildGazetteer(
          dir,
          'E5_N45',
          places: fixturePlaces,
          streets: fixtureStreets,
          pois: <GazPoi>[...fixturePois, ...extraPois],
          // Städtle 2 and 10 are known, so 2 is exact and 4 is interpolated.
          houseNumbers: const <GazHouseNumber>[
            GazHouseNumber(11, 2, 47.1398, 9.5210),
            GazHouseNumber(11, 10, 47.1404, 9.5222),
          ],
        );
      }
      final store = GazetteerStore(dir);
      addTearDown(store.close);
      return <Override>[
        gazetteerStoreProvider.overrideWith((ref) async {
          await store.refresh();
          return store;
        }),
      ];
    }

    Future<PlannerHarness> pumpField(
      WidgetTester tester, {
      bool empty = false,
      bool withGeocoder = true,
      String text = 'vaduz',
      // The map is over the tile the fixture covers unless a test says
      // otherwise: that is what makes the search a local one.
      LatLng? bias = inTheTile,
      List<GazPoi> extraPois = const <GazPoi>[],
      VoidCallback? onDownloadArea,
      String photonBody = photonFixture,
      Size surfaceSize = const Size(1000, 2000),
    }) async {
      final h = await pumpScreen(
        tester,
        Scaffold(
          body: SearchField(
            onSelected: (_) {},
            bias: () => bias,
            onDownloadArea: onDownloadArea,
          ),
        ),
        harness: PlannerHarness(
          withGeocoder: withGeocoder,
          photonBody: photonBody,
        ),
        extraOverrides: storeOverride(empty: empty, extraPois: extraPois),
        surfaceSize: surfaceSize,
      );
      // The store is opened while the app starts; a frame stands in for that.
      await tester.pump();
      await tester.enterText(find.byType(TextField), text);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      return h;
    }

    testWidgets('local rows say what they are and stay off the network', (
      tester,
    ) async {
      final h = await pumpField(tester);

      expect(h.photonAdapter.requests, isEmpty);
      expect(find.text('Vaduz'), findsOneWidget);
      expect(find.byIcon(Icons.domain_outlined), findsWidgets);
      expect(find.text(l10n.searchKindTown), findsOneWidget);
    });

    testWidgets('typing on keeps the rows under a thin bar until the next '
        'answer', (tester) async {
      await pumpField(tester);
      expect(find.text('Vaduz'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      await tester.enterText(find.byType(TextField), 'muhleholz');
      await tester.pump();
      expect(
        find.text('Vaduz'),
        findsOneWidget,
        reason: 'the last answer stays while the next one is looked for',
      );
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('Vaduz'), findsNothing);
      expect(find.text('Mühleholz'), findsWidgets);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('a village names its town, a POI its kind', (tester) async {
      await pumpField(tester, text: 'muhleholz');

      expect(
        find.text('${l10n.searchKindVillage} \u00b7 Vaduz'),
        findsOneWidget,
      );
      expect(
        find.text('${l10n.searchKindDrinkingWater} \u00b7 Mühleholz'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.water_drop_outlined), findsOneWidget);
    });

    testWidgets('a street row carries the signpost icon', (tester) async {
      await pumpField(tester, text: 'im muhl');

      expect(find.text('Im Mühleholz'), findsOneWidget);
      expect(
        find.text('${l10n.searchKindStreet} \u00b7 Vaduz'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.signpost_outlined), findsOneWidget);
    });

    testWidgets('a house number typed with the street shows up in the row', (
      tester,
    ) async {
      await pumpField(tester, text: 'stadtle 2');

      expect(find.text('Städtle 2'), findsOneWidget, reason: 'the address');
      expect(
        find.text('${l10n.searchKindStreet} \u00b7 Vaduz'),
        findsOneWidget,
      );

      await pumpField(tester, text: '2 stadtle');
      expect(
        find.text('2 Städtle'),
        findsOneWidget,
        reason: 'the number where the rider put it',
      );
    });

    testWidgets('a number between the known ones is marked approximate', (
      tester,
    ) async {
      await pumpField(tester, text: 'stadtle 4');

      expect(
        find.text('${l10n.searchKindStreet} \u00b7 \u2248 4 \u00b7 Vaduz'),
        findsOneWidget,
      );
    });

    testWidgets('a kind word lists the nearest ones, unnamed rows included', (
      tester,
    ) async {
      await pumpField(
        tester,
        text: 'drinking water',
        bias: const LatLng(47.1410, 9.5209),
        extraPois: const <GazPoi>[
          GazPoi.unnamed(30, 'drinking_water', 47.1415, 9.5209),
        ],
      );

      // The unnamed tap is the nearest and wears its kind as its name.
      final rows = tester
          .widgetList<ListTile>(find.byType(ListTile))
          .map((tile) => (tile.title! as Text).data)
          .toList();
      expect(rows.first, l10n.searchKindDrinkingWater);
      expect(rows[1], 'Brunnen Mühleholz');
      expect(find.byIcon(Icons.water_drop_outlined), findsNWidgets(2));
      expect(find.textContaining(RegExp(r'^5\d m')), findsOneWidget);
      expect(
        find.textContaining('${l10n.searchKindDrinkingWater} \u00b7 7'),
        findsOneWidget,
        reason: 'the named tap is some 760 m from the centre',
      );
    });

    testWidgets('a misspelling is corrected and the card says so', (
      tester,
    ) async {
      await pumpField(tester, text: 'vaduzz');

      expect(find.text(l10n.searchCorrectedTo('vaduz')), findsOneWidget);
      expect(find.text('Vaduz'), findsOneWidget);
    });

    testWidgets('a query that answers is never corrected', (tester) async {
      await pumpField(tester);

      expect(
        find.textContaining(l10n.searchCorrectedTo('').split('\u201c').first),
        findsNothing,
      );
    });

    testWidgets('the last row offers the online search and runs it', (
      tester,
    ) async {
      final h = await pumpField(tester);
      final online = find.text(l10n.searchOnlineFor('vaduz'));

      expect(online, findsOneWidget);
      expect(find.byIcon(Icons.travel_explore_outlined), findsOneWidget);

      await tester.tap(online);
      await tester.pumpAndSettle();

      expect(h.photonAdapter.requests, hasLength(1));
      expect(h.photonAdapter.lastUri.queryParameters['q'], 'vaduz');
      expect(find.text('Munich'), findsOneWidget);
      expect(online, findsNothing, reason: 'the results are online now');
    });

    testWidgets('nothing found still offers the online search', (tester) async {
      final h = await pumpField(tester, text: 'atlantis');

      expect(find.text(l10n.searchNoResults), findsOneWidget);
      expect(find.text(l10n.searchOnlineFor('atlantis')), findsOneWidget);
      expect(h.photonAdapter.requests, isEmpty);
    });

    testWidgets('without a geocoder there is no online row', (tester) async {
      await pumpField(tester, withGeocoder: false);

      expect(find.text('Vaduz'), findsOneWidget);
      expect(find.byIcon(Icons.travel_explore_outlined), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).enabled,
        isTrue,
        reason: 'the gazetteer alone is enough to search',
      );
    });

    testWidgets('a centre outside the downloaded area says so, asks where '
        'to search and sends nothing until asked; online, the results come '
        'under the notice', (tester) async {
      var taps = 0;
      final h = await pumpField(
        tester,
        text: 'munich',
        bias: outsideTheTile,
        onDownloadArea: () => taps++,
        // A small phone's width, where the notice has to fit in every
        // language.
        surfaceSize: const Size(360, 780),
      );
      expectNoClippedText(tester);

      final title = find.text(l10n.searchAreaNotDownloaded);
      expect(title, findsOneWidget);
      expect(find.text(l10n.searchAreaNotDownloadedHint), findsOneWidget);
      expect(find.text(l10n.searchInDownloaded), findsOneWidget);
      expect(
        h.photonAdapter.requests,
        isEmpty,
        reason: 'nothing leaves the phone before the rider says so',
      );

      await tester.tap(find.text(l10n.searchOnlineFor('munich')));
      await tester.pumpAndSettle();

      expect(h.photonAdapter.requests, hasLength(1));
      final caption = find.text(l10n.searchOnlineResults.toUpperCase());
      expect(caption, findsOneWidget);
      expect(find.text('Munich'), findsOneWidget);
      // The notice on top, then the caption, then the online rows.
      expect(
        tester.getTopLeft(title).dy,
        lessThan(tester.getTopLeft(caption).dy),
      );
      expect(
        tester.getTopLeft(caption).dy,
        lessThan(tester.getTopLeft(find.text('Munich')).dy),
      );
      // The downloaded areas stay a tap away.
      expect(find.text(l10n.searchShowOffline), findsOneWidget);

      await tester.tap(find.text(l10n.searchAreaDownload));
      await tester.pumpAndSettle();

      expect(taps, 1);
    });

    testWidgets('outside the downloaded area, the downloaded areas answer '
        'when picked', (tester) async {
      final h = await pumpField(
        tester,
        bias: outsideTheTile,
        onDownloadArea: () {},
        surfaceSize: const Size(360, 780),
      );
      await tester.tap(find.text(l10n.searchInDownloaded));
      await tester.pumpAndSettle();

      expect(find.text('Vaduz'), findsOneWidget);
      expect(find.text(l10n.searchAreaNotDownloaded), findsOneWidget);
      expect(h.photonAdapter.requests, isEmpty);
      expectNoClippedText(tester);
    });

    testWidgets('over a downloaded area there is no notice', (tester) async {
      await pumpField(tester, onDownloadArea: () {});

      expect(find.text('Vaduz'), findsOneWidget);
      expect(find.text(l10n.searchAreaNotDownloaded), findsNothing);
      expect(find.text(l10n.searchOnlineResults.toUpperCase()), findsNothing);
      expect(find.text(l10n.searchOnlineFor('vaduz')), findsOneWidget);
    });

    testWidgets('without a map centre the search asks where, without the '
        'notice', (tester) async {
      final h = await pumpField(
        tester,
        text: 'munich',
        bias: null,
        onDownloadArea: () {},
      );

      expect(find.text(l10n.searchAreaNotDownloaded), findsNothing);
      expect(find.text(l10n.searchOnlineFor('munich')), findsOneWidget);
      expect(find.text(l10n.searchInDownloaded), findsOneWidget);
      expect(h.photonAdapter.requests, isEmpty);

      await pickOnlineSearch(tester, 'munich');

      expect(h.photonAdapter.requests, hasLength(1));
      expect(find.text('Munich'), findsOneWidget);
      expect(find.text(l10n.searchAreaNotDownloaded), findsNothing);
    });

    testWidgets('a search that failed still says so and offers the download, '
        'above the error', (tester) async {
      var taps = 0;
      await pumpField(
        tester,
        text: 'munich',
        bias: outsideTheTile,
        photonBody: 'not json at all',
        onDownloadArea: () => taps++,
        surfaceSize: const Size(360, 780),
      );
      await tester.tap(find.text(l10n.searchOnlineFor('munich')));
      await tester.pumpAndSettle();

      final title = find.text(l10n.searchAreaNotDownloaded);
      expect(
        title,
        findsOneWidget,
        reason: 'no network is when the download matters most',
      );
      final error = find.text(l10n.searchFailed);
      expect(error, findsOneWidget);
      expect(
        tester.getTopLeft(title).dy,
        lessThan(tester.getTopLeft(error).dy),
      );
      expect(find.text(l10n.searchOnlineResults.toUpperCase()), findsNothing);

      await tester.tap(find.text(l10n.searchAreaDownload));
      await tester.pumpAndSettle();
      expect(taps, 1);
      // The results make way for the map, where the download shows.
      expect(title, findsNothing);
      expect(error, findsNothing);
    });

    testWidgets('the online results offer the way back to the local ones', (
      tester,
    ) async {
      final h = await pumpField(tester, onDownloadArea: () {});
      expect(find.text(l10n.searchShowOffline), findsNothing);

      await tester.tap(find.text(l10n.searchOnlineFor('vaduz')));
      await tester.pumpAndSettle();

      expect(h.photonAdapter.requests, hasLength(1));
      expect(find.text('Munich'), findsOneWidget);
      final back = find.text(l10n.searchShowOffline);
      expect(back, findsOneWidget);
      expect(find.byIcon(Icons.offline_pin_outlined), findsOneWidget);
      expect(find.text(l10n.searchAreaNotDownloaded), findsNothing);

      await tester.tap(back);
      await tester.pumpAndSettle();

      expect(find.text('Vaduz'), findsOneWidget);
      expect(find.text('Munich'), findsNothing);
      expect(find.text(l10n.searchOnlineFor('vaduz')), findsOneWidget);
      expect(
        h.photonAdapter.requests,
        hasLength(1),
        reason: 'the way back costs no request',
      );
    });

    testWidgets('an empty gazetteer directory asks before going online, with '
        'the notice and no downloaded areas to offer', (tester) async {
      final h = await pumpField(
        tester,
        empty: true,
        text: 'munich',
        onDownloadArea: () {},
      );

      expect(find.text(l10n.searchAreaNotDownloaded), findsOneWidget);
      expect(find.text(l10n.searchOnlineFor('munich')), findsOneWidget);
      expect(find.text(l10n.searchInDownloaded), findsNothing);
      expect(h.photonAdapter.requests, isEmpty);

      await pickOnlineSearch(tester, 'munich');

      expect(h.photonAdapter.requests, hasLength(1));
      expect(find.text('Munich'), findsOneWidget);
      expect(find.byIcon(Icons.place_outlined), findsWidgets);
      expect(find.byIcon(Icons.travel_explore_outlined), findsNothing);
    });
  });
}

/// Every kind the gazetteer can answer with, as the rows show it.
///
/// The table is the contract: a kind added to the store without an icon and a
/// label here is a row that says nothing, which is the bug this guards.
final _kinds =
    <({SearchKind kind, String? detail, IconData icon, String label})>[
      (
        kind: SearchKind.place,
        detail: 'city',
        icon: Icons.location_city_outlined,
        label: l10n.searchKindCity,
      ),
      (
        kind: SearchKind.place,
        detail: 'town',
        icon: Icons.domain_outlined,
        label: l10n.searchKindTown,
      ),
      (
        kind: SearchKind.place,
        detail: 'village',
        icon: Icons.cottage_outlined,
        label: l10n.searchKindVillage,
      ),
      (
        kind: SearchKind.place,
        detail: 'hamlet',
        icon: Icons.house_outlined,
        label: l10n.searchKindHamlet,
      ),
      (
        kind: SearchKind.place,
        detail: 'suburb',
        icon: Icons.maps_home_work_outlined,
        label: l10n.searchKindSuburb,
      ),
      (
        kind: SearchKind.place,
        detail: 'neighbourhood',
        icon: Icons.maps_home_work_outlined,
        label: l10n.searchKindNeighbourhood,
      ),
      (
        kind: SearchKind.place,
        detail: 'locality',
        icon: Icons.pin_drop_outlined,
        label: l10n.searchKindLocality,
      ),
      (
        kind: SearchKind.place,
        detail: 'island',
        icon: Icons.waves_outlined,
        label: l10n.searchKindIsland,
      ),
      (
        kind: SearchKind.street,
        detail: null,
        icon: Icons.signpost_outlined,
        label: l10n.searchKindStreet,
      ),
      (
        kind: SearchKind.poi,
        detail: 'drinking_water',
        icon: Icons.water_drop_outlined,
        label: l10n.searchKindDrinkingWater,
      ),
      (
        kind: SearchKind.poi,
        detail: 'toilets',
        icon: Icons.wc_outlined,
        label: l10n.searchKindToilets,
      ),
      (
        kind: SearchKind.poi,
        detail: 'bicycle_rental',
        icon: Icons.directions_bike_outlined,
        label: l10n.searchKindBikeRental,
      ),
      (
        kind: SearchKind.poi,
        detail: 'charging_station',
        icon: Icons.ev_station_outlined,
        label: l10n.searchKindCharging,
      ),
      (
        kind: SearchKind.poi,
        detail: 'pharmacy',
        icon: Icons.local_pharmacy_outlined,
        label: l10n.searchKindPharmacy,
      ),
      (
        kind: SearchKind.poi,
        detail: 'picnic_site',
        icon: Icons.deck_outlined,
        label: l10n.searchKindPicnicSite,
      ),
      (
        kind: SearchKind.poi,
        detail: 'bicycle_parking',
        icon: Icons.local_parking_outlined,
        label: l10n.searchKindBikeParking,
      ),
      (
        kind: SearchKind.poi,
        detail: 'cafe',
        icon: Icons.local_cafe_outlined,
        label: l10n.searchKindCafe,
      ),
      (
        kind: SearchKind.poi,
        detail: 'bicycle_repair_station',
        icon: Icons.build_outlined,
        label: l10n.searchKindBikeRepair,
      ),
      (
        kind: SearchKind.poi,
        detail: 'shelter',
        icon: Icons.house_siding_outlined,
        label: l10n.searchKindShelter,
      ),
      (
        kind: SearchKind.poi,
        detail: 'bicycle_shop',
        icon: Icons.pedal_bike_outlined,
        label: l10n.searchKindBikeShop,
      ),
      (
        kind: SearchKind.poi,
        detail: 'station',
        icon: Icons.train_outlined,
        label: l10n.searchKindStation,
      ),
      (
        kind: SearchKind.poi,
        detail: 'viewpoint',
        icon: Icons.landscape_outlined,
        label: l10n.searchKindViewpoint,
      ),
      (
        kind: SearchKind.poi,
        detail: 'peak',
        icon: Icons.terrain_outlined,
        label: l10n.searchKindPeak,
      ),
      (
        kind: SearchKind.poi,
        detail: 'park',
        icon: Icons.park_outlined,
        label: l10n.searchKindPark,
      ),
      (
        kind: SearchKind.poi,
        detail: 'attraction',
        icon: Icons.attractions_outlined,
        label: l10n.searchKindAttraction,
      ),
      (
        kind: SearchKind.poi,
        detail: 'museum',
        icon: Icons.museum_outlined,
        label: l10n.searchKindMuseum,
      ),
      (
        kind: SearchKind.poi,
        detail: 'historic',
        icon: Icons.account_balance_outlined,
        label: l10n.searchKindHistoric,
      ),
      (
        kind: SearchKind.poi,
        detail: 'place_of_worship',
        icon: Icons.church_outlined,
        label: l10n.searchKindWorship,
      ),
      (
        kind: SearchKind.poi,
        detail: 'hospital',
        icon: Icons.local_hospital_outlined,
        label: l10n.searchKindHospital,
      ),
      (
        kind: SearchKind.poi,
        detail: 'university',
        icon: Icons.school_outlined,
        label: l10n.searchKindUniversity,
      ),
      (
        kind: SearchKind.poi,
        detail: 'stadium',
        icon: Icons.stadium_outlined,
        label: l10n.searchKindStadium,
      ),
      (
        kind: SearchKind.poi,
        detail: 'mall',
        icon: Icons.local_mall_outlined,
        label: l10n.searchKindMall,
      ),
      (
        kind: SearchKind.poi,
        detail: 'airport',
        icon: Icons.flight_outlined,
        label: l10n.searchKindAirport,
      ),
      (
        kind: SearchKind.poi,
        detail: 'ferry_terminal',
        icon: Icons.directions_boat_outlined,
        label: l10n.searchKindFerryTerminal,
      ),
      (
        kind: SearchKind.poi,
        detail: 'tower',
        icon: Icons.cell_tower_outlined,
        label: l10n.searchKindTower,
      ),
      (
        kind: SearchKind.poi,
        detail: 'lighthouse',
        icon: Icons.lightbulb_outline,
        label: l10n.searchKindLighthouse,
      ),
      (
        kind: SearchKind.poi,
        detail: 'water',
        icon: Icons.water_outlined,
        label: l10n.searchKindWater,
      ),
      (
        kind: SearchKind.poi,
        detail: 'beach',
        icon: Icons.beach_access_outlined,
        label: l10n.searchKindBeach,
      ),
      (
        kind: SearchKind.poi,
        detail: 'nature_reserve',
        icon: Icons.forest_outlined,
        label: l10n.searchKindNatureReserve,
      ),
      (
        kind: SearchKind.poi,
        detail: 'building',
        icon: Icons.apartment_outlined,
        label: l10n.searchKindBuilding,
      ),
      (
        kind: SearchKind.poi,
        detail: 'mountain_pass',
        icon: Icons.hiking,
        label: l10n.searchKindMountainPass,
      ),
      (
        kind: SearchKind.poi,
        detail: 'camp_site',
        icon: Icons.holiday_village_outlined,
        label: l10n.searchKindCampSite,
      ),
      (
        kind: SearchKind.poi,
        detail: 'hotel',
        icon: Icons.hotel_outlined,
        label: l10n.searchKindHotel,
      ),
      (
        kind: SearchKind.poi,
        detail: 'hostel',
        icon: Icons.bed_outlined,
        label: l10n.searchKindHostel,
      ),
      (
        kind: SearchKind.poi,
        detail: 'alpine_hut',
        icon: Icons.cabin_outlined,
        label: l10n.searchKindAlpineHut,
      ),
      (
        kind: SearchKind.poi,
        detail: 'supermarket',
        icon: Icons.shopping_cart_outlined,
        label: l10n.searchKindSupermarket,
      ),
      (
        kind: SearchKind.poi,
        detail: 'bakery',
        icon: Icons.bakery_dining_outlined,
        label: l10n.searchKindBakery,
      ),
      // The fallbacks: a POI kind this build does not know, and no kind at all.
      (
        kind: SearchKind.poi,
        detail: 'graffiti_wall',
        icon: Icons.place_outlined,
        label: l10n.searchKindPlace,
      ),
      (
        kind: SearchKind.poi,
        detail: null,
        icon: Icons.place_outlined,
        label: l10n.searchKindPlace,
      ),
    ];

SearchResult _local(SearchKind kind, String? detail, {String? city}) =>
    SearchResult(
      name: 'Somewhere',
      position: const LatLng(47, 9.5),
      source: SearchSource.local,
      kind: kind,
      detail: detail,
      city: city,
    );

void _kindTable() {
  for (final row in _kinds) {
    final name = '${row.kind.name}/${row.detail ?? 'none'}';
    test('$name shows ${row.label}', () {
      final result = _local(row.kind, row.detail);
      expect(searchResultIcon(result), row.icon);
      expect(searchKindLabel(l10n, result), row.label);
      expect(localResultSubtitle(l10n, result), row.label);
      expect(
        localResultSubtitle(l10n, _local(row.kind, row.detail, city: 'Vaduz')),
        '${row.label} · Vaduz',
      );
    });
  }

  test('an unclassified local row keeps the neutral pin and no label', () {
    final result = _local(SearchKind.unknown, null);
    expect(searchResultIcon(result), Icons.place_outlined);
    expect(searchKindLabel(l10n, result), isEmpty);
    expect(
      localResultSubtitle(
        l10n,
        _local(SearchKind.unknown, null, city: 'Vaduz'),
      ),
      'Vaduz',
    );
  });

  test('a row with no name at all is titled by what it is', () {
    SearchResult unnamed(String? detail, {SearchKind kind = SearchKind.poi}) =>
        SearchResult(
          name: '',
          position: const LatLng(47, 9.5),
          source: SearchSource.local,
          kind: kind,
          detail: detail,
        );

    expect(
      searchResultTitle(l10n, unnamed('drinking_water')),
      l10n.searchKindDrinkingWater,
    );
    expect(
      searchResultTitle(l10n, unnamed('bicycle_parking')),
      l10n.searchKindBikeParking,
    );
    expect(
      searchResultTitle(l10n, unnamed(null, kind: SearchKind.unknown)),
      l10n.searchKindPlace,
      reason: 'a row that is nothing in particular still needs a title',
    );
    expect(
      searchResultTitle(l10n, _local(SearchKind.poi, 'drinking_water')),
      'Somewhere',
      reason: 'a name is never replaced',
    );
  });

  test('a row found by its kind says how far away it is', () {
    SearchResult tap({required double meters, String? city}) => SearchResult(
      name: '',
      position: const LatLng(47, 9.5),
      source: SearchSource.local,
      kind: SearchKind.poi,
      detail: 'drinking_water',
      city: city,
      distanceMeters: meters,
    );

    expect(
      localResultSubtitle(l10n, tap(meters: 350), units: UnitSystem.metric),
      testDistance(350),
    );
    expect(
      localResultSubtitle(l10n, tap(meters: 2400), units: UnitSystem.metric),
      testDistance(2400),
    );
    expect(
      localResultSubtitle(l10n, tap(meters: 120), units: UnitSystem.imperial),
      testDistance(120, system: UnitSystem.imperial),
    );
    expect(
      localResultSubtitle(l10n, tap(meters: 350), units: UnitSystem.imperial),
      testDistance(350, system: UnitSystem.imperial),
    );
    expect(
      localResultSubtitle(
        l10n,
        tap(meters: 350, city: 'Vaduz'),
        units: UnitSystem.metric,
      ),
      '${testDistance(350)} \u00b7 Vaduz',
    );
    expect(
      localResultSubtitle(l10n, tap(meters: 350)),
      '',
      reason:
          'a row the units are not known for keeps the distance to itself, '
          'and an unnamed row already wears its kind as its title',
    );
    expect(
      localResultSubtitle(
        l10n,
        _local(SearchKind.poi, 'cafe'),
        units: UnitSystem.metric,
      ),
      l10n.searchKindCafe,
      reason: 'a name match was not found by its distance',
    );
  });

  test('the keyword table maps every label the app can print', () {
    final table = localisedKindKeywords(l10n);

    expect(table[l10n.searchKindDrinkingWater.toLowerCase()], 'drinking_water');
    expect(table[l10n.searchKindToilets.toLowerCase()], 'toilets');
    expect(table[l10n.searchKindBikeRental.toLowerCase()], 'bicycle_rental');
    expect(table[l10n.searchKindCharging.toLowerCase()], 'charging_station');
    expect(table[l10n.searchKindPharmacy.toLowerCase()], 'pharmacy');
    expect(table[l10n.searchKindPicnicSite.toLowerCase()], 'picnic_site');
    expect(table[l10n.searchKindBikeParking.toLowerCase()], 'bicycle_parking');
    expect(
      table.containsKey(l10n.searchKindPlace.toLowerCase()),
      isFalse,
      reason: 'the fallback label names no kind',
    );
  });

  test('a house number sits between the kind and the place', () {
    SearchResult street({required String number, bool approximate = false}) =>
        SearchResult(
          name: 'West 42nd Street',
          position: const LatLng(40.76, -74),
          source: SearchSource.local,
          kind: SearchKind.street,
          city: 'Manhattan',
          houseNumber: number,
          approximate: approximate,
        );

    expect(
      localResultSubtitle(l10n, street(number: '400')),
      '${l10n.searchKindStreet} \u00b7 Manhattan',
      reason: 'the number is in the title',
    );
    expect(
      searchResultTitle(l10n, street(number: '400')),
      'West 42nd Street 400',
    );
    expect(
      searchResultTitle(l10n, street(number: '400'), numberFirst: true),
      '400 West 42nd Street',
    );
    expect(
      localResultSubtitle(l10n, street(number: '410', approximate: true)),
      '${l10n.searchKindStreet} \u00b7 \u2248 410 \u00b7 Manhattan',
      reason: 'an interpolated position says so',
    );
    expect(
      localResultSubtitle(
        l10n,
        SearchResult(
          name: 'Feldweg',
          position: const LatLng(47, 9.5),
          source: SearchSource.local,
          kind: SearchKind.street,
          houseNumber: '7',
        ),
      ),
      l10n.searchKindStreet,
      reason: 'the number is in the title, and nothing is left to separate',
    );
  });

  test('an online row keeps the neutral pin whatever its kind', () {
    for (final row in _kinds) {
      expect(
        searchResultIcon(
          SearchResult(
            name: 'Somewhere',
            position: const LatLng(47, 9.5),
            kind: row.kind,
            detail: row.detail,
          ),
        ),
        Icons.place_outlined,
        reason: '${row.kind.name}/${row.detail}',
      );
    }
  });
}
