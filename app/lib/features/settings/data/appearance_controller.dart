import 'package:material_ui/material_ui.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../app/app_config.dart';
import '../../../app/shell_layout.dart';
import '../../../app/theme.dart';
import '../../map/domain/weather_map.dart';

export '../../map/domain/weather_map.dart' show RadarStyle;

part 'appearance_controller.g.dart';

const String _prefsThemeMode = 'appearance.mode';
const String _prefsAccent = 'appearance.accent';
const String _prefsMapLook = 'appearance.map';
const String _prefsOverlayDark = 'appearance.overlay_dark';
const String _prefsBarStyle = 'appearance.bar';
const String _prefsRadarStyle = 'map.weather.radar_style';
const String _prefsColumnSide = 'appearance.column_side';

/// Which map style is drawn, independently of the app theme.
enum MapLook {
  /// The light map in light mode, the night map in dark mode.
  auto,

  /// Always the light map.
  light,

  /// Always the blue-grey night map.
  night,

  /// Always the black map.
  black;

  /// The look named [name], or [auto] when the name is unknown.
  static MapLook fromName(String? name) =>
      MapLook.values.firstWhere((l) => l.name == name, orElse: () => auto);
}

/// What the CyclOSM cycling overlay does on the night and the black map.
///
/// The overlay is one set of raster tiles drawn for a light background, so on
/// a dark map it has to be treated. Riders disagree about how: inverting reads
/// as a dark map but turns the colours around, dimming keeps the colours as
/// CyclOSM drew them. The light map is never touched.
enum OverlayDarkMode {
  /// Inverted and hue-corrected, so the overlay reads as part of a dark map.
  inverted,

  /// Darkened and desaturated, keeping CyclOSM's own colours.
  dimmed,

  /// Drawn as it comes, bright on a dark map.
  unchanged;

  /// The mode named [name], or [inverted] when the name is unknown.
  static OverlayDarkMode fromName(String? name) => OverlayDarkMode.values
      .firstWhere((m) => m.name == name, orElse: () => inverted);
}

/// What the rider chose under Settings → Appearance.
@immutable
class Appearance {
  /// Creates the choice.
  const Appearance({
    this.mode = ThemeMode.system,
    this.accent = AccentPreset.volt,
    this.mapLook = MapLook.auto,
    this.overlayDark = OverlayDarkMode.inverted,
    this.barStyle = BarStyle.clear,
    this.radarStyle = RadarStyle.soft,
    this.columnSide = WideColumnSide.left,
  });

  /// Light, dark or whatever the system says.
  final ThemeMode mode;

  /// The accent colour.
  final AccentPreset accent;

  /// The map style.
  final MapLook mapLook;

  /// How the cycling overlay is treated on the dark map styles.
  final OverlayDarkMode overlayDark;

  /// How see-through the floating bar and the chrome over the map are.
  final BarStyle barStyle;

  /// How the rain radar on the map is drawn.
  final RadarStyle radarStyle;

  /// Where the column stands in a wide window.
  final WideColumnSide columnSide;

  /// A copy with the given fields replaced.
  Appearance copyWith({
    ThemeMode? mode,
    AccentPreset? accent,
    MapLook? mapLook,
    OverlayDarkMode? overlayDark,
    BarStyle? barStyle,
    RadarStyle? radarStyle,
    WideColumnSide? columnSide,
  }) => Appearance(
    mode: mode ?? this.mode,
    accent: accent ?? this.accent,
    mapLook: mapLook ?? this.mapLook,
    overlayDark: overlayDark ?? this.overlayDark,
    barStyle: barStyle ?? this.barStyle,
    radarStyle: radarStyle ?? this.radarStyle,
    columnSide: columnSide ?? this.columnSide,
  );

  @override
  bool operator ==(Object other) =>
      other is Appearance &&
      other.mode == mode &&
      other.accent == accent &&
      other.mapLook == mapLook &&
      other.overlayDark == overlayDark &&
      other.barStyle == barStyle &&
      other.radarStyle == radarStyle &&
      other.columnSide == columnSide;

  @override
  int get hashCode => Object.hash(
    mode,
    accent,
    mapLook,
    overlayDark,
    barStyle,
    radarStyle,
    columnSide,
  );
}

/// Settings → Appearance, persisted in shared_preferences.
@Riverpod(keepAlive: true)
class AppearanceSetting extends _$AppearanceSetting {
  @override
  Appearance build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final modeName = prefs.getString(_prefsThemeMode);
    return Appearance(
      mode: ThemeMode.values.firstWhere(
        (mode) => mode.name == modeName,
        orElse: () => ThemeMode.system,
      ),
      accent: AccentPreset.fromName(prefs.getString(_prefsAccent)),
      mapLook: MapLook.fromName(prefs.getString(_prefsMapLook)),
      overlayDark: OverlayDarkMode.fromName(prefs.getString(_prefsOverlayDark)),
      barStyle: BarStyle.fromName(prefs.getString(_prefsBarStyle)),
      radarStyle: RadarStyle.fromName(prefs.getString(_prefsRadarStyle)),
      columnSide: WideColumnSide.fromName(prefs.getString(_prefsColumnSide)),
    );
  }

  /// Switches between light, dark and system.
  Future<void> setMode(ThemeMode mode) async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (mode == ThemeMode.system) {
      await prefs.remove(_prefsThemeMode);
    } else {
      await prefs.setString(_prefsThemeMode, mode.name);
    }
    state = state.copyWith(mode: mode);
  }

  /// Picks the accent colour.
  Future<void> setAccent(AccentPreset accent) async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (accent == AccentPreset.volt) {
      await prefs.remove(_prefsAccent);
    } else {
      await prefs.setString(_prefsAccent, accent.name);
    }
    state = state.copyWith(accent: accent);
  }

  /// Picks the map style.
  Future<void> setMapLook(MapLook look) async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (look == MapLook.auto) {
      await prefs.remove(_prefsMapLook);
    } else {
      await prefs.setString(_prefsMapLook, look.name);
    }
    state = state.copyWith(mapLook: look);
  }

  /// Picks how the cycling overlay is treated on the dark maps.
  Future<void> setOverlayDark(OverlayDarkMode mode) async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (mode == OverlayDarkMode.inverted) {
      await prefs.remove(_prefsOverlayDark);
    } else {
      await prefs.setString(_prefsOverlayDark, mode.name);
    }
    state = state.copyWith(overlayDark: mode);
  }

  /// Picks how see-through the floating bar and the chrome over the map
  /// are.
  Future<void> setBarStyle(BarStyle style) async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (style == BarStyle.clear) {
      await prefs.remove(_prefsBarStyle);
    } else {
      await prefs.setString(_prefsBarStyle, style.name);
    }
    state = state.copyWith(barStyle: style);
  }

  /// Picks how the rain radar on the map is drawn.
  Future<void> setRadarStyle(RadarStyle style) async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (style == RadarStyle.soft) {
      await prefs.remove(_prefsRadarStyle);
    } else {
      await prefs.setString(_prefsRadarStyle, style.name);
    }
    state = state.copyWith(radarStyle: style);
  }

  /// Picks where the column stands in a wide window.
  Future<void> setColumnSide(WideColumnSide side) async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (side == WideColumnSide.left) {
      await prefs.remove(_prefsColumnSide);
    } else {
      await prefs.setString(_prefsColumnSide, side.name);
    }
    state = state.copyWith(columnSide: side);
  }
}
