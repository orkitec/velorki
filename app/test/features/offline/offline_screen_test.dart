import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:velorki/app/app_config.dart';
import 'package:velorki/app/platform_features.dart';
import 'package:velorki/core/db/database.dart';
import 'package:velorki/features/map/data/offline_regions_repository.dart';
import 'package:velorki/features/map/testing/testing.dart';
import 'package:velorki/features/offline/presentation/offline_screen.dart';
import 'package:velorki/features/routing_tiles/data/brouter_assets.dart';
import 'package:velorki/features/routing_tiles/data/brouter_storage.dart';
import 'package:velorki/features/routing_tiles/data/segments_manifest_service.dart';
import 'package:velorki/features/routing_tiles/domain/sha256.dart';
import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';

import '../../support/app.dart';
import '../map/support/offline_fakes.dart';
import '../routing_tiles/support/fake_segments.dart';

final Uint8List _body = Uint8List.fromList(
  utf8.encode(List<String>.generate(16, (i) => 'rd5-$i;').join()),
);

final Uint8List _gaz = Uint8List.fromList(utf8.encode('gazetteer-body'));

Map<String, Object?> _manifest({bool gazetteer = false}) => <String, Object?>{
  'formatVersion': '11.2',
  'tiles': <Object?>[
    <String, Object?>{
      'tile': 'E10_N45',
      'bytes': _body.length,
      'updatedAt': '2026-09-12T01:03:00Z',
      if (gazetteer)
        'gazetteer': <String, Object?>{
          'bytes': _gaz.length,
          'sha256': (Sha256()..add(_gaz)).hexDigest(),
          'updatedAt': '2026-10-02T18:53:15Z',
        },
    },
  ],
};

/// The map, the tile mirror and the region store, all faked.
class _Harness {
  _Harness({bool gazetteer = false})
    : adapter = FakeSegmentsAdapter((options) {
        if (options.uri.path.endsWith('manifest.json')) {
          return FakeSegmentsResponse.json(_manifest(gazetteer: gazetteer));
        }
        return FakeSegmentsResponse.bytes(
          options.uri.path.endsWith('.gaz') ? _gaz : _body,
        );
      }),
      db = VelorkiDatabase.memory(),
      storage = BrouterStorage(tempDir('velorki-offline')) {
    storage.segments.createSync(recursive: true);
    storage.profiles.createSync(recursive: true);
  }

  final VelorkiDatabase db;
  final BrouterStorage storage;
  final FakeOfflineMapApi api = FakeOfflineMapApi();
  final FakeSegmentsAdapter adapter;

  List<Override> get overrides => <Override>[
    velorkiDatabaseProvider.overrideWithValue(db),
    appConfigProvider.overrideWithValue(
      const AppConfig(segmentsUrl: 'https://mirror.test/segments4'),
    ),
    brouterStorageProvider.overrideWith((ref) async => storage),
    brouterProfilesProvider.overrideWith((ref) async => storage.profiles),
    segmentsDioProvider.overrideWithValue(segmentsDioWith(adapter)),
    offlineMapApiProvider.overrideWithValue(api),
  ];
}

Future<_Harness> _pump(
  WidgetTester tester, {
  FakeMapController? map,
  PlatformFeatures features = PlatformFeatures.device,
  bool gazetteer = false,
  Future<void> Function(_Harness harness)? seed,
}) async {
  final h = _Harness(gazetteer: gazetteer);
  addTearDown(h.db.close);
  await seed?.call(h);
  await tester.binding.setSurfaceSize(const Size(1080, 2000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        sharedPreferencesProvider.overrideWithValue(prefs),
        platformFeaturesProvider.overrideWithValue(features),
        ...h.overrides,
      ],
      child: testApp(home: OfflineScreen(mapController: map)),
    ),
  );
  await tester.pumpAndSettle();
  expectNoClippedText(tester);
  return h;
}

/// Lets the real downloads run: the tile through dio's fake adapter and the
/// region through the fake offline API, both on real async I/O.
///
/// With [until], up to six seconds of pumps that stop as soon as it holds:
/// real I/O takes longer on a loaded machine than a fixed count allows.
Future<void> _runDownloads(
  WidgetTester tester, {
  bool Function()? until,
}) async {
  if (until == null) {
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 20));
    }
    return;
  }
  // The download writes real files: what it needs is real time, which a
  // busy machine running the whole suite gives out slowly. Waited for by
  // the clock, not by a count of turns.
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!until() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}

FakeMapController _mapOverTyrol() => FakeMapController()
  ..visibleBounds = const BoundingBox(
    south: 46.0,
    west: 10.5,
    north: 47.0,
    east: 11.5,
  );

