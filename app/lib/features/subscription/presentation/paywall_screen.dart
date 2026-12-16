import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme.dart';
import '../../../core/links/link_opener.dart';
import '../../../core/plus/plus_gate.dart';
import '../../../app/platform_features.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../planner/presentation/route_format.dart';
import '../../shared/presentation/error_text.dart';
import '../../shared/presentation/stat_tile.dart';
import '../application/offered_plus_features.dart';
import '../application/subscription_controller.dart';
import '../application/web_plus.dart';
import '../data/subscription_service.dart';
import '../domain/plus_subscription.dart';
import 'plus_strings.dart';

/// The paywall, at `/plus`.
///
/// It has to carry what both stores demand: what the subscription unlocks,
/// the price and the billing period of every option, the free trial when
/// there is one, a restore button that works without any login, links to the
/// terms and the privacy policy, and the auto-renewal wording.
///
/// A build without a RevenueCat key shows the same feature list and says
/// plainly that Plus cannot be bought here — that is the fork case, and it
/// must not look like a broken screen.
class PaywallScreen extends ConsumerStatefulWidget {
  /// Creates the paywall.
  const PaywallScreen({super.key});

  @override
  ConsumerState<PaywallScreen> createState() => _PaywallScreenState();
}

class _PaywallScreenState extends ConsumerState<PaywallScreen> {
  String? _selected;

