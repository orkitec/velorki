import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:velorki/app/app_config.dart';
import 'package:velorki/core/db/database.dart';
import 'package:velorki/features/map/testing/testing.dart';
import 'package:velorki/features/routing_tiles/data/brouter_assets.dart';
import 'package:velorki/features/routing_tiles/data/brouter_storage.dart';
import 'package:velorki/features/routing_tiles/data/rd5_format_support.dart';
import 'package:velorki/features/routing_tiles/data/segments_manifest_service.dart';
import 'package:velorki/features/routing_tiles/domain/rd5_format.dart';
import 'package:velorki/features/routing_tiles/domain/sha256.dart';
import 'package:velorki/features/routing_tiles/presentation/routing_tiles_screen.dart';
import 'package:velorki_brouter/velorki_brouter.dart';
import 'package:velorki_geo/velorki_geo.dart';

import '../../support/app.dart';
import 'support/fake_segments.dart';

const TileName _tile = TileName(10, 45);
final Uint8List _body = Uint8List.fromList(
  utf8.encode(List<String>.generate(16, (i) => 'rd5-$i;').join()),
);

final Uint8List _gaz = Uint8List.fromList(utf8.encode('gazetteer-body'));

Map<String, Object?> _manifest({
  bool gazetteer = false,
  String? contentSha256,
  String? gazetteerContentSha256,
}) => <String, Object?>{
  'formatVersion': '11.2',
  'tiles': <Object?>[
    <String, Object?>{
      'tile': 'E10_N45',
      'bytes': _body.length,
      'updatedAt': '2026-09-12T01:03:00Z',
      'contentSha256': ?contentSha256,
      if (gazetteer)
        'gazetteer': <String, Object?>{
          'contentSha256': ?gazetteerContentSha256,
          'bytes': _gaz.length,
          'sha256': (Sha256()..add(_gaz)).hexDigest(),
          'updatedAt': '2026-10-02T18:53:15Z',
        },
    },
    <String, Object?>{
      'tile': 'E5_N45',
      'bytes': 4096,
      'updatedAt': '2026-09-12T01:03:00Z',
    },
  ],
};

/// Everything the screen needs: an in-memory database, a temporary storage
/// directory and a mirror that answers from memory.
class TilesHarness {
  /// Wires the fakes together; with [gazetteer] the mirror offers one for
  /// `E10_N45`.
  TilesHarness({
    bool gazetteer = false,
    String? contentSha256,
    String? gazetteerContentSha256,
  }) : adapter = FakeSegmentsAdapter((options) {
         if (options.uri.path.endsWith('manifest.json')) {
           return FakeSegmentsResponse.json(
             _manifest(
               gazetteer: gazetteer,
               contentSha256: contentSha256,
               gazetteerContentSha256: gazetteerContentSha256,
             ),
           );
         }
         return FakeSegmentsResponse.bytes(
           options.uri.path.endsWith('.gaz') ? _gaz : _body,
         );
       }),
       db = VelorkiDatabase.memory(),
       storage = BrouterStorage(tempDir('velorki-screen')) {
    storage.segments.createSync(recursive: true);
    storage.gazetteer.createSync(recursive: true);
    storage.profiles.createSync(recursive: true);
  }

  /// The in-memory database behind the tile table.
  final VelorkiDatabase db;

  /// The temporary `<appSupport>/brouter` stand-in.
  final BrouterStorage storage;

  /// The mirror, serving the manifest, one tile and its gazetteer.
  final FakeSegmentsAdapter adapter;

  /// The overrides to hand to a `ProviderScope`.
  List<Override> get overrides => <Override>[
    velorkiDatabaseProvider.overrideWithValue(db),
    appConfigProvider.overrideWithValue(
      const AppConfig(segmentsUrl: 'https://mirror.test/segments4'),
    ),
    brouterStorageProvider.overrideWith((ref) async => storage),
    brouterProfilesProvider.overrideWith((ref) async => storage.profiles),
    segmentsDioProvider.overrideWithValue(segmentsDioWith(adapter)),
  ];

  /// Where [tile] ends up on disk.
  File tileFile(TileName tile) =>
      File('${storage.segments.path}/${tile.fileName}');

  /// Where [tile]'s gazetteer ends up on disk.
  File gazetteerFile(TileName tile) =>
      File('${storage.gazetteer.path}/${tile.gazetteerFileName}');

