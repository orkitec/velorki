import 'package:material_ui/material_ui.dart';
import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/performance/presentation/performance_hud.dart';
import '../features/recording/data/battery_saver.dart';
import '../features/settings/data/appearance_controller.dart';
import '../features/settings/data/language_controller.dart';
import '../l10n/generated/app_localizations.dart';
import '../features/shared/presentation/gesture_zone_guard.dart';
import 'platform_features.dart';
import 'router.dart';
import 'theme.dart';
import '../features/shared/presentation/wide_panel.dart';

/// The app's strings and Material's and Cupertino's own, in every language
/// the app has. Not `AppLocalizations.localizationsDelegates`: gen-l10n
/// still lists the SDK's Material strings there, which the app's
/// `material_ui` widgets do not read.
const appLocalizationsDelegates = <LocalizationsDelegate<dynamic>>[
  AppLocalizations.delegate,
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
];

class VelorkiApp extends ConsumerWidget {
  const VelorkiApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceSettingProvider);
    // A battery-saver ride runs the app dark whatever the rider picked; the
    // choice itself is untouched and comes back when the ride ends.
    final override = ref.watch(appearanceOverrideProvider);
    return MaterialApp.router(
      onGenerateTitle: (context) => AppLocalizations.of(context).appName,
      theme: buildLightTheme(appearance.accent),
      darkTheme: buildDarkTheme(appearance.accent),
      themeMode: override?.mode ?? appearance.mode,
      // Null keeps Flutter's own resolution: it walks the phone's preferred
      // locales against supportedLocales, which is all a language-only
      // translation set needs — no localeResolutionCallback.
      locale: ref.watch(appLocaleProvider),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      scrollBehavior: ref.watch(platformFeaturesProvider).mouseDrags
          ? const PointerDragScrollBehavior()
          : null,
      // Modal sheets sit above the shell's own guard; the performance box,
      // when it is on, above everything. One backdrop group for the app:
      // the glass over the map (bar, search, column, chips) is the same blur
      // and never overlaps, so the engine reads the backdrop once for all of
      // it instead of once per piece.
      builder: (context, child) => BackdropGroup(
        child: PerformanceHudLayer(
          child: gestureZoneAppBuilder(
            context,
            // In a wide window the routes lay themselves out in the column
            // on the left, as on a phone.
            WideAppFrame(
              side: appearance.columnSide,
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        ),
      ),
      routerConfig: ref.watch(routerProvider),
    );
  }
}