void main() {
  testWidgets('explains both kinds, their sources, and why the download is '
      'off without a map', (tester) async {
    await _pump(tester);

    expect(find.text(l10n.offlineTitle), findsOneWidget);
    expect(find.textContaining(l10n.offlineIntro), findsOneWidget);
    expect(find.textContaining(l10n.mapAttributionOpenFreeMap), findsOneWidget);
    expect(find.textContaining(l10n.offlineRoutingSource), findsOneWidget);
    expect(find.text(l10n.offlineMapsSummary(0, '')), findsOneWidget);
    expect(find.text(l10n.routingTilesTotal(0, '')), findsOneWidget);
    expect(find.text(l10n.plusManage), findsNWidgets(2));
    expect(find.textContaining(l10n.offlineNeedsMap), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text(l10n.offlineDownloadVisible),
        matching: find.byType(FilledButton),
      ),
    );
    expect(button.onPressed, isNull);
    await _unmount(tester);
  });

  testWidgets('one confirmation downloads the map and the routing tile', (
    tester,
  ) async {
    final h = await _pump(tester, map: _mapOverTyrol());

    await tester.tap(find.text(l10n.offlineDownloadVisible));
    await tester.pumpAndSettle();

    expect(find.text(l10n.offlineDownloadVisible), findsNWidgets(2));
    expect(find.textContaining(l10n.offlineDialogMap), findsOneWidget);
    expect(find.textContaining('E10_N45 ·'), findsOneWidget);
    expect(find.textContaining(l10n.routingTilesDataNotice), findsWidgets);

    await tester.tap(find.text(l10n.offlineDialogDownload));
    await _runDownloads(
      tester,
      until: () =>
          h.api.downloads.isNotEmpty &&
          h.storage.segments.listSync().isNotEmpty &&
          find
              .textContaining(l10n.routingTilesTotal(1, '').split(',').first)
              .evaluate()
              .isNotEmpty,
    );
    await tester.pumpAndSettle();

    expect(h.api.downloads, hasLength(1));
    expect(h.api.downloads.single.bounds.south, 46.0);
    expect(h.storage.segments.listSync().map((f) => f.path.split('/').last), [
      'E10_N45.rd5',
    ]);
    expect(
      find.textContaining(l10n.offlineMapsSummary(1, '').split(',').first),
      findsOneWidget,
    );
    expect(
      find.textContaining(l10n.routingTilesTotal(1, '').split(',').first),
      findsOneWidget,
    );
    await _unmount(tester);
  });

  testWidgets('in a browser only the routing data is offered and fetched', (
    tester,
  ) async {
    final h = await _pump(
      tester,
      map: _mapOverTyrol(),
      features: PlatformFeatures.browser,
    );

    expect(find.text(l10n.offlineMapsTitle), findsNothing);
    expect(find.text(l10n.offlineRoutingTitle), findsOneWidget);
    expect(find.text(l10n.plusManage), findsOneWidget);

    await tester.tap(find.text(l10n.offlineDownloadVisible));
    await tester.pumpAndSettle();
    expect(find.textContaining(l10n.offlineDialogMap), findsNothing);
    expect(find.textContaining('E10_N45 ·'), findsOneWidget);

    await tester.tap(find.text(l10n.offlineDialogDownload));
    await _runDownloads(
      tester,
      until: () =>
          h.storage.segments.listSync().isNotEmpty &&
          find
              .textContaining(l10n.routingTilesTotal(1, '').split(',').first)
              .evaluate()
              .isNotEmpty,
    );
    await tester.pumpAndSettle();

    expect(h.api.downloads, isEmpty);
    expect(h.storage.segments.listSync().map((f) => f.path.split('/').last), [
      'E10_N45.rd5',
    ]);
    await _unmount(tester);
  });

  testWidgets('a routing tile on the device gets the gazetteer it lacks', (
    tester,
  ) async {
    const tile = TileName(10, 45);
    final h = await _pump(
      tester,
      map: _mapOverTyrol(),
      gazetteer: true,
      seed: (h) async {
        File('${h.storage.segments.path}/${tile.fileName}')
            .writeAsStringSync('the-current-build');
        await h.db.routingTilesDao.markReady(
          tile.name,
          bytes: 17,
          updatedAt: DateTime.utc(2026, 9, 12, 1, 3),
          formatVersion: '11.2',
        );
      },
    );
    final gazetteer = File(
      '${h.storage.gazetteer.path}/${tile.gazetteerFileName}',
    );

    await tester.tap(find.text(l10n.offlineDownloadVisible));
    await tester.pumpAndSettle();
    expect(
      find.textContaining(l10n.offlineDialogRoutingPresent),
      findsOneWidget,
    );
    await tester.tap(find.text(l10n.offlineDialogDownload));
    await _runDownloads(
      tester,
      until: () => h.api.downloads.isNotEmpty && gazetteer.existsSync(),
    );
    await tester.pumpAndSettle();

    expect(gazetteer.readAsBytesSync(), _gaz);
    expect(
      h.adapter.requests.where((r) => r.uri.path.endsWith('.rd5')),
      isEmpty,
    );
    expect(
      File('${h.storage.segments.path}/${tile.fileName}').readAsStringSync(),
      'the-current-build',
    );
    await _unmount(tester);
  });

  testWidgets('cancelling the confirmation downloads nothing', (tester) async {
    final h = await _pump(tester, map: _mapOverTyrol());

    await tester.tap(find.text(l10n.offlineDownloadVisible));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.commonCancel));
    await _runDownloads(tester);

    expect(h.api.downloads, isEmpty);
    expect(h.storage.segments.listSync(), isEmpty);
    await _unmount(tester);
  });

  testWidgets('Manage opens the map areas and the routing tiles screens', (
    tester,
  ) async {
    await _pump(tester);

    await tester.tap(find.text(l10n.plusManage).first);
    await tester.pumpAndSettle();
    expect(find.text(l10n.mapOfflineRegionsTitle), findsOneWidget);
    await tapBack(tester);

    await tester.tap(find.text(l10n.plusManage).last);
    await tester.pumpAndSettle();
    expect(find.text(l10n.routingTilesTitle), findsOneWidget);
    await tapBack(tester);
    await _unmount(tester);
  });
}