  /// Puts [tile] on the device as an earlier build than the manifest's.
  ///
  /// The manifest is dated 12 September, so a tile written with [updatedAt]
  /// before that is what the weekly check would have marked `stale`.
  Future<void> seedTile(
    TileName tile, {
    String body = 'an-older-build',
    DateTime? updatedAt,
    String? contentSha256,
    String? gazetteerContentSha256,
    bool withGazetteer = false,
  }) async {
    tileFile(tile).writeAsStringSync(body);
    if (withGazetteer) gazetteerFile(tile).writeAsStringSync('an-older-gaz');
    await db.routingTilesDao.markReady(
      tile.name,
      bytes: body.length,
      updatedAt: updatedAt ?? DateTime.utc(2026, 9, 1),
      formatVersion: '11.2',
      contentSha256: Value(contentSha256),
      gazetteerContentSha256: Value(gazetteerContentSha256),
    );
  }
}

Future<TilesHarness> pumpTiles(
  WidgetTester tester, {
  FakeMapController? map,
  List<TileName> preselected = const <TileName>[],
  List<Override> extraOverrides = const <Override>[],
  Future<void> Function(TilesHarness harness)? seed,
  bool gazetteer = false,
  String? contentSha256,
  String? gazetteerContentSha256,
}) async {
  final harness = TilesHarness(
    gazetteer: gazetteer,
    contentSha256: contentSha256,
    gazetteerContentSha256: gazetteerContentSha256,
  );
  addTearDown(harness.db.close);
  await seed?.call(harness);
  await tester.binding.setSurfaceSize(const Size(1080, 2000));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await SharedPreferences.getInstance();

  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        sharedPreferencesProvider.overrideWithValue(prefs),
        ...harness.overrides,
        ...extraOverrides,
      ],
      child: testApp(
        home: RoutingTilesScreen(mapController: map, preselected: preselected),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expectNoClippedText(tester);
  return harness;
}

/// Lets the download queue run.
///
/// Writing a tile is real file I/O, and real I/O does not progress inside the
/// fake-async zone a widget test runs in; `runAsync` hands the event loop back
/// for a moment between the frames.
Future<void> runDownloads(WidgetTester tester, {bool Function()? until}) async {
  // With [until], up to six seconds of pumps that stop as soon as it holds:
  // the fake server and the real file system take longer on a loaded
  // machine than a fixed count of pumps allows for.
  final limit = until == null ? 60 : 300;
  for (var i = 0; i < limit; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 20));
    if (until != null && until()) return;
  }
}

/// Unmounts the tree and lets drift's zero-duration teardown timer fire, the
/// way `test/features/planner/support/pump.dart` does.
Future<void> unmountTiles(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}

