import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:velorki/app/app_config.dart';
import 'package:velorki/app/platform_features.dart';
import 'package:velorki/core/links/link_opener.dart';
import 'package:velorki/core/plus/plus_gate.dart';
import 'package:velorki/features/integrations/rwgps/data/rwgps_providers.dart';
import 'package:velorki/features/integrations/strava/data/strava_providers.dart';
import 'package:velorki/features/subscription/application/web_plus.dart';
import 'package:velorki/features/subscription/data/subscription_service.dart';
import 'package:velorki/features/subscription/domain/plus_subscription.dart';
import 'package:velorki/features/subscription/presentation/paywall_screen.dart';
import 'package:velorki/features/subscription/presentation/plus_strings.dart';

import '../../support/app.dart';
import 'support/fake_subscription_service.dart';

Future<List<Uri>> _pump(
  WidgetTester tester,
  Widget child, {
  required FakeSubscriptionService service,
  bool entitled = false,
  List<Override> extraOverrides = const <Override>[],
}) async {
  await tester.binding.setSurfaceSize(const Size(1000, 2000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final prefs = await SharedPreferences.getInstance();
  final opened = <Uri>[];

  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      subscriptionServiceProvider.overrideWithValue(service),
      linkOpenerProvider.overrideWithValue((url) async {
        opened.add(url);
        return true;
      }),
      ...extraOverrides,
    ],
  );
  addTearDown(container.dispose);
  container.read(plusEntitledProvider.notifier).value = entitled;

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: testApp(home: child),
    ),
  );
  await tester.pumpAndSettle();
  expectNoClippedText(tester);
  return opened;
}

