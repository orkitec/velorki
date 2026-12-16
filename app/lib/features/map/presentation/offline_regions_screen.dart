import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme.dart';
import '../../../core/db/database.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../planner/presentation/route_format.dart';
import '../../shared/presentation/byte_size.dart';
import '../../shared/presentation/error_text.dart';
import '../../shared/presentation/placeholder_body.dart';
import '../data/offline_regions_repository.dart';
import '../domain/map_controller.dart';

/// Downloaded map areas: list, delete, and download the area the map is
/// currently showing.
///
/// [mapController] is optional because the screen is also reachable from
/// Settings, where no map is alive. Without one there is nothing to take
/// bounds from, and the download action explains that instead of guessing.
class OfflineRegionsScreen extends ConsumerWidget {
  const OfflineRegionsScreen({super.key, this.mapController});

  final MapController? mapController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final regions = ref.watch(offlineRegionsProvider);
    final progress = ref.watch(offlineDownloadControllerProvider);
    final bounds = mapController?.visibleBounds;

    // The pack is built from the base style, so the CyclOSM overlay (whose
    // tile policy forbids bulk downloads) never comes along, whatever the
    // map shows.
    final String? blockedReason = bounds == null ? l10n.offlineNeedsMap : null;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.mapOfflineRegionsTitle)),
      body: Column(
        children: <Widget>[
          if (progress != null)
            LinearProgressIndicator(
              value: progress.fraction == 0 ? null : progress.fraction,
              minHeight: 6,
              borderRadius: BorderRadius.zero,
            ),
          Expanded(
            child: regions.when(
              data: (rows) => rows.isEmpty
                  ? const _EmptyState()
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: rows.length,
                      itemBuilder: (context, i) => _RegionTile(row: rows[i]),
                    ),
              loading: () =>
                  const Center(child: CircularProgressIndicator.adaptive()),
              error: (error, _) => Center(
                child: Text(errorText(AppLocalizations.of(context), error)),
              ),
            ),
          ),
          _BottomBar(
            note: blockedReason,
            action: FilledButton.icon(
              icon: const Icon(Icons.download_outlined),
              label: Text(
                progress == null
                    ? l10n.mapOfflineDownloadVisible
                    : l10n.mapOfflineDownloading,
              ),
              onPressed: blockedReason != null || progress != null
                  ? null
                  : () => unawaited(_download(context, ref)),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _download(BuildContext context, WidgetRef ref) async {
    final bounds = mapController?.visibleBounds;
    if (bounds == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l10n = AppLocalizations.of(context);
    final existing = await ref.read(offlineRegionsRepositoryProvider).regions();
    final spec = OfflineRegionSpec(
      name: l10n.mapOfflineRegionName(existing.length + 1),
      bounds: bounds,
      styleUrl: ref.read(offlineStyleUrlProvider),
    );
    try {
      await ref.read(offlineDownloadControllerProvider.notifier).download(spec);
    } on Object catch (error) {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(l10n.mapOfflineDownloadFailed(errorText(l10n, error))),
        ),
      );
    }
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) => PlaceholderBody(
    icon: Icons.download_for_offline_outlined,
    message: AppLocalizations.of(context).mapOfflineRegionsEmpty,
  );
}

/// The primary action, held above the system inset by a hairline.
class _BottomBar extends StatelessWidget {
  const _BottomBar({required this.action, this.note});

  final Widget action;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final note = this.note;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (note != null) ...<Widget>[
                Text(note, style: theme.textTheme.bodySmall),
                const SizedBox(height: 16),
              ],
              action,
            ],
          ),
        ),
      ),
    );
  }
}

class _RegionTile extends ConsumerWidget {
  const _RegionTile({required this.row});

  final OfflineRegionRow row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final downloading = ref.watch(offlineDownloadControllerProvider) != null;
    final downloadedAt = row.downloadedAt;
    final due = OfflineRegionsRepository.isRefreshDue(row, DateTime.now());
    final when = downloadedAt == null
        ? l10n.mapOfflineDownloadedUnknown
        : l10n.mapOfflineDownloadedOn(formatDate(l10n, downloadedAt));
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      // Every region in this list is on the device already.
      leading: Container(
        width: 44,
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Icon(
          Icons.offline_pin_outlined,
          size: 22,
          color: theme.velorki.success,
        ),
      ),
      title: Text(row.name, style: theme.textTheme.titleMedium),
      subtitle: Text(
        '${formatBytes(row.sizeBytes)}  ·  $when'
        '${due ? '  ·  ${l10n.mapOfflineRefreshDue}' : ''}',
        style: theme.textTheme.labelMedium?.copyWith(
          color: due ? theme.velorki.warning : null,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // A refresh is a full download again, so it is only offered once
          // the area is old enough for the map to have moved on.
          if (due)
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: l10n.mapOfflineRefresh,
              onPressed: downloading
                  ? null
                  : () => unawaited(_refresh(context, ref)),
            ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: l10n.commonDelete,
            onPressed: () => unawaited(_confirmDelete(context, ref)),
          ),
        ],
      ),
    );
  }

  Future<void> _refresh(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l10n = AppLocalizations.of(context);
    try {
      await ref
          .read(offlineDownloadControllerProvider.notifier)
          .refresh(row.id);
    } on Object catch (error) {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(l10n.mapOfflineDownloadFailed(errorText(l10n, error))),
        ),
      );
    }
  }

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        final l10n = AppLocalizations.of(context);
        return AlertDialog(
          title: Text(l10n.mapOfflineDeleteTitle),
          content: Text(l10n.mapOfflineDeleteBody),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l10n.commonDelete),
            ),
          ],
        );
      },
    );
    if (confirmed ?? false) {
      await ref.read(offlineRegionsRepositoryProvider).delete(row.id);
    }
  }
}
