import 'dart:async';
import 'dart:math' show Point;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maplibre_gl/maplibre_gl.dart' as ml;
import 'package:velorki_geo/velorki_geo.dart';

import '../../../app/app_config.dart';
import '../../../app/shell_layout.dart';
import '../../recording/data/battery_saver.dart';
import '../application/map_drawn.dart';
import '../application/web_storage_notice.dart';
import '../../settings/data/appearance_controller.dart';
import '../data/cyclosm_tone.dart';
import '../data/map_preferences.dart';
import '../data/maplibre_map_controller.dart';
import '../data/position_provider.dart';
import '../data/weather_map_preferences.dart';
import '../domain/map_controller.dart';
import 'map_attribution.dart';
import 'map_chrome.dart';
import 'puck_ownership.dart';
import 'map_controls.dart';
import 'web_legal_chip.dart';

/// Used when the build passes no `VELORKI_MAP_STYLE_URL`, so a bare
/// `flutter run` still shows a map.
const String fallbackMapStyleUrl =
    'https://tiles.openfreemap.org/styles/liberty';

/// The dark-mode counterpart, used when `VELORKI_MAP_STYLE_URL_DARK` is empty.
const String fallbackMapStyleUrlDark =
    'https://tiles.openfreemap.org/styles/fiord';

/// OpenFreeMap's black style, the "Black" map look.
const String blackMapStyleUrl = 'https://tiles.openfreemap.org/styles/dark';

/// The background colour of the style [look] draws: what the map looks like
/// where it has nothing else to draw (OpenFreeMap's `background` layers).
///
/// Painted under the map's native view, so that while the phone turns —
/// iOS moves and resizes the native view a few frames after the rest of the
/// app — the part of the map's place the view has not reached yet looks
/// like map instead of a dark card. A configured style of another look
/// gets the colour of the look it stands in for.
Color mapBaseColorFor(MapLook look) => switch (look) {
  MapLook.night => const Color(0xFF45516E),
  MapLook.black => const Color(0xFF0C0C0C),
  MapLook.light || MapLook.auto => const Color(0xFFF8F4F0),
};

/// [look] with [MapLook.auto] turned into the look it actually is under
/// [brightness], so everything that depends on which map is on screen — the
/// style URL, the tone of the CyclOSM overlay — agrees on one answer.
MapLook resolveMapLook(MapLook look, Brightness brightness) =>
    look != MapLook.auto
    ? look
    : brightness == Brightness.dark
    ? MapLook.night
    : MapLook.light;

/// The style for [look] under [brightness]: the configured URLs, else
/// OpenFreeMap's.
String mapStyleUrlFor(
  AppConfig config,
  Brightness brightness, [
  MapLook look = MapLook.auto,
]) {
  final light = config.mapStyleUrl.isEmpty
      ? fallbackMapStyleUrl
      : config.mapStyleUrl;
  final night = config.mapStyleUrlDark.isEmpty
      ? fallbackMapStyleUrlDark
      : config.mapStyleUrlDark;
  return switch (resolveMapLook(look, brightness)) {
    MapLook.night => night,
    MapLook.black => blackMapStyleUrl,
    // `resolveMapLook` has already turned auto into one of the others.
    MapLook.light || MapLook.auto => light,
  };
}

/// Where the native (i) button goes: this far past the map's right edge,
/// out of view on any screen. An int: the web plugin reads the margins as
/// `int`, and in WebAssembly a double is not one.
const int _infoButtonOffscreen = -10000;

/// The map itself: a `MapLibreMap` platform view plus the adapter that turns
/// it into a [MapController].
///
/// The widget owns nothing about routes or waypoints. It hands the controller
/// to [onControllerReady] and the owning screen (the planner, the recorder)
/// drives it from there. [onControllerReady] fires again after a style
/// reload, because every layer we added is gone at that point and has to be
/// re-applied by the owner.
class MapView extends ConsumerStatefulWidget {
  const MapView({
    required this.onControllerReady,
    this.onControllerDisposed,
    this.rememberCamera = true,
    this.showAttribution = true,
    this.showControls = true,
    this.controlsPadding = const EdgeInsets.only(
      top: defaultMapControlsTop,
      right: 12,
    ),
    this.attributionPadding = const EdgeInsets.only(bottom: 6),
    this.showWebLegal,
    super.key,
  });

  /// Called once the style is loaded and the Velorki layers exist.
  final void Function(MapController controller) onControllerReady;

  /// Called when the map goes away, so owners can drop their reference.
  final VoidCallback? onControllerDisposed;