void main() {
  group('PaywallScreen', () {
    testWidgets('lists the gated features and the legal copy, and never '
        'the free Strava and Ride with GPS connections', (tester) async {
      await _pump(
        tester,
        const PaywallScreen(),
        service: FakeSubscriptionService(offering: defaultOffering),
        extraOverrides: [
          stravaConfiguredProvider.overrideWithValue(true),
          rwgpsConfiguredProvider.overrideWithValue(true),
        ],
      );

      expect(find.text(l10n.plusFeatureAiAssistant), findsOneWidget);
      expect(find.text(l10n.plusFeatureLinkSharing), findsOneWidget);
      // Strava's API policy forbids charging for Strava functionality.
      expect(find.textContaining(l10n.serviceStrava), findsNothing);
      expect(find.textContaining(l10n.serviceRwgps), findsNothing);
      // The test platform is Android: Google Play's terms.
      expect(find.text(l10n.plusLegalPlay), findsOneWidget);
      expect(find.text(l10n.plusLegalAppStore), findsNothing);
      expect(find.text(l10n.settingsTerms), findsOneWidget);
      expect(find.text(l10n.settingsPrivacyPolicy), findsOneWidget);
    });

    for (final apiUrl in ['', 'https://api.velorki.test']) {
      testWidgets('sells the route weather only with a relay ("$apiUrl")', (
        tester,
      ) async {
        await _pump(
          tester,
          const PaywallScreen(),
          service: FakeSubscriptionService(offering: defaultOffering),
          extraOverrides: [
            effectiveConfigProvider.overrideWithValue(
              AppConfig(apiUrl: apiUrl),
            ),
          ],
        );
        expect(
          find.text(l10n.plusFeatureWeather),
          apiUrl.isEmpty ? findsNothing : findsOneWidget,
        );
      });
    }

    testWidgets('shows every package with its price, period and trial', (
      tester,
    ) async {
      await _pump(
        tester,
        const PaywallScreen(),
        service: FakeSubscriptionService(offering: defaultOffering),
      );

      expect(
        find.text(l10n.plusPricePeriod('€2.99', l10n.plusPeriodMonth)),
        findsOneWidget,
      );
      expect(
        find.text(l10n.plusPricePeriod('€24.99', l10n.plusPeriodYear)),
        findsOneWidget,
      );
      // The trial says what is charged after it.
      expect(
        find.text(
          l10n.plusTrialNote(
            7,
            l10n.plusPricePeriod('€2.99', l10n.plusPeriodMonth),
          ),
        ),
        findsOneWidget,
      );
    });

    testWidgets('on an iPhone: the App Store terms, no other store named, '
        'and a Restore button in view', (tester) async {
      await _pump(
        tester,
        const PaywallScreen(),
        service: FakeSubscriptionService(offering: defaultOffering),
      );

      expect(find.text(l10n.plusLegalAppStore), findsOneWidget);
      expect(find.textContaining('Google'), findsNothing);
      expect(find.textContaining('Android'), findsNothing);
      expect(find.text(l10n.plusRestore).hitTestable(), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('Subscribe buys the selected package', (tester) async {
      final service = FakeSubscriptionService(offering: defaultOffering);
      await _pump(tester, const PaywallScreen(), service: service);

      await tester.tap(
        find.text(l10n.plusPricePeriod('€24.99', l10n.plusPeriodYear)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, l10n.plusSubscribe));
      await tester.pumpAndSettle();

      expect(service.purchases.single.id, plainAnnual.id);
      expect(find.textContaining(l10n.plusPurchaseThanks), findsWidgets);
    });

    testWidgets('a failed purchase is reported, not swallowed', (tester) async {
      final service = FakeSubscriptionService(
        offering: defaultOffering,
        purchaseFailure: const SubscriptionException(
          SubscriptionFailure.storeProblem,
          'billing unavailable',
        ),
      );
      await _pump(tester, const PaywallScreen(), service: service);

      await tester.tap(find.widgetWithText(FilledButton, l10n.plusSubscribe));
      await tester.pumpAndSettle();

      expect(
        find.text(l10n.plusPurchaseFailed(l10n.plusErrorStore)),
        findsOneWidget,
      );
    });

    testWidgets('Restore purchases works without any login', (tester) async {
      final service = FakeSubscriptionService(
        offering: defaultOffering,
        restored: const PlusCustomerInfo(entitled: true),
      );
      await _pump(tester, const PaywallScreen(), service: service);

      await tester.tap(find.text(l10n.plusRestore));
      await tester.pumpAndSettle();

      expect(service.restores, 1);
      expect(find.text(l10n.plusRestored), findsOneWidget);
    });

    testWidgets('a build without a store says so instead of offering nothing', (
      tester,
    ) async {
      await _pump(
        tester,
        const PaywallScreen(),
        service: FakeSubscriptionService(isAvailable: false),
      );

      expect(find.text(l10n.plusUnavailableTitle), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, l10n.plusSubscribe),
        findsNothing,
      );
      expect(find.text(l10n.plusRestore), findsNothing);
      // The feature list is still there: a fork's users should know what the
      // official build sells.
      expect(find.text(l10n.plusFeatureAiAssistant), findsOneWidget);
    });

    testWidgets('a browser says Plus is in the phone apps only, and sends '
        'the rider to the download page', (tester) async {
      final opened = await _pump(
        tester,
        const PaywallScreen(),
        service: FakeSubscriptionService(isAvailable: false),
        extraOverrides: [
          platformFeaturesProvider.overrideWithValue(PlatformFeatures.browser),
        ],
      );

      expect(find.text(l10n.plusUnavailableWebTitle), findsOneWidget);
      expect(find.text(l10n.plusUnavailableWebBody), findsOneWidget);
      expect(find.text(l10n.plusUnavailableBody), findsNothing);
      expect(
        find.widgetWithText(FilledButton, l10n.plusSubscribe),
        findsNothing,
      );
      expect(find.text(l10n.plusRestore), findsNothing);
      // No store, so no store's renewal terms.
      expect(find.text(l10n.plusLegalPlay), findsNothing);
      expect(find.text(l10n.plusLegalAppStore), findsNothing);

      final getApp = find.widgetWithText(FilledButton, l10n.plusGetTheApp);
      await tester.ensureVisible(getApp);
      await tester.tap(getApp);
      await tester.pumpAndSettle();
      expect(opened.map((u) => u.toString()), [
        velorkiDownloadUrl(l10n.localeName),
      ]);
    });

    testWidgets('a browser that can sign into a cloud says how to use Plus '
        'from the apps here', (tester) async {
      await _pump(
        tester,
        const PaywallScreen(),
        service: FakeSubscriptionService(isAvailable: false),
        extraOverrides: [
          platformFeaturesProvider.overrideWithValue(PlatformFeatures.browser),
          webCloudSignInProvider.overrideWithValue(true),
        ],
      );
      expect(find.text(l10n.plusWebSignInTitle), findsOneWidget);
      expect(find.text(l10n.plusWebSignInBody), findsOneWidget);
      expect(find.text(l10n.plusUnavailableWebTitle), findsNothing);
    });

    testWidgets('a build without a store but not in a browser has no app '
        'button, and names no store to buy in', (tester) async {
      await _pump(
        tester,
        const PaywallScreen(),
        service: FakeSubscriptionService(isAvailable: false),
      );
      expect(
        find.widgetWithText(FilledButton, l10n.plusGetTheApp),
        findsNothing,
      );
      expect(find.text(l10n.plusUnavailableTitle), findsOneWidget);
      expect(find.text(l10n.plusUnavailableBody), findsOneWidget);
      // The F-Droid flavour lands here. Google Play's renewal terms would
      // point at a store this build cannot buy from.
      expect(find.text(l10n.plusLegalPlay), findsNothing);
      expect(find.text(l10n.plusLegalAppStore), findsNothing);
      expect(find.text(l10n.plusRestore), findsNothing);
    });

    test('the download page follows the site\'s locale paths', () {
      expect(velorkiDownloadUrl('en'), 'https://velorki.com/download');
      expect(velorkiDownloadUrl('de'), 'https://velorki.com/de/download');
    });

    testWidgets('a store that cannot be reached explains itself', (
      tester,
    ) async {
      await _pump(
        tester,
        const PaywallScreen(),
        service: FakeSubscriptionService(
          offeringsFailure: const SubscriptionException(
            SubscriptionFailure.storeProblem,
            'no connection',
          ),
        ),
      );

      expect(
        find.text(l10n.plusPricesFailed(l10n.plusErrorStore)),
        findsOneWidget,
      );
    });

    testWidgets('the terms and privacy links open', (tester) async {
      final opened = await _pump(
        tester,
        const PaywallScreen(),
        service: FakeSubscriptionService(offering: defaultOffering),
      );

      await tester.tap(find.text(l10n.settingsTerms));
      await tester.tap(find.text(l10n.settingsPrivacyPolicy));
      await tester.pumpAndSettle();

      expect(opened.map((u) => u.toString()), [
        velorkiTermsUrl,
        velorkiPrivacyUrl,
      ]);
    });
  });

  group('a subscriber on the paywall', () {
    testWidgets('sees when it renews, and Manage', (tester) async {
      final opened = await _pump(
        tester,
        const PaywallScreen(),
        entitled: true,
        service: FakeSubscriptionService(
          initial: PlusCustomerInfo(
            entitled: true,
            willRenew: true,
            expiresAt: DateTime(2026, 10, 12),
          ),
        ),
      );

      expect(find.textContaining(l10n.plusActive), findsOneWidget);
      expect(find.textContaining(l10n.plusRenewsOn('').trim()), findsOneWidget);

      await tester.tap(find.text(l10n.plusManage));
      await tester.pumpAndSettle();
      expect(opened, hasLength(1));
      expect(
        opened.single.toString(),
        anyOf(playSubscriptionsUrl, appStoreSubscriptionsUrl),
      );
    });

    testWidgets('the store management URL RevenueCat reported wins', (
      tester,
    ) async {
      final opened = await _pump(
        tester,
        const PaywallScreen(),
        entitled: true,
        service: FakeSubscriptionService(
          initial: const PlusCustomerInfo(
            entitled: true,
            managementUrl: 'https://example.test/manage',
          ),
        ),
      );

      await tester.tap(find.text(l10n.plusManage));
      await tester.pumpAndSettle();

      expect(opened.single.toString(), 'https://example.test/manage');
    });

    testWidgets('nobody without Plus is offered Manage', (tester) async {
      await _pump(
        tester,
        const PaywallScreen(),
        service: FakeSubscriptionService(),
      );

      expect(find.text(l10n.plusManage), findsNothing);
      expect(find.text(l10n.plusRestore), findsOneWidget);
    });
  });
}
