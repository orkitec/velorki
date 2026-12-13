import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../../core/links/link_opener.dart';
import '../../../core/plus/plus_gate.dart';
import '../../../core/links/velorki_urls.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../performance/data/show_performance_setting.dart';
import '../../shared/presentation/stat_tile.dart';
import '../../shared/presentation/wide_panel.dart';
import '../application/app_reset.dart';
import '../data/package_info_provider.dart';

/// Opens the licence page: every package's licence and the data sources
/// that `registerVelorkiLicenses()` adds. From Settings → About and from the
/// map's credits.
void showVelorkiLicenses(BuildContext context, WidgetRef ref) {
  final l10n = AppLocalizations.of(context);
  unawaited(
    Navigator.of(context).push(
      ColumnPageRoute<void>(
        builder: (_) => LicensePage(
          applicationName: l10n.appName,
          applicationVersion: _version(ref.read(packageInfoProvider)),
          applicationLegalese: l10n.settingsLegalese,
        ),
      ),
    ),
  );
}

/// The app's version and build, `null` while unknown.
String? _version(AsyncValue<PackageInfo> info) => info.when<String?>(
  data: (i) => '${i.version}+${i.buildNumber}',
  loading: () => null,
  error: (_, _) => null,
);

/// Settings → About: version, attribution, licences and the legal links.
///
/// The privacy policy has to be reachable from inside the app as well as from
/// the store listing, and an app that bundles OpenStreetMap data, BRouter and
/// a dozen pub packages has to show their licences somewhere. Flutter's own
/// [showLicensePage] does the second job once `registerVelorkiLicenses()` has
/// added the data sources to the registry.
class AboutSection extends ConsumerWidget {
  /// Creates the section.
  const AboutSection({super.key});

  Future<void> _open(BuildContext context, WidgetRef ref, String url) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final opened = await ref.read(linkOpenerProvider)(Uri.parse(url));
    if (opened) return;
    messenger.showSnackBar(SnackBar(content: Text(l10n.settingsOpenFailed)));
  }

  Future<void> _reset(BuildContext context, WidgetRef ref) async {
    final reset = ref.read(appResetProvider);
    final confirmed = await showDialog<bool>(
      context: context,
      useRootNavigator: true,
      builder: (context) {
        final l10n = AppLocalizations.of(context);
        return AlertDialog(
          title: Text(l10n.settingsResetAppTitle),
          content: Text(l10n.settingsResetAppBody),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l10n.settingsResetAppConfirm),
            ),
          ],
        );
      },
    );
    if (confirmed ?? false) await reset.run();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final info = ref.watch(packageInfoProvider);
    final version = _version(info);
    return Column(
      children: [
        // Only where Plus is not offered, which is the F-Droid flavour and
        // nothing else: a rider who downloaded that build should be able to
        // read what it leaves out without hunting for it. One signal for the
        // whole flavour, the same one that takes the Plus entry points away.
        if (!ref.watch(plusOfferedProvider)) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SectionCaption(l10n.settingsFlavourTitle),
                const SizedBox(height: 8),
                Text(
                  l10n.settingsFlavourBody,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        ListTile(
          leading: const Icon(Icons.info_outline),
          title: Text(l10n.appName),
          subtitle: Text(
            version == null
                ? l10n.settingsVersionUnknown
                : l10n.settingsVersion(version),
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.map_outlined),
          title: Text(l10n.osmAttribution),
          trailing: const Icon(Icons.open_in_new, size: 18),
          onTap: () => unawaited(_open(context, ref, osmCopyrightUrl)),
        ),
        ListTile(
          leading: const Icon(Icons.article_outlined),
          title: Text(l10n.settingsLicenses),
          subtitle: Text(l10n.settingsLicensesSubtitle),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showVelorkiLicenses(context, ref),
        ),
        ListTile(
          leading: const Icon(Icons.privacy_tip_outlined),
          title: Text(l10n.settingsPrivacyPolicy),
          trailing: const Icon(Icons.open_in_new, size: 18),
          onTap: () => unawaited(_open(context, ref, velorkiPrivacyUrl)),
        ),
        ListTile(
          leading: const Icon(Icons.gavel_outlined),
          title: Text(l10n.settingsTerms),
          trailing: const Icon(Icons.open_in_new, size: 18),
          onTap: () => unawaited(_open(context, ref, velorkiTermsUrl)),
        ),
        ListTile(
          leading: const Icon(Icons.business_outlined),
          title: Text(l10n.settingsImprint),
          trailing: const Icon(Icons.open_in_new, size: 18),
          onTap: () => unawaited(
            _open(
              context,
              ref,
              velorkiImprintUrl(Localizations.localeOf(context).languageCode),
            ),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.bug_report_outlined),
          title: Text(l10n.settingsReportProblem),
          subtitle: Text(l10n.settingsReportProblemSubtitle),
          trailing: const Icon(Icons.open_in_new, size: 18),
          onTap: () => unawaited(_open(context, ref, velorkiIssuesUrl)),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.speed_outlined),
          value: ref.watch(showPerformanceProvider),
          title: Text(l10n.settingsShowPerformance),
          subtitle: Text(l10n.settingsShowPerformanceHint),
          onChanged: (value) =>
              unawaited(ref.read(showPerformanceProvider.notifier).set(value)),
        ),
        if (ref.watch(devToolsAvailableProvider))
          ListTile(
            leading: const Icon(Icons.restart_alt),
            title: Text(l10n.settingsResetApp),
            subtitle: Text(l10n.settingsResetAppHint),
            onTap: () => unawaited(_reset(context, ref)),
          ),
      ],
    );
  }
}
