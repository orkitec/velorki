import 'package:material_ui/material_ui.dart';

import '../../../l10n/generated/app_localizations.dart';

/// Strava's official "Connect with Strava" button, orange variant.
const String stravaConnectButtonOrange =
    'assets/strava/btn_strava_connect_with_orange.png';

/// The same button in white, for dark backgrounds.
const String stravaConnectButtonWhite =
    'assets/strava/btn_strava_connect_with_white.png';

/// The horizontal "Powered by Strava" logo, orange variant.
const String stravaPoweredByOrange =
    'assets/strava/api_logo_pwrdBy_strava_horiz_orange.png';

/// The same logo in white, for dark backgrounds.
const String stravaPoweredByWhite =
    'assets/strava/api_logo_pwrdBy_strava_horiz_white.png';

/// The height Strava's brand guidelines give the connect button, and the
/// height of the shipped 1x asset.
const double stravaConnectButtonHeight = 48;

/// The height the "Powered by Strava" logo is drawn at.
const double stravaPoweredByHeight = 16;

/// Strava's official connect button, used unmodified.
///
/// The brand guidelines require this exact artwork and the wording "Connect
/// with Strava"; the app may not draw its own. [label] is only the
/// accessibility label and the fallback for a build whose assets are missing
/// — a fork that strips `assets/strava/` still gets a working button rather
/// than a broken image.
class StravaConnectButton extends StatelessWidget {
  /// Creates the button. A null [onPressed] dims it and makes it inert.
  const StravaConnectButton({
    required this.label,
    required this.onPressed,
    super.key,
  });

  /// "Connect with Strava", from the ARB.
  final String label;

  /// What a tap does, or null when the rider may not connect yet.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final enabled = onPressed != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(6),
          child: Image.asset(
            dark ? stravaConnectButtonWhite : stravaConnectButtonOrange,
            height: stravaConnectButtonHeight,
            errorBuilder: (context, _, _) =>
                FilledButton.tonal(onPressed: onPressed, child: Text(label)),
          ),
        ),
      ),
    );
  }
}

/// Strava's orange, which their brand guidelines give a "View on Strava"
/// link.
const Color stravaOrange = Color(0xFFFC5200);

/// The athlete's page on Strava.
Uri stravaAthleteUrl(String athleteId) =>
    Uri.parse('https://www.strava.com/athletes/$athleteId');

/// A route's page on Strava.
Uri stravaRouteUrl(String routeId) =>
    Uri.parse('https://www.strava.com/routes/$routeId');

/// "View on Strava", as Strava's brand guidelines want the link back to
/// their data: those exact words, bold, underlined, in Strava's orange.
class ViewOnStravaLink extends StatelessWidget {
  /// Creates the link; [onPressed] opens the page.
  const ViewOnStravaLink({required this.onPressed, super.key});

  /// Opens the page on Strava.
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(foregroundColor: stravaOrange),
    child: Text(
      AppLocalizations.of(context).rideDetailViewOnStrava,
      style: const TextStyle(
        fontWeight: FontWeight.bold,
        decoration: TextDecoration.underline,
        decorationColor: stravaOrange,
      ),
    ),
  );
}

/// Strava's "Powered by Strava" logo.
///
/// Their API terms require it on every surface that shows data coming from
/// Strava: the list of Strava routes, a Strava route's page and its row in
/// the Library.
class PoweredByStrava extends StatelessWidget {
  /// Creates the logo, [height] tall.
  const PoweredByStrava({super.key, this.height = stravaPoweredByHeight});

  /// How tall the logo is drawn: [stravaPoweredByHeight] on a page, less in
  /// a list row.
  final double height;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Image.asset(
      dark ? stravaPoweredByWhite : stravaPoweredByOrange,
      height: height,
      semanticLabel: l10n.poweredByStrava,
      errorBuilder: (context, _, _) => Text(
        l10n.poweredByStrava,
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
}
