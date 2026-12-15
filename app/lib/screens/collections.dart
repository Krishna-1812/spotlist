import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../api.dart';
import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'place_sheet.dart';
import 'vote.dart';

const _emojiChoices = [
  '🗺️',
  '🍜',
  '☕',
  '🍸',
  '🏖️',
  '⛰️',
  '🏛️',
  '🛍️',
  '🌿',
  '❤️',
  '✈️',
  '🎉',
];

/// Ask for a title + emoji and create a list. Returns the new list or null.
Future<Collection?> showNewListDialog(
  BuildContext context, {
  String title = '',
  String? emoji,
}) async {
  final ctl = TextEditingController(text: title);
  var picked = _emojiChoices.contains(emoji) ? emoji! : _emojiChoices.first;
  // Kept from before the dialog: the page behind it can rebuild while it's open (its lists arriving), and the
  // list should still be made.
  final app = context.read<AppState>();
  final messenger = ScaffoldMessenger.maybeOf(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('New list'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctl,
              autofocus: true,
              maxLength: 80, // the server's limit for a list name
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.done,
              // the keyboard's Done makes the list, as the button does
              onSubmitted: (v) {
                if (v.trim().isNotEmpty) Navigator.pop(ctx, true);
              },
              decoration: const InputDecoration(hintText: 'e.g. Goa weekend'),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in _emojiChoices)
                  ChoiceChip(
                    label: Text(e, style: const TextStyle(fontSize: 18)),
                    selected: e == picked,
                    showCheckmark: false,
                    onSelected: (_) {
                      Haptics.select();
                      setS(() => picked = e);
                    },
                  ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Create'),
          ),
        ],
      ),
    ),
  );
  final name = ctl.text.trim();
  if (ok != true || name.isEmpty) return null;
  try {
    final c = await app.createCollection(name, picked);
    Haptics.success();
    return c;
  } catch (e) {
    Haptics.error();
    messenger?.showSnackBar(SnackBar(content: Text(friendlyError(e))));
    return null;
  }
}

/// Pick which list(s) to add these places to.
Future<void> showAddToListSheet(
  BuildContext context,
  List<int> placeIds,
) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  builder: (ctx) => Consumer<AppState>(
    builder: (ctx, s, _) {
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('Add to a list', style: display(TextSize.heading)),
            ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: brandDeep,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(Icons.add_rounded, color: Colors.white),
              ),
              title: const Text(
                'New list',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              onTap: () async {
                final c = await showNewListDialog(ctx);
                if (c != null && ctx.mounted) {
                  final added = await guard(
                    ctx,
                    () => s.addToCollection(c.id, placeIds).then((_) => true),
                  );
                  if (added == true && ctx.mounted) {
                    Haptics.success();
                    Navigator.pop(ctx);
                    toast(ctx, 'Added to ${c.title}');
                  }
                }
              },
            ),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.5,
              ),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final c in s.collections)
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                      ),
                      leading: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: nameColor('${c.id}${c.title}'),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          c.displayEmoji,
                          style: const TextStyle(fontSize: 20),
                        ),
                      ),
                      title: Text(
                        c.title,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        '${c.count} ${c.count == 1 ? 'place' : 'places'}${c.members.length > 1 ? ' · shared' : ''}',
                      ),
                      onTap: () async {
                        Haptics.select();
                        final added = await guard(
                          ctx,
                          () => s
                              .addToCollection(c.id, placeIds)
                              .then((_) => true),
                        );
                        if (added == true && ctx.mounted) {
                          Haptics.success();
                          Navigator.pop(ctx);
                          toast(ctx, 'Added to ${c.title}');
                        }
                      },
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
        ),
      );
    },
  ),
);

/// A list as a postcard: a small map of where its places are, the list's stamp stuck in the corner, and its
/// name and where it is written underneath.
class CollectionCard extends StatelessWidget {
  final Collection c;
  final VoidCallback onTap;
  final double map;
  const CollectionCard({
    super.key,
    required this.c,
    required this.onTap,
    this.map = 112,
  });