  /// Whether the camera is persisted and restored across app starts.
  final bool rememberCamera;

  /// Whether the OpenStreetMap attribution chip is drawn over the map.
  ///
  /// Both stores and the ODbL require the attribution to be visible on the
  /// map, so screens should leave this on unless they draw their own.
  final bool showAttribution;

  /// Whether the locate/overlay/zoom column is drawn over the map.
  final bool showControls;

  /// Inset of the control column from the top right corner.
  final EdgeInsets controlsPadding;

  /// Inset of the attribution chip from the bottom edge of the view, on top
  /// of the system's own inset there (the home indicator). It sits centred,
  /// under the floating navigation bar, at the same spot on every tab; on a
  /// phone with no gesture zone there, on the safe area's edge
  /// ([MapChromeInsets.attributionFloor]).
  final EdgeInsets attributionPadding;

  /// Whether the web planner's legal chip ([WebLegalChip]) and its note on
  /// what the browser stores are drawn with the attribution. On the web by
  /// default; tests set it.
  final bool? showWebLegal;

  @override
  ConsumerState<MapView> createState() => _MapViewState();
}

class _MapViewState extends ConsumerState<MapView> {
  ml.MapLibreMapController? _map;
  MaplibreMapControllerAdapter? _adapter;

  @override
  void dispose() {
    _adapter?.dispose();
    _adapter = null;
    _map = null;
    widget.onControllerDisposed?.call();
    super.dispose();
  }

  void _onMapCreated(ml.MapLibreMapController controller) {
    _map = controller;
  }

