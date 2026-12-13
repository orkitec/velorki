import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:velorki_brouter/velorki_brouter.dart';

import '../../../app/theme.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../navigation/presentation/turn_phrases.dart';
import '../domain/route_poi.dart';

/// What a rider can say about a point: a name, a kind, a note, and which
/// side of the route it is on.
class WaypointDetails {
  /// Creates the details.
  const WaypointDetails({
    this.name,
    this.poiKind = PoiKind.generic,
    this.note,
    this.turn,
    this.beside = false,
  });

  /// The manoeuvre, for a point of the turn kind.
  final TurnKind? turn;

  /// The name, or `null` for none.
  final String? name;

  /// What the point is about.
  final PoiKind poiKind;

  /// The note, or `null` for none.
  final String? note;

  /// Whether the point sits beside the route rather than on it: a place the
  /// ride passes, not one it is routed through.
  final bool beside;

  /// Whether anything but the side of the route differs from [other].
  bool sameDetailsAs(WaypointDetails other) =>
      other.name == name &&
      other.poiKind == poiKind &&
      other.note == note &&
      other.turn == turn;

  @override
  bool operator ==(Object other) =>
      other is WaypointDetails &&
      sameDetailsAs(other) &&
      other.beside == beside;

  @override
  int get hashCode => Object.hash(name, poiKind, note, turn, beside);
}

/// How the edit sheet closed: with details to apply, or with the point to
/// be removed. [index] is where the point is by then, since the sheet moves
/// it in the order while it is open.
sealed class WaypointEditResult {
  const WaypointEditResult(this.index);

  /// The point's index when the sheet closed.
  final int index;
}

/// Done: [details] for the point at [index].
class WaypointEditDone extends WaypointEditResult {
  /// Creates the result.
  const WaypointEditDone(super.index, this.details);

  /// What the rider typed and chose.
  final WaypointDetails details;
}

/// Remove: the point at [index] goes.
class WaypointEditRemove extends WaypointEditResult {
  /// Creates the result.
  const WaypointEditRemove(super.index);
}

/// The one sheet a tapped marker opens: the switch between a point on the
/// route and one beside it, name, kind and note above the row that moves
/// the point in the order, Remove, and Done.
///
/// The switch, name, kind and note are handed back in the sheet's result
/// when it closes with Done; earlier and later go through [onSwap] at once
/// and leave the sheet open, so a point can be moved and named in one
/// visit. A pull down or a tap outside cancels the typing, the swaps stay.
///
/// A point beside the route has no place in the order, so it gets neither
/// the earlier and later row nor the turn kind: a turn is a cue of the
/// route, and this point is not on it.
class WaypointEditSheet extends StatefulWidget {
  /// Creates the sheet for the point at [index] of [count].
  const WaypointEditSheet({
    required this.index,
    required this.count,
    required this.initial,
    required this.onSwap,
    super.key,
  });

  /// Where the point is in the order when the sheet opens.
  final int index;

  /// How many points the plan has.
  final int count;

  /// What the point says now.
  final WaypointDetails initial;

  /// Swaps the point at the first argument with the one the second argument
  /// places away, -1 or +1.
  final void Function(int index, int offset) onSwap;

  @override
  State<WaypointEditSheet> createState() => _WaypointEditSheetState();
}

class _WaypointEditSheetState extends State<WaypointEditSheet> {
  late int _index = widget.index;

  /// The number the name field opens with when a point on the route has no
  /// name: a field that shows what the marker shows, rather than an empty
  /// one under a "Point 6" title. A point beside the route wears no number,
  /// so its field opens empty.
  late final String _number = widget.initial.beside
      ? ''
      : '${widget.index + 1}';
  late final TextEditingController _name = TextEditingController(
    text: widget.initial.name ?? _number,
  );
  late final TextEditingController _note = TextEditingController(
    text: widget.initial.note ?? '',
  );
  late PoiKind _kind = widget.initial.poiKind;
  late TurnKind _turn = widget.initial.turn ?? TurnKind.left;
  late bool _beside = widget.initial.beside;

  /// The kinds the grid offers: every one for a point on the route, all but
  /// the turn for one beside it.
  List<PoiKind> get _kinds => _beside
      ? <PoiKind>[
          for (final kind in PoiKind.values)
            if (kind != PoiKind.turn) kind,
        ]
      : PoiKind.values;

  /// Flips the point between the route and the side of it. A turn cannot
  /// stand beside the route, so it becomes a plain place.
  void _setBeside(bool beside) => setState(() {
    _beside = beside;
    if (beside && _kind == PoiKind.turn) _kind = PoiKind.generic;
  });

  @override
  void dispose() {
    _name.dispose();
    _note.dispose();
    super.dispose();
  }