  /// How tall the cards in a grid [width] wide should be for these lists at the text size in use: the map stays
  /// the same and the writing gets the room it needs, two lines for the name only when one of them needs two.
  static double heightFor(
    BuildContext context,
    List<Collection> lists,
    double width, {
    double map = 112,
  }) {
    final ts = MediaQuery.textScalerOf(context);
    final two = lists.any((c) {
      final tp = TextPainter(
        text: TextSpan(text: c.title, style: _titleStyle(context)),
        textScaler: ts,
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: width - 26);
      final over = tp.didExceedMaxLines;
      tp.dispose();
      return over;
    });
    return map +
        6 +
        9 +
        ts.scale(_title) * 1.15 * (two ? 2 : 1) +
        6 +
        ts.scale(TextSize.small) * 1.3 +
        13;
  }

  static const _title = TextSize.title;

  static TextStyle _titleStyle(BuildContext context) => display(
    _title,
    weight: FontWeight.w800,
    color: Theme.of(context).colorScheme.onSurface,
    height: 1.15,
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final g = nameColor('${c.id}${c.title}');
    return Pressable(
      onTap: onTap,
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: dark ? midnightCard : paperCard,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: dark ? 0.45 : 0.6),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: dark ? 0.3 : 0.06),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // the picture side of the postcard, set in from the edge like a printed photo
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(17),
                child: SizedBox(
                  height: map,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (c.pins.isEmpty)
                        _BlankCover(color: g)
                      else
                        RepaintBoundary(child: _PinMap(pins: c.pins)),
                      if (c.members.length > 1 || c.auto)
                        Positioned(
                          left: 8,
                          top: 8,
                          child: c.members.length > 1
                              ? _Faces(members: c.members)
                              : const _AutoTag(label: 'Auto', onMap: true),
                        ),
                      Positioned(
                        right: 7,
                        top: 7,
                        child: paperStamp(
                          c.displayEmoji,
                          size: 40,
                          ink: g,
                          tilt: stampTilt(c.id, max: 6),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(13, 9, 13, 13),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      c.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: _titleStyle(context),
                    ),
                    const Spacer(),
                    _Meta(c: c),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "4 places · Lisbon and Porto", or "· 2 cities" where both names won't fit on the card.
class _Meta extends StatelessWidget {
  final Collection c;
  const _Meta({required this.c});

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      color: Theme.of(context).hintColor,
      fontSize: TextSize.small,
      fontWeight: FontWeight.w600,
      height: 1.3,
    );
    if (c.count == 0) return Text('No places yet', maxLines: 1, style: style);
    final places = '${c.count} ${c.count == 1 ? 'place' : 'places'}';
    String line(String where) => where.isEmpty ? places : '$places · $where';
    return LayoutBuilder(
      builder: (context, box) {
        var text = line(c.where);
        if (c.cityCount > 1) {
          final tp = TextPainter(
            text: TextSpan(text: text, style: style),
            textScaler: MediaQuery.textScalerOf(context),
            textDirection: TextDirection.ltr,
            maxLines: 1,
          )..layout(maxWidth: box.maxWidth);
          if (tp.didExceedMaxLines) text = line('${c.cityCount} cities');
          tp.dispose();
        }
        return Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        );
      },
    );
  }
}

/// Where a list's places are, on a map too small to touch: one dot in its kind's colour for each, the newest on top.
class _PinMap extends StatelessWidget {
  final List<ListPin> pins;
  const _PinMap({required this.pins});

  @override
  Widget build(BuildContext context) {
    final pts = [for (final p in pins) LatLng(p.lat, p.lng)];
    final bounds = LatLngBounds.fromPoints(pts);
    final spread =
        (bounds.north - bounds.south) + (bounds.east - bounds.west).abs();
    return IgnorePointer(
      child: FlutterMap(
        options: MapOptions(
          backgroundColor: mapLand(context),
          backgroundGridOptions: null,
          initialCenter: bounds.center,
          initialZoom: 13,
          // room on the right and at the top for the stamp and the faces, so no dot hides under them
          initialCameraFit: spread > 0.002
              ? CameraFit.bounds(
                  bounds: bounds,
                  padding: const EdgeInsets.fromLTRB(18, 30, 50, 16),
                  maxZoom: 14,
                )
              : null,
          interactionOptions: const InteractionOptions(
            flags: InteractiveFlag.none,
          ),
        ),
        children: [
          spotTiles(context),
          MarkerLayer(
            markers: [
              for (final p in pins.reversed)
                Marker(
                  point: LatLng(p.lat, p.lng),
                  width: 13,
                  height: 13,
                  child: _Dot(color: typeColor(p.type)),
                ),
            ],
          ),
          // the data credit is said once, under the cards
          const MapCredits(data: false),
        ],
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  final Color color;
  const _Dot({required this.color});
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: Colors.white, width: 2),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.25),
          blurRadius: 3,
          offset: const Offset(0, 1),
        ),
      ],
    ),
  );
}