  /// Pushes a fix into the puck layers.
  ///
  /// Never moves the camera: the map only follows the rider when the locate
  /// button says so. Screens that own their own position source (the
  /// recorder) push on top of this; the last write wins and both agree.
  ///
  /// The GPS course is the only heading here. The phone's compass belongs to
  /// the screen that navigates: the planner and the library maps would be
  /// running the magnetometer for a cone nobody is riding behind.
  void _pushPosition(MapPosition? fix) {
    final adapter = _adapter;
    if (adapter == null || !mounted) return;
    // A screen that draws the puck itself is not written over: see
    // PuckOwnership.
    if (PuckOwnership.ownedBy(context)) return;
    unawaited(
      adapter.setPosition(
        fix?.position,
        accuracyM: fix?.accuracyM,
        headingDeg: fix?.headingDeg,
        speedMps: fix?.speedMps,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // An accent change without a brightness change keeps the style, so the
    // layers are recoloured in place; a brightness change swaps the style
    // and rebuilds the adapter from `_onStyleLoaded`.
    final adapter = _adapter;
    if (adapter == null) return;
    unawaited(adapter.setPalette(MapPalette.fromTheme(Theme.of(context))));
  }

  Future<void> _onStyleLoaded() async {
    final map = _map;
    if (map == null) return;
    _adapter?.dispose();
    final MaplibreMapControllerAdapter adapter;
    try {
      adapter = MaplibreMapControllerAdapter(
        map,
        cyclosmTileUrl: ref.read(effectiveConfigProvider).cyclosmTileUrl,
        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
        palette: MapPalette.fromTheme(Theme.of(context)),
        cyclosmTone: _readCyclosmTone(),
        weatherDark: _readMapLook() != MapLook.light,
        weatherOpacity: ref.read(weatherMapOpacityProvider),
      );
    } on StateError {
      // The style finished loading while the world around the map is being
      // torn down (a test's container disposed before its widgets); there
      // is nobody left to draw for.
      return;
    }
    _adapter = adapter;
    // Laid out before the style arrived: hand the size over now.
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) adapter.viewSize = box.size;
    await adapter.attachToStyle();
    if (!mounted) return;
    setState(() {});
    // The fresh style has none of our layers, so the owner re-applies what it
    // draws; the CyclOSM overlay comes back the same way, from the host that
    // holds the app-wide setting.
    widget.onControllerReady(adapter);
    // A fix that arrived before the style finished loading would otherwise
    // wait for the next one, which is up to five metres of riding away.
    final known = ref.read(devicePositionProvider).value;
    if (known != null) _pushPosition(known);
    MapDrawn.styles.value++;
  }

  /// The map look on screen right now, resolved.
  MapLook _readMapLook() {
    final appearance = ref.read(appearanceSettingProvider);
    final look =
        ref.read(appearanceOverrideProvider)?.mapLook ?? appearance.mapLook;
    return resolveMapLook(look, Theme.of(context).brightness);
  }

  /// How the CyclOSM overlay is painted for the map look and the overlay
  /// setting in force right now.
  RasterTone _readCyclosmTone() {
    final appearance = ref.read(appearanceSettingProvider);
    final look =
        ref.read(appearanceOverrideProvider)?.mapLook ?? appearance.mapLook;
    return cyclosmToneFor(
      resolveMapLook(look, Theme.of(context).brightness),
      appearance.overlayDark,
    );
  }

  void _onCameraIdle() {
    _adapter?.handleCameraIdle();
    if (!widget.rememberCamera) return;
    final position = _map?.cameraPosition;
    if (position == null) return;
    unawaited(
      ref
          .read(lastMapCameraProvider.notifier)
          .save(
            MapCamera(
              center: LatLng(
                position.target.latitude,
                position.target.longitude,
              ),
              zoom: position.zoom,
              bearing: position.bearing,
            ),
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Listening from build keeps the auto-dispose position stream alive for
    // as long as a map is on screen, and starts it again by itself once the
    // locate button has turned the permission into `granted` — the stream
    // provider watches the permission controller. It never prompts: the
    // controller only *checks* until something asks it to request.
    ref.listen<AsyncValue<MapPosition?>>(devicePositionProvider, (_, next) {
      // A loading or errored stream leaves the last fix on the map; only a
      // real `null` (permission gone) takes the puck away.
      if (next.hasValue) _pushPosition(next.value);
    });
    // The rain's and the clouds' opacity, live while its slider is dragged.
    ref.listen<WeatherOpacity>(weatherMapOpacityProvider, (_, next) {
      unawaited(_adapter?.setWeatherOpacity(next));
    });
    final config = ref.watch(effectiveConfigProvider);
    final appearance = ref.watch(appearanceSettingProvider);
    // The black style of a battery-saver ride wins over the rider's own look
    // for as long as that ride lasts.
    final look =
        ref.watch(appearanceOverrideProvider)?.mapLook ?? appearance.mapLook;
    final brightness = Theme.of(context).brightness;
    final styleUrl = mapStyleUrlFor(config, brightness, look);
    // A look change swaps the style, and the fresh adapter built from
    // `_onStyleLoaded` adds the overlay in the new tone; a change of the
    // overlay setting alone keeps the style, so the layer is re-painted here.
    // Both paths run through one call, which does nothing when the tone is
    // already the one on screen.
    final adapter = _adapter;
    if (adapter != null) {
      unawaited(
        adapter.setCyclosmTone(
          cyclosmToneFor(
            resolveMapLook(look, brightness),
            appearance.overlayDark,
          ),
        ),
      );
      unawaited(
        adapter.setWeatherDark(
          resolveMapLook(look, brightness) != MapLook.light,
        ),
      );
    }
    // Read, not watch: the initial camera must not rebuild the platform view
    // every time the camera is saved.
    final camera = widget.rememberCamera
        ? ref.read(lastMapCameraProvider)
        : defaultMapCamera;
    final chrome = MapChromeInsets.maybeOf(context);
    final chromeTop = chrome?.controlsTop;
    // The bottom of the view, whatever an owner removed from the padding:
    // the chip sits in the band under the bar, or, where the safe area is
    // not that band, where the owner's chrome puts it.
    final attributionBottom = mapAttributionBottom(
      context,
      gap: widget.attributionPadding.bottom,
    );

    // Under the native view, never over it: a box over the map would take
    // its touches; as its parent the map still gets every one first.
    final map = ColoredBox(
      color: mapBaseColorFor(resolveMapLook(look, brightness)),
      child: ml.MapLibreMap(
        styleString: styleUrl,
        // On Android the map draws into a TextureView. Drawn into the default
        // SurfaceView, Flutter falls back to a virtual display for the
        // platform view, and on some devices (a Pixel 3 XL on Android 12)
        // that path never composes a frame: the map shows once and then
        // neither moves nor reacts to touch.
        androidView: const ml.AndroidMapView(
          surface: ml.AndroidMapSurface.textureView,
        ),
        initialCameraPosition: ml.CameraPosition(
          target: ml.LatLng(camera.center.lat, camera.center.lon),
          zoom: camera.zoom,
          bearing: camera.bearing,
        ),
        // The adapter reads `cameraPosition` for `center`/`zoom`.
        trackCameraPosition: true,
        compassEnabled: false,
        logoEnabled: false,
        // maplibre_gl 0.27 has no switch for the native attribution (i)
        // button, and a clear tint would still leave it taking taps. Our
        // chip carries the (i) and the credits instead, so the native button
        // is pushed off the map's right edge by a negative margin, upright
        // and sideways alike (one bottom-right corner for both): both
        // platforms apply margins as they change (Android's
        // `setAttributionMargins`, iOS's `attributionButtonMargins`).
        attributionButtonPosition: ml.AttributionButtonPosition.bottomRight,
        attributionButtonMargins: const Point<num>(_infoButtonOffscreen, 0),
        rotateGesturesEnabled: true,
        tiltGesturesEnabled: false,
        // The map claims every touch that lands on it. Inside a scroll view
        // (the ride page) the list would otherwise win every vertical drag
        // and the map could neither pan nor zoom.
        gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
          Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
        },
        // The puck is drawn by our own layers from `devicePositionProvider`;
        // the native location component would ask for permission by itself.
        myLocationEnabled: false,
        // Everything on the map is a GeoJSON source with style layers; the
        // plugin's annotation managers would only add four layers nobody uses,
        // and their asynchronous set-up is what throws when the activity is
        // recreated under a map (MAP_NOT_READY from inside the plugin).
        annotationOrder: const <ml.AnnotationType>[],
        onMapCreated: _onMapCreated,
        onStyleLoadedCallback: () => unawaited(_onStyleLoaded()),
        onMapClick: (_, coordinates) => _adapter?.handleMapClick(coordinates),
        onMapLongClick: (_, coordinates) =>
            _adapter?.handleMapLongClick(coordinates),
        onCameraIdle: _onCameraIdle,
        onMapIdle: MapDrawn.idle,
      ),
    );

    // The shell's one column over the tab maps takes the place of the
    // map's own.
    final showControls =
        widget.showControls && !(chrome?.hoistedControls ?? false);
    if (!widget.showAttribution && !showControls) {
      return LayoutBuilder(
        builder: (context, constraints) {
          _adapter?.viewSize = constraints.biggest;
          return map;
        },
      );
    }
    final controlsPadding = chromeTop == null
        ? widget.controlsPadding
        : widget.controlsPadding.copyWith(top: chromeTop);

    return LayoutBuilder(
      builder: (context, constraints) {
        // The adapter measures a padded move against the view's own size.
        _adapter?.viewSize = constraints.biggest;
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            map,
            if (showControls)
              Positioned.fill(
                child: SafeArea(
                  // The owner animates `controlsTop` itself when its chrome
                  // changes with the tab; a plain padding follows it.
                  child: Padding(
                    padding: controlsPadding,
                    child: Align(
                      alignment: Alignment.topRight,
                      child: MapControls(controller: _adapter),
                    ),
                  ),
                ),
              ),
            if (widget.showAttribution)
              Positioned(
                left:
                    widget.attributionPadding.left +
                    (chrome?.attributionInsets.left ?? 0),
                right:
                    widget.attributionPadding.right +
                    (chrome?.attributionInsets.right ?? 0),
                bottom: attributionBottom,
                // A tap on it opens the credits, the weather layers' among
                // them while their layers are drawn.
                child: Center(
                  child: MapAttributionChip(
                    weatherCredits: _adapter?.weatherAttributions,
                  ),
                ),
              ),
            if (widget.showAttribution && (widget.showWebLegal ?? kIsWeb))
              ..._webLegal(constraints, attributionBottom),
          ],
        );
      },
    );
  }