void main() {
  testWidgets('without a map it explains why the area cannot be downloaded', (
    tester,
  ) async {
    await pumpTiles(tester);

    expect(find.text(l10n.routingTilesTitle), findsOneWidget);
    expect(
      find.textContaining(l10n.routingTilesSearchHint),
      findsOneWidget,
      reason: 'a downloaded region brings the offline search with it',
    );
    expect(find.textContaining(l10n.routingTilesEmpty), findsOneWidget);
    expect(find.text(l10n.routingTilesTotal(0, '')), findsOneWidget);
    expect(find.textContaining(l10n.routingTilesNeedsMap), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text(l10n.routingTilesVisibleArea),
        matching: find.byType(FilledButton),
      ),
    );
    expect(button.onPressed, isNull);
    await unmountTiles(tester);
  });

  testWidgets('the visible area is offered with its size and downloaded', (
    tester,
  ) async {
    final map = FakeMapController()
      ..visibleBounds = const BoundingBox(
        south: 46.0,
        west: 10.5,
        north: 47.0,
        east: 11.5,
      );
    final harness = await pumpTiles(tester, map: map);

    await tester.tap(find.text(l10n.routingTilesVisibleArea));
    await tester.pumpAndSettle();

    // One tile covers the whole visible box, and the manifest knows its size.
    expect(find.textContaining('E10_N45 ·'), findsOneWidget);
    expect(find.textContaining(l10n.routingTilesDataNotice), findsWidgets);
    await tester.tap(
      find.textContaining(
        l10n.routingTilesDownloadCount(1, '').split('(').first.trim(),
      ),
    );
    await tester.pump();
    await runDownloads(
      tester,
      until: () =>
          harness.tileFile(_tile).existsSync() &&
          find
              .textContaining(l10n.routingTilesStateReady)
              .evaluate()
              .isNotEmpty,
    );

    expect(harness.tileFile(_tile).existsSync(), isTrue);
    expect(find.text('E10_N45'), findsOneWidget);
    expect(find.textContaining(l10n.routingTilesStateReady), findsOneWidget);
    expect(
      find.text(l10n.routingTilesTotal(1, '${_body.length} B')),
      findsOneWidget,
    );
    await unmountTiles(tester);
  });

  testWidgets('a route hands its missing tiles in and they are offered', (
    tester,
  ) async {
    await pumpTiles(tester, preselected: const <TileName>[TileName(5, 45)]);

    expect(find.text(l10n.routingTilesRouteTitle), findsOneWidget);
    expect(find.text('E5_N45'), findsOneWidget);
    expect(
      find.text(l10n.routingTilesDownloadCount(1, '4.0 kB')),
      findsOneWidget,
    );
    await unmountTiles(tester);
  });

  testWidgets('a downloaded tile can be deleted again', (tester) async {
    final map = FakeMapController()
      ..visibleBounds = const BoundingBox(
        south: 46.0,
        west: 10.5,
        north: 47.0,
        east: 11.5,
      );
    final harness = await pumpTiles(tester, map: map);
    await tester.tap(find.text(l10n.routingTilesVisibleArea));
    await tester.pumpAndSettle();
    await tester.tap(
      find.textContaining(
        l10n.routingTilesDownloadCount(1, '').split('(').first.trim(),
      ),
    );
    await tester.pump();
    await runDownloads(
      tester,
      until: () =>
          harness.tileFile(_tile).existsSync() &&
          find.byIcon(Icons.delete_outline).evaluate().isNotEmpty,
    );
    expect(harness.tileFile(_tile).existsSync(), isTrue);

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    expect(find.text(l10n.routingTilesDeleteTitle('E10_N45')), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, l10n.commonDelete));
    await tester.pump();
    await runDownloads(
      tester,
      until: () =>
          !harness.tileFile(_tile).existsSync() &&
          find.text(l10n.routingTilesTotal(0, '')).evaluate().isNotEmpty,
    );

    expect(harness.tileFile(_tile).existsSync(), isFalse);
    expect(find.text(l10n.routingTilesTotal(0, '')), findsOneWidget);
    await unmountTiles(tester);
  });

  testWidgets('the update of a stale tile downloads the newer build', (
    tester,
  ) async {
    final harness = await pumpTiles(
      tester,
      seed: (harness) => harness.seedTile(_tile),
    );

    // The manifest is newer than the copy on the device, so the row says so.
    expect(find.textContaining(l10n.routingTilesStateStale), findsOneWidget);
    expect(find.text(l10n.routingTilesUpdate), findsOneWidget);

    await tester.tap(find.text(l10n.routingTilesUpdate));
    await tester.pumpAndSettle();

    // The update offers the download rather than saying the tile is there.
    expect(find.textContaining(l10n.routingTilesUpToDate), findsNothing);
    expect(find.textContaining(l10n.routingTilesAllInView), findsNothing);
    expect(find.textContaining('E10_N45 ·'), findsOneWidget);
    await tester.tap(
      find.textContaining(
        l10n.routingTilesDownloadCount(1, '').split('(').first.trim(),
      ),
    );
    await tester.pump();
    await runDownloads(
      tester,
      until: () => find
          .textContaining(l10n.routingTilesStateReady)
          .evaluate()
          .isNotEmpty,
    );

    expect(harness.tileFile(_tile).readAsBytesSync(), _body);
    expect(
      harness.adapter.requests.map((r) => r.uri.path),
      contains(endsWith('E10_N45.rd5')),
    );
    expect(find.textContaining(l10n.routingTilesStateReady), findsOneWidget);
    expect(find.textContaining(l10n.routingTilesStateStale), findsNothing);
    expect(find.text(l10n.routingTilesUpdate), findsNothing);
    await unmountTiles(tester);
  });

  testWidgets('a rebuilt mirror tile with the same content is no update', (
    tester,
  ) async {
    // The mirror's build is newer than the copy's, as it is every month.
    final harness = await pumpTiles(
      tester,
      contentSha256: 'aa',
      seed: (harness) => harness.seedTile(_tile, contentSha256: 'aa'),
    );

    expect(find.textContaining(l10n.routingTilesStateReady), findsOneWidget);
    expect(find.textContaining(l10n.routingTilesStateStale), findsNothing);
    expect(find.text(l10n.routingTilesUpdate), findsNothing);
    expect(harness.tileFile(_tile).readAsStringSync(), 'an-older-build');
    await unmountTiles(tester);
  });

  testWidgets('a tile whose content differs from the mirror\'s is stale', (
    tester,
  ) async {
    await pumpTiles(
      tester,
      contentSha256: 'bb',
      seed: (harness) => harness.seedTile(
        _tile,
        contentSha256: 'aa',
        // As new as the mirror: only the digest says it changed.
        updatedAt: DateTime.utc(2026, 9, 12, 1, 3),
      ),
    );

    expect(find.textContaining(l10n.routingTilesStateStale), findsOneWidget);
    expect(find.text(l10n.routingTilesUpdate), findsOneWidget);
    await unmountTiles(tester);
  });

  testWidgets('a changed gazetteer alone is updated without the tile', (
    tester,
  ) async {
    final harness = await pumpTiles(
      tester,
      gazetteer: true,
      contentSha256: 'aa',
      gazetteerContentSha256: 'g2',
      seed: (harness) => harness.seedTile(
        _tile,
        contentSha256: 'aa',
        gazetteerContentSha256: 'g1',
        withGazetteer: true,
      ),
    );

    expect(find.textContaining(l10n.routingTilesStateStale), findsOneWidget);
    await tester.tap(find.text(l10n.routingTilesUpdate));
    await tester.pump();
    await runDownloads(
      tester,
      until: () => find
          .textContaining(l10n.routingTilesStateReady)
          .evaluate()
          .isNotEmpty,
    );

    // No dialog for a few megabytes, and the rd5 is left alone.
    expect(
      harness.adapter.requests.map((r) => r.uri.path.split('/').last),
      isNot(contains('E10_N45.rd5')),
    );
    expect(harness.gazetteerFile(_tile).readAsBytesSync(), _gaz);
    expect(harness.tileFile(_tile).readAsStringSync(), 'an-older-build');
    expect(find.text(l10n.routingTilesUpdate), findsNothing);
    final row = await harness.db.routingTilesDao.tileByName('E10_N45');
    expect(row!.gazetteerContentSha256, 'g2');
    expect(row.contentSha256, 'aa');
    await unmountTiles(tester);
  });

  testWidgets('a tile as new as the mirror offers no update at all', (
    tester,
  ) async {
    final map = FakeMapController()
      ..visibleBounds = const BoundingBox(
        south: 46.0,
        west: 10.5,
        north: 47.0,
        east: 11.5,
      );
    final harness = await pumpTiles(
      tester,
      map: map,
      seed: (harness) =>
          harness.seedTile(_tile, updatedAt: DateTime.utc(2026, 9, 12, 1, 3)),
    );

    expect(find.textContaining(l10n.routingTilesStateReady), findsOneWidget);
    expect(find.text(l10n.routingTilesUpdate), findsNothing);

    // And the visible area is still satisfied by what is on the device.
    await tester.tap(find.text(l10n.routingTilesVisibleArea));
    await tester.pumpAndSettle();

    expect(find.textContaining(l10n.routingTilesAllInView), findsOneWidget);
    expect(
      harness.adapter.requests.where((r) => r.uri.path.endsWith('.rd5')),
      isEmpty,
    );
    await unmountTiles(tester);
  });

  testWidgets('the visible area leaves a stale tile alone', (tester) async {
    final map = FakeMapController()
      ..visibleBounds = const BoundingBox(
        south: 46.0,
        west: 10.5,
        north: 47.0,
        east: 11.5,
      );
    final harness = await pumpTiles(
      tester,
      map: map,
      seed: (harness) => harness.seedTile(_tile),
    );

    await tester.tap(find.text(l10n.routingTilesVisibleArea));
    await tester.pumpAndSettle();

    expect(
      find.textContaining(l10n.routingTilesAllInView),
      findsOneWidget,
      reason: 'the area download is for tiles that are missing',
    );
    expect(
      harness.adapter.requests.where((r) => r.uri.path.endsWith('.rd5')),
      isEmpty,
    );
    expect(find.text(l10n.routingTilesUpdate), findsOneWidget);
    await unmountTiles(tester);
  });

  testWidgets('the visible area fetches the gazetteer a tile there lacks', (
    tester,
  ) async {
    final map = FakeMapController()
      ..visibleBounds = const BoundingBox(
        south: 46.0,
        west: 10.5,
        north: 47.0,
        east: 11.5,
      );
    final harness = await pumpTiles(
      tester,
      map: map,
      gazetteer: true,
      seed: (harness) => harness.seedTile(
        _tile,
        body: 'the-current-build',
        updatedAt: DateTime.utc(2026, 9, 12, 1, 3),
      ),
    );

    await tester.tap(find.text(l10n.routingTilesVisibleArea));
    await tester.pump();
    await runDownloads(
      tester,
      until: () =>
          harness.gazetteerFile(_tile).existsSync() &&
          find
              .textContaining(l10n.routingTilesStateReady)
              .evaluate()
              .isNotEmpty,
    );

    expect(
      find.textContaining(l10n.routingTilesAllInView),
      findsOneWidget,
      reason: 'the tile is there; its search index needs no dialog',
    );
    expect(harness.gazetteerFile(_tile).readAsBytesSync(), _gaz);
    expect(
      harness.adapter.requests.where((r) => r.uri.path.endsWith('.rd5')),
      isEmpty,
    );
    expect(harness.tileFile(_tile).readAsStringSync(), 'the-current-build');
    expect(find.textContaining(l10n.routingTilesStateReady), findsOneWidget);
    await unmountTiles(tester);
  });

  testWidgets('the visible area leaves a gazetteer that is there alone', (
    tester,
  ) async {
    final map = FakeMapController()
      ..visibleBounds = const BoundingBox(
        south: 46.0,
        west: 10.5,
        north: 47.0,
        east: 11.5,
      );
    final harness = await pumpTiles(
      tester,
      map: map,
      gazetteer: true,
      seed: (harness) async {
        await harness.seedTile(
          _tile,
          updatedAt: DateTime.utc(2026, 9, 12, 1, 3),
        );
        harness.gazetteerFile(_tile)
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(_gaz);
      },
    );

    await tester.tap(find.text(l10n.routingTilesVisibleArea));
    await tester.pumpAndSettle();
    await runDownloads(tester);

    expect(find.textContaining(l10n.routingTilesAllInView), findsOneWidget);
    expect(
      harness.adapter.requests.where(
        (r) => !r.uri.path.endsWith('manifest.json'),
      ),
      isEmpty,
    );
    await unmountTiles(tester);
  });

  testWidgets('an unreachable mirror is reported with a retry', (tester) async {
    final harness = TilesHarness();
    addTearDown(harness.db.close);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          sharedPreferencesProvider.overrideWithValue(prefs),
          velorkiDatabaseProvider.overrideWithValue(harness.db),
          appConfigProvider.overrideWithValue(
            const AppConfig(segmentsUrl: 'https://mirror.test/segments4'),
          ),
          brouterStorageProvider.overrideWith((ref) async => harness.storage),
          brouterProfilesProvider.overrideWith(
            (ref) async => harness.storage.profiles,
          ),
          segmentsManifestServiceProvider.overrideWithValue(
            SegmentsManifestService(
              dio: segmentsDioWith(
                FakeSegmentsAdapter(
                  (_) => FakeSegmentsResponse.text('nope', status: 500),
                ),
              ),
              segmentsUrl: 'https://mirror.test/segments4',
            ),
          ),
        ],
        child: testApp(home: const RoutingTilesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining(l10n.routingTilesManifestFailed('').trim()),
      findsOneWidget,
    );
    expect(find.text(l10n.assistantRetry), findsOneWidget);
    await unmountTiles(tester);
  });

  testWidgets('a tile in a newer format asks for an app update instead', (
    tester,
  ) async {
    final map = FakeMapController()
      ..visibleBounds = const BoundingBox(
        south: 46.0,
        west: 10.5,
        north: 47.0,
        east: 11.5,
      );
    // The mirror's manifest says 11.2; this build reads up to 11.1.
    final harness = await pumpTiles(
      tester,
      map: map,
      extraOverrides: <Override>[
        supportedRd5FormatProvider.overrideWith(
          (ref) async => const Rd5Format(11, 1),
        ),
      ],
    );

    await tester.tap(find.text(l10n.routingTilesVisibleArea));
    await tester.pumpAndSettle();

    expect(find.text(l10n.routingTilesNeedsAppTitle), findsOneWidget);
    expect(find.text('E10_N45'), findsWidgets);
    expect(
      find.textContaining(l10n.routingTilesNeedsAppBody('11.2', '11.1')),
      findsOneWidget,
    );
    expect(find.text(l10n.routingTilesOpenStore), findsNothing);
    expect(find.text(l10n.recordingBatteryLater), findsOneWidget);

    await tester.tap(find.text(l10n.recordingBatteryLater));
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        l10n.routingTilesDownloadCount(1, '').split('(').first.trim(),
      ),
      findsNothing,
    );
    expect(
      harness.adapter.requests.where((r) => r.uri.path.endsWith('.rd5')),
      isEmpty,
    );
    await unmountTiles(tester);
  });
}
