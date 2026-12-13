import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/links/link_opener.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../planner/presentation/route_format.dart';
import '../../settings/data/units.dart';
import '../../shared/presentation/placeholder_body.dart';
import '../../shared/presentation/wide_panel.dart';
import '../application/external_route_importer.dart';
import '../application/external_routes_loader.dart';
import '../common/data/connected_accounts_repository.dart';
import '../common/domain/connected_account.dart';
import '../common/domain/external_route.dart';
import '../common/domain/integration_exception.dart';
import 'integration_labels.dart';
import 'strava_brand.dart';

/// The routes of a connected partner account, with an Import action each.
///
/// One screen for both services: Strava and Ride with GPS describe a route
/// with the same numbers, and the cache policy — drop the list after 48
/// hours, which is Strava's rule — is applied to both.
class ExternalRoutesScreen extends ConsumerStatefulWidget {
  /// Creates the screen for [service].
  const ExternalRoutesScreen({required this.service, super.key});

  /// Whose routes are listed.
  final IntegrationService service;

  @override
  ConsumerState<ExternalRoutesScreen> createState() =>
      _ExternalRoutesScreenState();
}

class _ExternalRoutesScreenState extends ConsumerState<ExternalRoutesScreen> {
  bool _loading = true;
  IntegrationException? _error;
  List<ExternalRoute> _routes = const <ExternalRoute>[];
  DateTime? _fetchedAt;
  String? _importing;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool forceRefresh = false}) async {
    // The accounts first: read before they are loaded, a connected service
    // looks unconnected and its list empty.
    try {
      await ref.read(connectedAccountsProvider.future);
    } on Object {
      // Unreadable accounts are no accounts; the null loader below says so.
    }
    if (!mounted) return;
    final loader = ref.read(externalRoutesLoaderProvider(widget.service));
    if (loader == null) {
      setState(() {
        _loading = false;
        _error = null;
        _routes = const <ExternalRoute>[];
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await loader.load(forceRefresh: forceRefresh);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _routes = result.routes;
        _fetchedAt = result.fetchedAt;
      });
    } on IntegrationException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _import(ExternalRoute route) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final loader = ref.read(externalRoutesLoaderProvider(widget.service));
    if (loader == null) return;
    setState(() => _importing = route.id);
    try {
      final gpx = await loader.gpx(route.id);
      await ref
          .read(externalRouteImporterProvider)
          .importRoute(
            service: widget.service,
            gpx: gpx,
            externalId: route.id,
            name: route.name,
          );
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.externalRoutesImported(route.name))),
      );
    } on IntegrationException catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(l10n.externalRoutesImportFailed(e.describe(l10n))),
        ),
      );
    } finally {
      if (mounted) setState(() => _importing = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final label = serviceLabel(l10n, widget.service);
    final connected =
        ref.watch(externalRoutesLoaderProvider(widget.service)) != null;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.externalRoutesTitle(label)),
        actions: [
          IconButton(
            onPressed: _loading || !connected
                ? null
                : () => unawaited(_load(forceRefresh: true)),
            icon: const Icon(Icons.refresh),
            tooltip: l10n.externalRoutesRefresh,
          ),
        ],
      ),
      body: _body(l10n, label, connected: connected),
    );
  }

  Widget _body(AppLocalizations l10n, String label, {required bool connected}) {
    final units = ref.watch(unitSystemProvider);
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (!connected) {
      return PlaceholderBody(
        icon: Icons.link_off,
        message: l10n.externalRoutesNotConnected(label),
      );
    }
    final error = _error;
    if (error != null) {
      return PlaceholderBody(
        icon: Icons.error_outline,
        message: l10n.externalRoutesFailed(error.describe(l10n)),
      );
    }
    if (_routes.isEmpty) {
      return PlaceholderBody(
        icon: Icons.route_outlined,
        message: l10n.externalRoutesEmpty(label),
      );
    }
    final fetchedAt = _fetchedAt;
    // Strava's API terms ask for their credit wherever their data is shown,
    // so the footer exists for Strava even before a fetch time is known.
    final strava = widget.service == IntegrationService.strava;
    final hasFooter = fetchedAt != null || strava;
    return ListView.builder(
      // The floating navigation bar sits over the list, so the last row —
      // Strava's credit included — needs room to clear it.
      padding: EdgeInsets.only(
        top: 6,
        bottom: MediaQuery.paddingOf(context).bottom + 24,
      ),
      itemCount: _routes.length + (hasFooter ? 1 : 0),
      itemBuilder: (context, index) {
        if (hasFooter && index == _routes.length) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (fetchedAt != null)
                  Text(
                    l10n.externalRoutesFetchedAt(formatDate(l10n, fetchedAt)),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (strava)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: PoweredByStrava(),
                  ),
              ],
            ),
          );
        }
        final route = _routes[index];
        return ListTile(
          leading: const Icon(Icons.route_outlined),
          title: Text(route.name),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.externalRouteSubtitle(
                  formatDistance(l10n, units, route.distanceM),
                  formatHeight(l10n, units, route.elevationGainM),
                  route.createdAt == null
                      ? ''
                      : formatDate(l10n, route.createdAt!),
                ),
              ),
              // Strava's brand guidelines: each route links back to it.
              if (strava)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ViewOnStravaLink(
                    onPressed: () => unawaited(
                      ref.read(linkOpenerProvider)(stravaRouteUrl(route.id)),
                    ),
                  ),
                ),
            ],
          ),
          trailing: _importing == route.id
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : TextButton(
                  onPressed: _importing != null
                      ? null
                      : () => unawaited(_import(route)),
                  child: Text(l10n.externalRoutesImport),
                ),
        );
      },
    );
  }
}

/// Opens the route list of [service] on top of whatever is showing.
Future<void> openExternalRoutes(
  BuildContext context,
  IntegrationService service,
) => Navigator.of(context).push(
  ColumnPageRoute<void>(builder: (_) => ExternalRoutesScreen(service: service)),
);