  /// The name as the plan stores it: blank is none, and so is the point's
  /// own number, the one the field opened with or the one it has after a
  /// swap, so leaving the field alone names nothing.
  String? _nameOrNone() {
    final text = _name.text.trim();
    if (text.isEmpty ||
        (_number.isNotEmpty && text == _number) ||
        text == '${_index + 1}') {
      return null;
    }
    return text;
  }

  void _done() => Navigator.of(context).pop(
    WaypointEditDone(
      _index,
      WaypointDetails(
        name: _nameOrNone(),
        poiKind: _kind,
        note: _note.text.trim().isEmpty ? null : _note.text.trim(),
        turn: _kind == PoiKind.turn ? _turn : null,
        beside: _beside,
      ),
    ),
  );

  void _swap(int offset) {
    widget.onSwap(_index, offset);
    setState(() => _index += offset);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      // Above the keyboard, which the sheet's own inset does not cover.
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Which side of the route the point is on, first: it decides
            // what the rest of the sheet offers.
            _OnOrBesideSwitch(beside: _beside, onChanged: _setBeside),
            const SizedBox(height: 16),
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: l10n.plannerPointName,
                // What the point is, before what it is called, as the cue
                // sheet and the card show it.
                prefixIcon: Icon(poiIcon(_kind)),
              ),
            ),
            const SizedBox(height: 16),
            Text(l10n.plannerPointKind, style: theme.textTheme.bodySmall),
            const SizedBox(height: 8),
            PoiKindTiles(
              selected: _kind,
              kinds: _kinds,
              onSelected: (kind) => setState(() => _kind = kind),
            ),
            // A turn says which way: the manoeuvre the cue sheet shows and
            // the voice says at this point.
            if (_kind == PoiKind.turn) ...[
              const SizedBox(height: 12),
              Text(l10n.plannerTurnDirection, style: theme.textTheme.bodySmall),
              const SizedBox(height: 8),
              TurnDirectionChips(
                selected: _turn,
                onSelected: (turn) => setState(() => _turn = turn),
              ),
            ],
            const SizedBox(height: 16),
            TextField(
              controller: _note,
              minLines: 2,
              maxLines: 5,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: l10n.plannerPointNote,
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 16),
            // Reordering by one place at a time: swap with a neighbour.
            // Only a point on the route has an order to be moved in.
            if (!_beside) ...[
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _index > 0 ? () => _swap(-1) : null,
                      icon: const Icon(Icons.arrow_upward_rounded),
                      label: Text(l10n.plannerVisitEarlier),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _index < widget.count - 1
                          ? () => _swap(1)
                          : null,
                      icon: const Icon(Icons.arrow_downward_rounded),
                      label: Text(l10n.plannerVisitLater),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            FilledButton.tonalIcon(
              onPressed: () =>
                  Navigator.of(context).pop(WaypointEditRemove(_index)),
              icon: const Icon(Icons.delete_outline_rounded),
              label: Text(l10n.plannerRemovePoint),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: primaryButtonHeight,
              child: FilledButton(
                onPressed: _done,
                child: Text(l10n.commonDone),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The kinds as a grid of equal tiles, icon over a one-line label, the
/// chosen one filled with the scheme's primary.
///
/// Tiles rather than a segmented button: icon-beside-label segments did not
/// fit a phone's width, and every label broke onto a second line. A grid
/// rather than a row that scrolls: sixteen kinds are four rows of four, all
/// in view at once, and four a row at every width, so the block reads the
/// same on a small phone as on a large one.
class PoiKindTiles extends StatelessWidget {
  /// Creates the tiles with [selected] filled.
  const PoiKindTiles({
    required this.selected,
    required this.onSelected,
    this.kinds = PoiKind.values,
    super.key,
  });

  /// The kind chosen now.
  final PoiKind selected;

  /// The kinds offered, in the order they are laid out.
  final List<PoiKind> kinds;

  /// Called with the kind a tap chose.
  final ValueChanged<PoiKind> onSelected;

  /// How many tiles a row holds, whatever the sheet is wide: sixteen kinds
  /// in four rows of four, and a label with room to be read on the smallest
  /// phone.
  static const int perRow = 4;

  /// The air between tiles, sideways and down.
  static const double gap = 8;

  @override
  Widget build(BuildContext context) {
    final rows = <List<PoiKind?>>[
      for (var i = 0; i < kinds.length; i += perRow)
        <PoiKind?>[
          ...kinds.sublist(i, math.min(i + perRow, kinds.length)),
          // A short last row keeps its tiles the width of the others.
          for (var j = math.min(i + perRow, kinds.length); j < i + perRow; j++)
            null,
        ],
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (r, row) in rows.indexed) ...[
          if (r > 0) const SizedBox(height: gap),
          // Every tile of a row as tall as the tallest, so a row reads as
          // one band; intrinsic rather than stretch, since the sheet's
          // scroll view gives the column no height to stretch to.
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, kind) in row.indexed) ...[
                  if (i > 0) const SizedBox(width: gap),
                  Expanded(
                    child: kind == null
                        ? const SizedBox.shrink()
                        : _PoiKindTile(
                            kind: kind,
                            selected: kind == selected,
                            onTap: () => onSelected(kind),
                          ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// One kind's tile.
class _PoiKindTile extends StatelessWidget {
  const _PoiKindTile({
    required this.kind,
    required this.selected,
    required this.onTap,
  });

  final PoiKind kind;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final labelStyle = Theme.of(context).textTheme.labelMedium;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        // Fill and text from the one scheme, so they agree in both themes:
        // a tint of the accent under white text did not.
        color: selected ? scheme.primary : scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  poiIcon(kind),
                  size: 22,
                  color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
                ),
                const SizedBox(height: 4),
                // One line whatever the language: a label longer than its
                // tile shrinks rather than wrapping or ending in an ellipsis.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    poiKindLabel(l10n, kind),
                    maxLines: 1,
                    softWrap: false,
                    textAlign: TextAlign.center,
                    style: labelStyle?.copyWith(
                      color: selected ? scheme.onPrimary : scheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The manoeuvres a turn point can stand for, as chips with the turn's icon.
class TurnDirectionChips extends StatelessWidget {
  /// Creates the chips with [selected] on.
  const TurnDirectionChips({
    required this.selected,
    required this.onSelected,
    super.key,
  });

  /// The manoeuvre chosen now.
  final TurnKind selected;

  /// Called with the manoeuvre a tap chose.
  final ValueChanged<TurnKind> onSelected;

  /// The manoeuvres offered, the ones a rider writes on a cue sheet.
  static const List<TurnKind> kinds = [
    TurnKind.left,
    TurnKind.right,
    TurnKind.slightLeft,
    TurnKind.slightRight,
    TurnKind.sharpLeft,
    TurnKind.sharpRight,
    TurnKind.keepLeft,
    TurnKind.keepRight,
    TurnKind.straight,
    TurnKind.uTurn,
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final kind in kinds)
          ChoiceChip(
            // On the accent colour of a selected chip the icon goes with
            // the label, not with Material's default for the state.
            avatar: Icon(
              turnIcon(kind),
              size: 18,
              color: kind == selected
                  ? Theme.of(context).colorScheme.onPrimary
                  : null,
            ),
            label: Text(
              turnKindLabel(TurnHint(pointIndex: 0, kind: kind), l10n),
            ),
            selected: kind == selected,
            onSelected: (_) => onSelected(kind),
          ),
      ],
    );
  }
}

/// What [kind] is called in the sheet.
String poiKindLabel(AppLocalizations l10n, PoiKind kind) => switch (kind) {
  PoiKind.danger => l10n.poiKindDanger,
  PoiKind.water => l10n.poiKindWater,
  PoiKind.food => l10n.poiKindFood,
  PoiKind.generic => l10n.poiKindGeneric,
  PoiKind.summit => l10n.poiKindSummit,
  PoiKind.viewpoint => l10n.poiKindViewpoint,
  PoiKind.shelter => l10n.poiKindShelter,
  PoiKind.shop => l10n.poiKindShop,
  PoiKind.repair => l10n.poiKindRepair,
  PoiKind.firstAid => l10n.poiKindFirstAid,
  PoiKind.toilet => l10n.poiKindToilet,
  PoiKind.campsite => l10n.poiKindCampsite,
  PoiKind.accommodation => l10n.poiKindAccommodation,
  PoiKind.parking => l10n.poiKindParking,
  PoiKind.transport => l10n.poiKindTransport,
  PoiKind.turn => l10n.poiKindTurn,
};

/// The two-way switch at the top of the sheet: the point is on the route,
/// or it is beside it.
class _OnOrBesideSwitch extends StatelessWidget {
  const _OnOrBesideSwitch({required this.beside, required this.onChanged});

  final bool beside;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SegmentedButton<bool>(
      showSelectedIcon: false,
      segments: <ButtonSegment<bool>>[
        ButtonSegment<bool>(
          value: false,
          icon: const Icon(Icons.route_outlined, size: 18),
          label: Text(
            l10n.plannerPointOnRoute,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        ButtonSegment<bool>(
          value: true,
          icon: const Icon(Icons.place_outlined, size: 18),
          label: Text(
            l10n.plannerPointBeside,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
      selected: <bool>{beside},
      onSelectionChanged: (selection) => onChanged(selection.first),
    );
  }
}