/// A list with nowhere on it yet: plain map paper in the list's own colour, waiting for its first dot.
class _BlankCover extends StatelessWidget {
  final Color color;
  const _BlankCover({required this.color});
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return CustomPaint(
      painter: _MapPaperPainter(
        paper: Color.alphaBlend(
          color.withValues(alpha: dark ? 0.22 : 0.14),
          dark ? midnightCard : paperCard,
        ),
        ink: color.withValues(alpha: dark ? 0.45 : 0.35),
      ),
    );
  }
}

/// Squared map paper: a dot at every crossing, every fourth line a little stronger.
class _MapPaperPainter extends CustomPainter {
  final Color paper, ink;
  const _MapPaperPainter({required this.paper, required this.ink});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = paper);
    const step = 14.0;
    final dot = Paint()..color = ink;
    final line = Paint()
      ..color = ink.withValues(alpha: ink.a * 0.5)
      ..strokeWidth = 1;
    for (var i = 0; i * step <= size.width; i++) {
      if (i % 4 == 2) {
        canvas.drawLine(
          Offset(i * step, 0),
          Offset(i * step, size.height),
          line,
        );
      }
    }
    for (var j = 0; j * step <= size.height; j++) {
      if (j % 4 == 2) {
        canvas.drawLine(
          Offset(0, j * step),
          Offset(size.width, j * step),
          line,
        );
      }
    }
    for (var i = 0; i * step <= size.width; i++) {
      for (var j = 0; j * step <= size.height; j++) {
        canvas.drawCircle(Offset(i * step, j * step), 1, dot);
      }
    }
  }

  @override
  bool shouldRepaint(_MapPaperPainter old) =>
      old.paper != paper || old.ink != ink;
}

/// Marks a list Spotlist made and keeps filling as you save. On a list's colour it is white; [onMap] it is a
/// solid chip, so it reads over streets.
class _AutoTag extends StatelessWidget {
  final String label;
  final bool onMap;
  const _AutoTag({required this.label, this.onMap = false});
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = onMap ? Theme.of(context).colorScheme.onSurface : Colors.white;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: onMap
            ? (dark ? midnightCard : paperCard)
            : Colors.white.withValues(alpha: 0.24),
        borderRadius: BorderRadius.circular(20),
        boxShadow: onMap
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.14),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.bolt_rounded, size: 13, color: fg),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg,
                fontSize: TextSize.small,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Overlapping initials of the people in a shared list.
class _Faces extends StatelessWidget {
  final List<Member> members;
  const _Faces({required this.members});