  Future<void> _purchase(PlusPackage package) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final info = await ref
          .read(subscriptionControllerProvider.notifier)
          .purchase(package);
      // `null` is the rider closing the store sheet; saying anything about
      // that would be noise.
      if (info == null || !mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(l10n.plusPurchaseThanks)));
    } on SubscriptionException catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.plusPurchaseFailed(errorText(l10n, e)))),
      );
    }
  }

  Future<void> _restore() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final info = await ref
          .read(subscriptionControllerProvider.notifier)
          .restore();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            info.entitled ? l10n.plusRestored : l10n.plusRestoreNothing,
          ),
        ),
      );
    } on SubscriptionException catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.plusRestoreFailed(errorText(l10n, e)))),
      );
    }
  }

  Future<void> _open(String url) =>
      ref.read(linkOpenerProvider)(Uri.parse(url)).then((_) {});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final available = ref.watch(subscriptionServiceProvider).isAvailable;
    // A browser sells nothing, so it has no store's renewal terms to show.
    final storePurchases = ref.watch(platformFeaturesProvider).storePurchases;
    final action = ref.watch(subscriptionControllerProvider);
    final entitled = ref.watch(plusEntitledProvider);

    return Scaffold(
      // The title is the hero of the page itself; the bar carries the way
      // back and nothing else.
      appBar: AppBar(),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
        children: [
          Text(l10n.plusTitle, style: theme.textTheme.headlineLarge),
          const SizedBox(height: 12),
          Text(
            l10n.plusIntro,
            style: theme.textTheme.bodyLarge?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 24),
          SectionCaption(l10n.plusIncludes, accent: true),
          const SizedBox(height: 12),
          // Driven by the gate list, minus what this build cannot deliver
          // (an integration without its client id); see
          // offeredPlusFeaturesProvider.
          for (final feature in ref.watch(offeredPlusFeaturesProvider))
            _FeatureRow(feature: feature),
          const SizedBox(height: 16),
          Text(l10n.plusFreeAnyway, style: theme.textTheme.bodySmall),
          const SizedBox(height: 24),
          if (entitled)
            const _ActiveBanner()
          else if (!available)
            _UnavailableCard(onOpen: (url) => unawaited(_open(url)))
          else
            _Packages(
              selected: _selected,
              busy: action != PlusAction.none,
              onSelected: (id) => setState(() => _selected = id),
              onPurchase: (package) => unawaited(_purchase(package)),
            ),
          if (available) ...[
            const SizedBox(height: 12),
            Center(
              child: TextButton(
                onPressed: action == PlusAction.none
                    ? () => unawaited(_restore())
                    : null,
                child: action == PlusAction.restoring
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(l10n.plusRestore),
              ),
            ),
            Center(
              child: Text(
                l10n.plusRestoreHint,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
          // The store's renewal terms belong to a purchase this build can
          // actually make: a browser sells nothing, and neither does a build
          // with no store SDK (the F-Droid flavour), where naming Google Play
          // would send the rider somewhere this app cannot go.
          if (storePurchases && available) ...[
            const SizedBox(height: 24),
            Text(
              plusLegalText(l10n, theme.platform),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 6),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              TextButton(
                onPressed: () => unawaited(_open(velorkiTermsUrl)),
                child: Text(l10n.plusTerms),
              ),
              TextButton(
                onPressed: () => unawaited(_open(velorkiPrivacyUrl)),
                child: Text(l10n.plusPrivacy),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The icon standing for [feature] on the paywall's list.
IconData _featureIcon(PlusFeature feature) => switch (feature) {
  PlusFeature.aiAssistant => Icons.auto_awesome_outlined,
  PlusFeature.linkSharing => Icons.link_rounded,
  PlusFeature.weather => Icons.air_rounded,
};

class _FeatureRow extends StatelessWidget {
  const _FeatureRow({required this.feature});

  final PlusFeature feature;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              shape: BoxShape.circle,
            ),
            child: Icon(
              _featureIcon(feature),
              size: 19,
              color: theme.velorki.accent,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  plusFeatureTitle(l10n, feature),
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: 2),
                Text(
                  plusFeatureBody(l10n, feature),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// What a subscriber sees in place of the packages: that Plus is active,
/// when it renews or ends, and the way to the store's own subscription page.
///
/// Cancelling never happens in the app — both stores insist on owning that —
/// so "Manage" opens the store's page.
class _ActiveBanner extends ConsumerWidget {
  const _ActiveBanner();

  Future<void> _manage(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final info = ref.read(plusCustomerInfoProvider).value;
    final url = info?.managementUrl ?? storeSubscriptionsUrl();
    final opened = await ref.read(linkOpenerProvider)(Uri.parse(url));
    if (opened) return;
    messenger.showSnackBar(SnackBar(content: Text(l10n.plusManageFailed)));
  }

  /// "Renews on 12 Oct 2026", or `null` when the end is not known.
  String? _renewal(AppLocalizations l10n, PlusCustomerInfo? info) {
    final expires = info?.expiresAt;
    if (expires == null) return null;
    final date = formatDate(l10n, expires);
    return (info?.willRenew ?? false)
        ? l10n.plusRenewsOn(date)
        : l10n.plusEndsOn(date);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.velorki;
    final renewal = _renewal(l10n, ref.watch(plusCustomerInfoProvider).value);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.verified_rounded, color: colors.success),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.plusActive,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: colors.success,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        l10n.plusPurchaseThanks,
                        style: theme.textTheme.bodySmall,
                      ),
                      if (renewal != null) ...[
                        const SizedBox(height: 4),
                        Text(renewal, style: theme.textTheme.bodySmall),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                onPressed: () => unawaited(_manage(context, ref)),
                child: Text(l10n.plusManage),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UnavailableCard extends ConsumerWidget {
  const _UnavailableCard({required this.onOpen});

  final void Function(String url) onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    // A browser has no store at all; any other build simply was not given
    // one. In the browser, Plus is the phone apps', and the card says so
    // first and sends the rider to them.
    final web = !ref.watch(platformFeaturesProvider).storePurchases;
    // Once the browser can sign into the rider's cloud, the Plus of the
    // phone apps works here after signing in.
    final signIn = web && ref.watch(webCloudSignInProvider);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              signIn
                  ? l10n.plusWebSignInTitle
                  : web
                  ? l10n.plusUnavailableWebTitle
                  : l10n.plusUnavailableTitle,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              signIn
                  ? l10n.plusWebSignInBody
                  : web
                  ? l10n.plusUnavailableWebBody
                  : l10n.plusUnavailableBody,
              style: theme.textTheme.bodySmall,
            ),
            if (web) ...[
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => onOpen(
                  velorkiDownloadUrl(
                    Localizations.localeOf(context).languageCode,
                  ),
                ),
                child: Text(l10n.plusGetTheApp),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Packages extends ConsumerWidget {
  const _Packages({
    required this.selected,
    required this.busy,
    required this.onSelected,
    required this.onPurchase,
  });

  final String? selected;
  final bool busy;
  final ValueChanged<String> onSelected;
  final ValueChanged<PlusPackage> onPurchase;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final offering = ref.watch(plusOfferingProvider);

    return offering.when(
      loading: () => Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          Text(l10n.plusLoadingPrices, style: theme.textTheme.bodyMedium),
        ],
      ),
      error: (error, _) => Text(
        l10n.plusPricesFailed(errorText(l10n, error)),
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.error,
        ),
      ),
      data: (data) {
        final packages = data?.packages ?? const <PlusPackage>[];
        if (packages.isEmpty) {
          return Text(l10n.plusNoPackages, style: theme.textTheme.bodyMedium);
        }
        final chosen = packages.firstWhere(
          (p) => p.id == selected,
          orElse: () => packages.first,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final package in packages)
              _PackageTile(
                package: package,
                selected: package.id == chosen.id,
                onTap: () => onSelected(package.id),
              ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: busy ? null : () => onPurchase(chosen),
              child: busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(l10n.plusSubscribe),
            ),
          ],
        );
      },
    );
  }
}

class _PackageTile extends StatelessWidget {
  const _PackageTile({
    required this.package,
    required this.selected,
    required this.onTap,
  });

  final PlusPackage package;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = theme.velorki.accent;
    final intro = plusIntroLabel(l10n, package);
    return Semantics(
      button: true,
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Material(
          color: selected
              ? scheme.surfaceContainerHigh
              : scheme.surfaceContainerLow,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(
              color: selected ? accent : scheme.outlineVariant,
              width: selected ? 2 : 1,
            ),
          ),
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          plusPriceLabel(l10n, package),
                          style: theme.textTheme.statLarge,
                        ),
                        if (intro != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            intro,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: package.hasFreeTrial
                                  ? accent
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: selected ? accent : scheme.outline,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