  /// The legal chip at the right end of the attribution's band, and the
  /// note on the browser's storage above it while it is shown. In a window
  /// narrower than a tablet's the chip stands over the credit instead of
  /// beside it, so the two never overlap.
  ///
  /// Upright with the bar at the bottom, the tab's sheet and the bar cover
  /// that band: there the header's menu holds the imprint and the way back
  /// to the note (web/site_header.mjs), and the shell shows the note over
  /// its bar ([WebStorageNoticeOverBar]).
  List<Widget> _webLegal(BoxConstraints constraints, double bottom) {
    if (ShellLayout.of(context) == ShellLayout.bottomBar) return const [];
    final chrome = MapChromeInsets.maybeOf(context);
    final left =
        widget.attributionPadding.left + (chrome?.attributionInsets.left ?? 0);
    final right =
        widget.attributionPadding.right +
        (chrome?.attributionInsets.right ?? 0);
    final stacked = constraints.maxWidth < 600;
    final chipBottom = stacked ? bottom + 36 : bottom;
    return <Widget>[
      Positioned(
        right: right + 8,
        bottom: chipBottom,
        child: const WebLegalChip(),
      ),
      if (ref.watch(webStorageNoticeProvider))
        Positioned(
          left: left + 8,
          right: right + 8,
          bottom: chipBottom + 40,
          child: const Center(child: WebStorageNoticeCard()),
        ),
    ];
  }
}