  @override
  Widget build(BuildContext context) {
    final shown = members.take(3).toList();
    return SizedBox(
      width: 22.0 + 16 * (shown.length - 1) + 4,
      height: 26,
      child: Stack(
        children: [
          for (final (i, m) in shown.indexed)
            Positioned(
              left: i * 16.0,
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: nameColor(m.displayName),
                  border: Border.all(color: Colors.white, width: 2),
                ),
                alignment: Alignment.center,
                child: Text(
                  m.displayName.isEmpty ? '?' : m.displayName[0].toUpperCase(),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: TextSize.tiny,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class CollectionScreen extends StatefulWidget {
  final int id;
  const CollectionScreen({super.key, required this.id});
  @override
  State<CollectionScreen> createState() => _CollectionScreenState();
}

class _CollectionScreenState extends State<CollectionScreen> {
  Collection? c;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await context.read<AppState>().api.collection(widget.id);
      if (mounted) setState(() => c = r);
    } catch (e) {
      if (mounted) setState(() => error = friendlyError(e));
    }
  }

  Future<void> _addFromSaves() async {
    final s = context.read<AppState>();
    final have = c!.items.map((p) => p.id).toSet();
    final picked = <int>{};
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.8,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Add from your saves',
                    style: display(TextSize.heading),
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  children: [
                    for (final p in s.places.where((p) => !have.contains(p.id)))
                      CheckboxListTile(
                        value: picked.contains(p.id),
                        onChanged: (v) {
                          Haptics.select();
                          setS(
                            () => v == true
                                ? picked.add(p.id)
                                : picked.remove(p.id),
                          );
                        },
                        activeColor: brand,
                        checkboxShape: const CircleBorder(),
                        secondary: TypeTile.of(p, size: 42),
                        title: Text(
                          p.name,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(p.where),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: MainButton(
                  onTap: picked.isEmpty ? null : () => Navigator.pop(ctx, true),
                  label: picked.isEmpty
                      ? 'Pick places'
                      : 'Add ${picked.length}',
                  icon: Icons.add_rounded,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (ok == true && mounted) {
      final added = await guard(
        context,
        () => s.addToCollection(widget.id, picked.toList()).then((_) => true),
      );
      if (added == true) Haptics.celebrate();
      _load();
    }
  }

  Future<void> _menu(String v, Collection col, AppState s) async {
    if (v == 'rename') {
      final ctl = TextEditingController(text: col.title);
      final t = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Rename list'),
          content: TextField(
            controller: ctl,
            autofocus: true,
            maxLength: 80, // the server's limit for a list name
            textCapitalization: TextCapitalization.sentences,
            onSubmitted: (v) => Navigator.pop(ctx, v),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, ctl.text),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (t != null && t.trim().isNotEmpty && mounted) {
        final done = await guard(
          context,
          () =>
              s.api.updateCollection(col.id, title: t.trim()).then((_) => true),
        );
        if (done == true) Haptics.success();
        await s.refreshCollections();
        _load();
      }
    } else if (v == 'friends') {
      final show = !col.friendsVisible;
      final done = await guard(
        context,
        () => s.api
            .updateCollection(col.id, friendsVisible: show)
            .then((_) => true),
      );
      if (done == true) {
        Haptics.success();
        if (mounted)
          toast(
            context,
            show
                ? 'Friends can see this list'
                : 'This list is hidden from friends',
          );
      }
      await s.refreshCollections();
      _load();
    } else if (v == 'delete' || v == 'leave') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(v == 'delete' ? 'Delete this list?' : 'Leave this list?'),
          content: Text(
            v == 'delete'
                ? 'The places stay in your saves. Everyone you shared it with loses access.'
                : 'You can rejoin with the invite code.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: brandDeep),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(v == 'delete' ? 'Delete' : 'Leave'),
            ),
          ],
        ),
      );
      if (ok == true && mounted) {
        Haptics.thud();
        final done = await guard(
          context,
          () =>
              (v == 'delete'
                      ? s.api.deleteCollection(col.id)
                      : s.api.leaveCollection(col.id))
                  .then((_) => true),
        );
        await s.refreshCollections();
        if (done == true && mounted) Navigator.pop(context);
      }
    }
  }

  Widget _circle(IconData icon, String label, VoidCallback onTap) => Tooltip(
    message: label,
    excludeFromSemantics: true,
    child: Pressable(
      label: label,
      onTap: onTap,
      child: Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.25),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: Colors.white, size: 21),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final col = c;
    final s = context.read<AppState>();
    final theme = Theme.of(context);
    if (error != null)
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(error!)),
      );
    if (col == null)
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: CircularProgressIndicator(color: brand)),
      );
    final g = nameColor('${col.id}${col.title}');
    final top = MediaQuery.of(context).padding.top;
    return Scaffold(
      floatingActionButton: MainButton(
        label: 'Add places',
        icon: Icons.add_rounded,
        expand: false,
        color: g,
        onTap: _addFromSaves,
      ),
      body: RefreshIndicator(
        color: brand,
        onRefresh: () {
          Haptics.pop(); // the pull let go: refreshing
          return _load();
        },
        edgeOffset: top + 200,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 110),
          children: [
            Container(
              padding: EdgeInsets.fromLTRB(16, top + 8, 16, 22),
              decoration: BoxDecoration(
                color: g,
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(34),
                ),
              ),
              child: Stack(
                children: [
                  // the big faded emoji sits up by the buttons, clear of the title however long it is
                  Positioned(
                    right: -18,
                    top: 44,
                    child: IgnorePointer(
                      child: Opacity(
                        opacity: 0.2,
                        child: Text(
                          col.displayEmoji,
                          style: const TextStyle(fontSize: 108, height: 1.1),
                        ),
                      ),
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          _circle(
                            Icons.arrow_back_rounded,
                            'Back',
                            () => Navigator.pop(context),
                          ),
                          const Spacer(),
                          if (col.items.length >= 2) ...[
                            _circle(
                              Icons.how_to_vote_rounded,
                              'Let friends pick',
                              () => startVote(
                                context,
                                from: col.items,
                                listName: col.title,
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          if (col.isOwner) ...[
                            _circle(Icons.person_add_alt_1_rounded, 'Invite', () {
                              Haptics.tap();
                              // iOS anchors the share sheet to a point; without one newer versions can drop it
                              final box =
                                  context.findRenderObject() as RenderBox?;
                              final mq = MediaQuery.of(context);
                              final origin = box == null
                                  ? null
                                  : Rect.fromLTWH(
                                      box.size.width - 110,
                                      mq.padding.top + 8,
                                      44,
                                      44,
                                    );
                              SharePlus.instance.share(
                                ShareParams(
                                  sharePositionOrigin: origin,
                                  // the link opens a page whose preview card shows the list (see /i/<code>)
                                  text:
                                      'Join my list "${col.title}" ${col.displayEmoji} on Spotlist\n${s.api.inviteUrl(col.inviteCode)}',
                                ),
                              );
                            }),
                            const SizedBox(width: 8),
                          ],
                          PopupMenuButton<String>(
                            onSelected: (v) => _menu(v, col, s),
                            itemBuilder: (_) => [
                              if (col.isOwner)
                                const PopupMenuItem(
                                  value: 'rename',
                                  child: Text('Rename'),
                                ),
                              if (col.isOwner && s.me?.shareMode == 'lists')
                                PopupMenuItem(
                                  value: 'friends',
                                  child: Text(
                                    col.friendsVisible
                                        ? 'Hide from friends'
                                        : 'Show to friends',
                                  ),
                                ),
                              if (col.isOwner)
                                const PopupMenuItem(
                                  value: 'delete',
                                  child: Text('Delete list'),
                                ),
                              if (!col.isOwner)
                                const PopupMenuItem(
                                  value: 'leave',
                                  child: Text('Leave list'),
                                ),
                            ],
                            child: Container(
                              width: 42,
                              height: 42,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.25),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.more_horiz_rounded,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 26),
                      paperStamp(
                        col.displayEmoji,
                        size: 70,
                        ink: g,
                        tilt: stampTilt(col.id, max: 6),
                        elevation: 3,
                      ),
                      const SizedBox(height: 14),
                      Text(
                        col.title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: display(
                          col.title.length > 22
                              ? TextSize.heading
                              : TextSize.hero,
                          color: Colors.white,
                          weight: FontWeight.w800,
                        ),
                      ),
                      if (col.auto)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: _AutoTag(
                            label: 'Spotlist files matching saves here',
                          ),
                        ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (col.members.isNotEmpty) ...[
                            _Faces(members: col.members),
                            const SizedBox(width: 10),
                          ],
                          Expanded(
                            child: Text(
                              [
                                '${col.count} ${col.count == 1 ? 'place' : 'places'}',
                                if (col.cities.isNotEmpty)
                                  col.cityCount > 3
                                      ? '${col.cities.take(3).join(', ')} and ${col.cityCount - 3} more'
                                      : col.cities.take(3).join(', '),
                              ].join(' · '),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.92),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (col.members.length > 1)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'With ${col.members.map((m) => m.displayName).join(', ')}',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.85),
                              fontSize: TextSize.small,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            if (col.items.any((p) => p.hasLocation))
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: MiniMap(
                  places: col.items,
                  height: 170,
                  radius: BorderRadius.circular(24),
                  zoom: 14,
                ),
              ),
            if (col.items.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 30),
                child: EmptyState(
                  icon: Icons.push_pin_rounded,
                  title: 'Nothing here yet',
                  body:
                      'Add places from your saves, or share links straight into this list.',
                ),
              ),
            const SizedBox(height: 6),
            for (final (i, p) in col.items.indexed)
              FadeSlideIn(
                key: ValueKey('ci${p.id}'),
                index: i < 8 ? i : 0,
                child: PlaceTile(
                  place: p,
                  divider: i > 0,
                  onTap: () =>
                      showPlaceSheet(context, p.id).then((_) => _load()),
                  trailing: IconButton(
                    icon: Icon(
                      Icons.remove_circle_outline_rounded,
                      color: theme.hintColor,
                    ),
                    tooltip: 'Remove from list',
                    onPressed: () async {
                      Haptics.thud();
                      await guard(
                        context,
                        () => s.api.removeFromCollection(col.id, p.id),
                      );
                      await s.refreshCollections();
                      _load();
                    },
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Join a friend's list with the code from their invite.
Future<void> showJoinDialog(BuildContext context) async {
  final ctl = TextEditingController();
  final code = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Join a list'),
      content: TextField(
        controller: ctl,
        autofocus: true,
        decoration: const InputDecoration(hintText: 'Invite code or link'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, ctl.text.trim()),
          child: const Text('Join'),
        ),
      ],
    ),
  );
  if (code == null || code.isEmpty || !context.mounted) return;
  await joinWithInvite(context, code);
}

/// The invite code inside whatever was given: a bare code, https://.../i/<code>, or spotlist://join/<code>.
String inviteCodeFrom(String text) {
  final t = text.trim();
  final u = Uri.tryParse(t);
  final segs = u?.pathSegments.where((x) => x.isNotEmpty).toList() ?? const [];
  return segs.isNotEmpty ? segs.last : t;
}

/// Join a list from an invite and open it.
Future<void> joinWithInvite(BuildContext context, String invite) async {
  final s = context.read<AppState>();
  final c = await guard(
    context,
    () => s.api.joinCollection(inviteCodeFrom(invite)),
  );
  if (c != null && context.mounted) {
    Haptics.celebrate();
    await s.refreshCollections();
    if (context.mounted) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => CollectionScreen(id: c.id)),
      );
    }
  }
}

// ------------------------------------------------------------------ the Lists tab
/// Every list you keep or share: the ones you made and the ones Spotlist started for you.
class ListsScreen extends StatelessWidget {
  const ListsScreen({super.key});

  Future<void> _newList(
    BuildContext context, {
    String title = '',
    String? emoji,
  }) async {
    final c = await showNewListDialog(context, title: title, emoji: emoji);
    if (c != null && context.mounted) _open(context, c.id);
  }

  void _open(BuildContext context, int id) {
    final s = context.read<AppState>();
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => CollectionScreen(id: id)),
    ).then((_) => s.refreshCollections().catchError((_) {}));
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final lists = s.collections;
    final shared = lists.where((c) => c.members.length > 1).length;
    // two postcards a row; with large text one, so names keep whole words, and its map a little taller
    final columns =
        MediaQuery.textScalerOf(context).scale(TextSize.body) >
            TextSize.body * 1.35
        ? 1
        : 2;
    final cardWidth =
        (MediaQuery.sizeOf(context).width - 32 - 14 * (columns - 1)) / columns;
    final map = columns == 1 ? 150.0 : 112.0;
    return TabPage(
      title: 'Lists',
      subtitle: lists.isEmpty
          ? 'Trips, cravings and plans, shared with friends'
          : [
              '${lists.length} ${lists.length == 1 ? 'list' : 'lists'}',
              if (shared > 0) '$shared shared',
            ].join(' · '),
      action: lists.isEmpty
          ? null
          : HeaderButton(
              icon: Icons.add_rounded,
              label: 'New list',
              onTap: () => _newList(context),
            ),
      onRefresh: () async {
        await guard(
          context,
          () => Future.wait([s.refreshCollections(), s.refreshPolls()]),
        );
      },
      slivers: [
        if (s.places.length >= 2)
          SliverToBoxAdapter(child: VotesStrip(polls: s.polls)),
        if (lists.isEmpty)
          SliverToBoxAdapter(
            child: EmptyState(
              icon: Icons.bookmarks_rounded,
              title: 'Make your first list',
              body:
                  'Group saves into trips, cravings or date ideas, and plan them with friends.',
              action: MainButton(
                label: 'New list',
                icon: Icons.add_rounded,
                onTap: () => _newList(context),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            sliver: SliverGrid.count(
              crossAxisCount: columns,
              mainAxisSpacing: 14,
              crossAxisSpacing: 14,
              childAspectRatio:
                  cardWidth /
                  CollectionCard.heightFor(context, lists, cardWidth, map: map),
              children: [
                for (final (i, c) in lists.indexed)
                  FadeSlideIn(
                    index: i,
                    child: CollectionCard(
                      c: c,
                      map: map,
                      onTap: () => _open(context, c.id),
                    ),
                  ),
              ],
            ),
          ),
        // one or two lists: a few more people often keep, a tap away
        if (lists.length <= 2 && s.places.isNotEmpty)
          SliverToBoxAdapter(
            child: _ListIdeas(
              lists: lists,
              places: s.places,
              onPick: (title, emoji) =>
                  _newList(context, title: title, emoji: emoji),
            ),
          ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 26, 20, 0),
            child: Center(
              child: Semantics(
                button: true,
                label: "Join a friend's list",
                excludeSemantics: true,
                child: Pressable(
                  onTap: () => showJoinDialog(context),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text.rich(
                      TextSpan(
                        children: [
                          const TextSpan(text: 'Got an invite?  '),
                          TextSpan(
                            text: "Join a friend's list",
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.primary,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                      style: TextStyle(
                        color: Theme.of(context).hintColor,
                        fontSize: TextSize.body,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        // the small maps on the cards use the same tiles as the big one, which asks for this credit
        if (lists.any((c) => c.pins.isNotEmpty))
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
              child: ValueListenableBuilder<MapStyle>(
                valueListenable: mapStyle, // the tiles can change after sign-in
                builder: (context, style, _) => Text(
                  'Map data ${style.attribution}',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).hintColor,
                    fontSize: TextSize.tiny,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Lists people often keep, as one-tap starts: the name and stamp are filled in, and can be changed.
class _ListIdeas extends StatelessWidget {
  final List<Collection> lists;
  final List<Place> places;
  final void Function(String title, String emoji) onPick;
  const _ListIdeas({
    required this.lists,
    required this.places,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    // the city with the most saves gets a list of its own; on a tie, the city of the first save (usually home)
    final byCity = <String, int>{};
    final first = <String, double>{};
    for (final p in places) {
      if (p.city.isEmpty) continue;
      byCity[p.city] = (byCity[p.city] ?? 0) + 1;
      final at = p.createdAt ?? double.infinity;
      if (at < (first[p.city] ?? double.infinity)) first[p.city] = at;
    }
    final city = byCity.isEmpty
        ? null
        : (byCity.keys.toList()..sort((a, b) {
                final more = byCity[b]! - byCity[a]!;
                return more != 0
                    ? more
                    : (first[a] ?? double.infinity).compareTo(
                        first[b] ?? double.infinity,
                      );
              }))
              .first;
    final taken = {for (final c in lists) c.title.trim().toLowerCase()};
    final ideas = [
      if (city != null) ('🗺️', 'Best of $city'),
      ('☕', 'Coffee to try'),
      ('🍜', 'Late-night food'),
      ('❤️', 'Date night'),
      ('✈️', 'Next trip'),
      ('🌿', 'Weekend escapes'),
    ].where((i) => !taken.contains(i.$2.toLowerCase())).take(4).toList();
    if (ideas.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListLabel(lists.isEmpty ? 'Or start from an idea' : 'Ideas for more'),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (i, (emoji, title)) in ideas.indexed)
                  FadeSlideIn(
                    index: i,
                    child: Semantics(
                      button: true,
                      label: 'Start a list: $title',
                      excludeSemantics: true,
                      child: Pressable(
                        onTap: () => onPick(title, emoji),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: dark ? midnightCard : paperCard,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: theme.colorScheme.outlineVariant,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(emoji, style: const TextStyle(fontSize: 17)),
                              const SizedBox(width: 8),
                              Text(
                                title,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: TextSize.small,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Icon(
                                Icons.add_rounded,
                                size: 17,
                                color: theme.hintColor,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
