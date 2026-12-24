import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../api.dart';
import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'friends.dart' show Avatar;
import 'pick.dart';
import 'place_sheet.dart';
import 'plan.dart';
import 'safety.dart';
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
Future<Collection?> showNewListDialog(BuildContext context) async {
  final ctl = TextEditingController();
  var emoji = _emojiChoices.first;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('New list'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctl,
              autofocus: true,
              maxLength: 80, // the server's limit for a list name
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                hintText: 'e.g. Goa weekend',
                counterText: '',
              ),
              onChanged: (_) => setS(() {}),
              onSubmitted: (v) {
                if (v.trim().isNotEmpty) Navigator.pop(ctx, true);
              },
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in _emojiChoices)
                  ChoiceChip(
                    label: Text(e, style: const TextStyle(fontSize: 18)),
                    selected: e == emoji,
                    showCheckmark: false,
                    onSelected: (_) {
                      Haptics.select();
                      setS(() => emoji = e);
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
            onPressed: ctl.text.trim().isEmpty
                ? null
                : () => Navigator.pop(ctx, true),
            child: const Text('Create'),
          ),
        ],
      ),
    ),
  );
  if (ok != true || ctl.text.trim().isEmpty || !context.mounted) return null;
  final c = await guard(
    context,
    () => context.read<AppState>().createCollection(ctl.text.trim(), emoji),
  );
  if (c != null) Haptics.success();
  return c;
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
              child: Text('Add to a list', style: display(24)),
            ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: Stamp(
                size: 46,
                tilt: -4,
                color: actionColor(ctx),
                child: Icon(Icons.add_rounded, color: inkOn(actionColor(ctx))),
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
                    toast(ctx, 'Added to ${c.title}', kind: ToastKind.good);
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
                      leading: paperStamp(
                        c.displayEmoji,
                        size: 46,
                        ink: listColor(c.id, c.tone),
                        tilt: stampTilt(c.id, max: 5),
                      ),
                      title: WholeWords(
                        child: Text(
                          c.title,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      subtitle: Text(
                        '${c.line}${c.members.length > 1 ? ' · shared' : ''}',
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
                          toast(
                            ctx,
                            'Added to ${c.title}',
                            kind: ToastKind.good,
                          );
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

/// A list as a poster: its emoji on a muted colour picked from its name, with who's in it.
class CollectionCard extends StatelessWidget {
  final Collection c;
  final VoidCallback onTap;
  const CollectionCard({super.key, required this.c, required this.onTap});

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 1.35, // a poster: its title is large, and opens larger
    child: Builder(builder: _card),
  );

  Widget _card(BuildContext context) {
    final g = listColor(c.id, c.tone);
    return Pressable(
      onTap: onTap,
      label: [c.title, c.line, if (c.members.length > 1) 'shared'].join(', '),
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: g,
          borderRadius: BorderRadius.circular(26),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.12),
              blurRadius: 18,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Stack(
          children: [
            // the post office's wavy lines, running off the card
            const Positioned(
              right: -30,
              top: 26,
              width: 150,
              height: 56,
              child: CustomPaint(painter: _FrankLines()),
            ),
            Padding(
              padding: const EdgeInsets.all(15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: c.members.length > 1
                              ? _Faces(members: c.members)
                              : c.auto
                              ? const _AutoTag(label: 'Auto')
                              : null,
                        ),
                      ),
                      // a postcard: the list's stamp stuck in the corner
                      paperStamp(
                        c.displayEmoji,
                        size: 66,
                        ink: g,
                        tilt: stampTilt(c.id, max: 6),
                      ),
                    ],
                  ),
                  const Spacer(),
                  WholeWords(
                    child: Text(
                      c.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: display(
                        19,
                        color: Colors.white,
                        weight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    c.line,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.88),
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Three wavy cancellation lines, as a postmark leaves across an envelope.
class _FrankLines extends CustomPainter {
  const _FrankLines();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.4
      ..color = Colors.white.withValues(alpha: 0.26);
    for (var i = 0; i < 4; i++) {
      final y = 6 + i * (size.height - 12) / 3;
      final path = Path()..moveTo(0, y);
      for (double x = 0; x <= size.width; x += 3) {
        path.lineTo(x, y + 3.4 * math.sin(x / 26 * 2 * math.pi));
      }
      canvas.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(_FrankLines old) => false;
}

/// Marks a list Spotlist made and keeps filling as you save.
class _AutoTag extends StatelessWidget {
  final String label;
  const _AutoTag({required this.label});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.24),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.bolt_rounded, size: 13, color: Colors.white),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    ),
  );
}

/// Overlapping initials of the people in a shared list.
class _Faces extends StatelessWidget {
  final List<Member> members;
  const _Faces({required this.members});

  @override
  Widget build(BuildContext context) {
    final shown = members.take(3).toList();
    return SizedBox(
      width: 26.0 + 19 * (shown.length - 1),
      height: 26,
      child: Stack(
        children: [
          for (final (i, m) in shown.indexed)
            Positioned(
              left: i * 19.0,
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: personColor(m.id, m.displayName),
                  border: Border.all(color: Colors.white, width: 2),
                ),
                alignment: Alignment.center,
                child: Text(
                  m.initial,
                  textScaler: TextScaler.noScaling,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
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

/// Scrolls like the rest of the phone, but the coloured header stays put at the top: no gap opens above it, and a
/// pull goes straight into refreshing.
class _HeldTop extends BouncingScrollPhysics {
  const _HeldTop({super.parent});

  @override
  _HeldTop applyTo(ScrollPhysics? ancestor) =>
      _HeldTop(parent: buildParent(ancestor));

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    final top = position.minScrollExtent;
    if (value < position.pixels && position.pixels <= top) {
      return value - position.pixels; // already at the top
    }
    if (value < top && top < position.pixels) return value - top;
    return 0;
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
  Timer? _watch;
  bool _busy =
      false; // a change of ours is on its way: don't show an older list over it

  @override
  void initState() {
    super.initState();
    _load();
    _watch = Timer.periodic(const Duration(seconds: 15), (_) => _peek());
  }

  @override
  void dispose() {
    _watch?.cancel();
    super.dispose();
  }

  /// While a shared list is open, what the others add or take out shows up by itself.
  Future<void> _peek() async {
    if ((c?.members.length ?? 0) < 2 || _busy) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null && life != AppLifecycleState.resumed) return;
    final was = c;
    try {
      final r = await context.read<AppState>().api.collection(widget.id);
      if (mounted && !_busy && identical(c, was)) setState(() => c = r);
    } catch (_) {} // the next look will do
  }

  Future<void> _load() async {
    try {
      final r = await context.read<AppState>().api.collection(widget.id);
      if (!mounted) return;
      setState(() {
        c = r;
        error = null;
      });
    } catch (e) {
      if (!mounted) return;
      // a refresh that didn't get through leaves what's on screen alone
      if (c == null) {
        setState(() => error = friendlyError(e));
      } else if (e is ApiException && e.status == 404) {
        // deleted, or no longer ours to see (its owner was blocked): nothing to stay here for
        context.read<AppState>().refreshCollections().catchError((_) {});
        if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
      } else {
        toast(context, friendlyError(e), kind: ToastKind.bad);
      }
    }
  }

  void _invite(Collection col) => inviteToList(context, col);

  /// Takes a place out of the list at once, with a moment to put it back.
  Future<void> _takeOut(Collection col, Place p) async {
    final s = context.read<AppState>();
    Haptics.thud();
    _busy = true;
    setState(
      () => c = col.withItems(col.items.where((x) => x.id != p.id).toList()),
    );
    final done = await guard(
      context,
      () => s.api.removeFromCollection(col.id, p.id).then((_) => true),
    );
    _busy = false;
    if (done == true) {
      Toasts.show(
        'Took ${p.name} out of this list',
        action: 'Undo',
        onAction: () async {
          Haptics.pop();
          try {
            await s.addToCollection(col.id, [p.id]);
          } catch (e) {
            Toasts.show(friendlyError(e), kind: ToastKind.bad);
          }
          if (mounted) _load();
        },
      );
    }
    s.refreshCollections().catchError((_) {});
    if (mounted) _load();
  }

  Future<void> _plan(Collection col) async {
    Haptics.tap();
    final s = context.read<AppState>();
    await openPlan(context, col);
    s.refreshCollections().catchError((_) {});
    if (mounted) _load();
  }

  Future<void> _people(Collection col) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => _PeopleSheet(
        list: col,
        onInvite: () {
          Navigator.pop(context);
          _invite(c ?? col);
        },
      ),
    );
    if (mounted) _load();
  }

  Future<void> _addFromSaves() async {
    final s = context.read<AppState>();
    final have = c!.items.map((p) => p.id).toSet();
    final free = s.places.where((p) => !have.contains(p.id)).toList();
    if (free.isEmpty) {
      Haptics.knock();
      toast(
        context,
        s.places.isEmpty
            ? 'Save a place first, then add it here.'
            : 'Every place you saved is already in this list.',
      );
      return;
    }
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
                  child: Text('Add from your saves', style: display(24)),
                ),
              ),
              Expanded(
                child: ListView(
                  children: [
                    for (final p in free)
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
                        activeColor: brandDeep,
                        checkboxShape: const CircleBorder(),
                        secondary: PlaceStamp(p, size: 46),
                        title: WholeWords(
                          child: Text(
                            p.name,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        subtitle: Text(p.line),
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
    if (v == 'people') return _people(col);
    if (v == 'pick') {
      return showPick(
        context,
        col.items,
        from: s.here,
        onOpen: (p) => showPlaceSheet(context, p.id).then((_) {
          if (mounted) _load();
        }),
      );
    }
    if (v == 'report') {
      final owner = col.members.where((m) => m.role == 'owner').firstOrNull;
      final blocked = await showReport(
        context,
        Reported.list,
        col.id,
        what: 'the list "${col.title}"',
        person: owner == null ? null : PersonRef(owner.id, owner.displayName),
      );
      if (blocked && mounted) Navigator.pop(context); // it's gone for us now
      return;
    }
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
        s.refreshCollections().catchError((_) {});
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
        if (mounted) {
          toast(
            context,
            show
                ? 'Friends can see this list'
                : 'This list is hidden from friends',
          );
        }
      }
      s.refreshCollections().catchError((_) {});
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
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFC02F3A),
                foregroundColor: Colors.white,
              ),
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
        s.refreshCollections().catchError((_) {});
        if (done == true && mounted) Navigator.pop(context);
      }
    }
  }

  Widget _circle(IconData icon, VoidCallback onTap, {required String label}) =>
      Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: Pressable(onTap: onTap, label: label, child: _disc(icon)),
      );

  Widget _disc(IconData icon) => Container(
    width: 46,
    height: 46,
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.22),
      shape: BoxShape.circle,
    ),
    child: Icon(icon, color: Colors.white, size: 22),
  );

  @override
  Widget build(BuildContext context) {
    final col = c;
    final s = context.read<AppState>();
    final theme = Theme.of(context);
    if (col == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: error == null
              ? const CircularProgressIndicator(color: brand)
              : EmptyState(
                  emoji: '📡',
                  title: "Couldn't open this list",
                  body: error!,
                  action: SoftButton(
                    label: 'Try again',
                    icon: Icons.refresh_rounded,
                    onTap: () {
                      setState(() => error = null);
                      _load();
                    },
                  ),
                ),
        ),
      );
    }
    final g = listColor(col.id, col.tone);
    final top = MediaQuery.paddingOf(context).top;
    final shared = col.members.length > 1;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light, // the header is deep, day and night
      child: Scaffold(
        body: RefreshIndicator(
          color: brand,
          onRefresh: () {
            Haptics.pop(); // the pull let go: refreshing
            return _load();
          },
          edgeOffset: top + 40,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(parent: _HeldTop()),
            padding: const EdgeInsets.only(bottom: 40),
            children: [
              Container(
                padding: EdgeInsets.fromLTRB(16, top + 8, 16, 20),
                decoration: BoxDecoration(
                  color: g,
                  borderRadius: const BorderRadius.vertical(
                    bottom: Radius.circular(34),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _circle(
                          Icons.arrow_back_rounded,
                          () => Navigator.pop(context),
                          label: 'Back',
                        ),
                        const Spacer(),
                        if (col.items.length >= 2) ...[
                          _circle(
                            Icons.how_to_vote_rounded,
                            () => startVote(
                              context,
                              from: col.items,
                              listName: col.title,
                            ),
                            label: 'Let friends vote on this list',
                          ),
                          const SizedBox(width: 8),
                        ],
                        PopupMenuButton<String>(
                          tooltip: 'More',
                          onSelected: (v) => _menu(v, col, s),
                          itemBuilder: (_) => [
                            if (col.items.length > 1)
                              menuItem(
                                context,
                                'pick',
                                Icons.casino_rounded,
                                'Pick one for me',
                              ),
                            if (col.isOwner)
                              menuItem(
                                context,
                                'rename',
                                Icons.edit_rounded,
                                'Rename',
                              ),
                            // here even before anyone joins, so a link sent by mistake can be stopped
                            if (col.isOwner && !col.auto)
                              menuItem(
                                context,
                                'people',
                                Icons.group_rounded,
                                'People and invite link',
                              ),
                            if (col.isOwner && s.me?.shareMode == 'lists')
                              menuItem(
                                context,
                                'friends',
                                col.friendsVisible
                                    ? Icons.visibility_off_rounded
                                    : Icons.visibility_rounded,
                                col.friendsVisible
                                    ? 'Hide from friends'
                                    : 'Show to friends',
                              ),
                            if (col.isOwner)
                              menuItem(
                                context,
                                'delete',
                                Icons.delete_rounded,
                                'Delete list',
                                danger: true,
                              ),
                            if (!col.isOwner)
                              menuItem(
                                context,
                                'report',
                                Icons.flag_rounded,
                                'Report list',
                              ),
                            if (!col.isOwner)
                              menuItem(
                                context,
                                'leave',
                                Icons.logout_rounded,
                                'Leave list',
                                danger: true,
                              ),
                          ],
                          child: _disc(Icons.more_horiz_rounded),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    _Fan(list: col, paper: g),
                    const SizedBox(height: 16),
                    WholeWords(
                      child: Text(
                        col.title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: display(
                          col.title.length > 40
                              ? 26
                              : col.title.length > 22
                              ? 30
                              : 34,
                          color: Colors.white,
                          weight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      [
                        col.count == 0
                            ? 'Nothing here yet'
                            : '${col.count} ${col.count == 1 ? 'place' : 'places'}',
                        if (col.cities.isNotEmpty)
                          col.cityCount > 3
                              ? '${col.cities.take(2).join(', ')} and ${col.cityCount - 2} more'
                              : col.cities.take(3).join(', '),
                      ].join(' · '),
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.95),
                        fontWeight: FontWeight.w600,
                        height: 1.4,
                      ),
                    ),
                    if (col.auto)
                      const Padding(
                        padding: EdgeInsets.only(top: 10),
                        child: _AutoTag(
                          label: 'Spotlist files matching saves here',
                        ),
                      ),
                    if (shared) ...[
                      const SizedBox(height: 10),
                      Pressable(
                        onTap: () => _people(col),
                        label:
                            'People in this list: ${col.members.map((m) => m.displayName).join(', ')}',
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          child: Row(
                            children: [
                              _Faces(members: col.members),
                              const SizedBox(width: 10),
                              Expanded(
                                child: WholeWords(
                                  child: Text(
                                    'With ${_names(col, s.me?.id)}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                    ),
                                  ),
                                ),
                              ),
                              const Icon(
                                Icons.chevron_right_rounded,
                                color: Colors.white,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: _HeaderButton(
                            icon: Icons.add_rounded,
                            label: 'Add places',
                            ink: g,
                            solid: true,
                            onTap: _addFromSaves,
                          ),
                        ),
                        if (col.isOwner) ...[
                          const SizedBox(width: 10),
                          Expanded(
                            child: _HeaderButton(
                              icon: Icons.person_add_alt_1_rounded,
                              label: 'Invite',
                              ink: g,
                              onTap: () => shared ? _people(col) : _invite(col),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              if (col.plan != null || col.items.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: col.plan == null
                      ? _PlanCard(onTap: () => _plan(col))
                      : TripTicket(list: col, onTap: () => _plan(col)),
                ),
              if (col.items.any((p) => p.hasLocation))
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: MiniMap(
                    places: col.items,
                    height: 180,
                    radius: BorderRadius.circular(24),
                    zoom: 14,
                  ),
                ),
              if (col.items.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 30),
                  child: EmptyState(
                    emoji: '📌',
                    title: 'Nothing here yet',
                    body:
                        'Tap Add places to pick from what you saved. You can also add a place from its own page.',
                  ),
                ),
              const SizedBox(height: 6),
              for (final (i, p) in col.items.indexed)
                FadeSlideIn(
                  key: ValueKey('ci${p.id}'),
                  index: i < 8 ? i : 0,
                  child: PlaceTile(
                    place: p,
                    badge: shared ? _addedBy(col, p) : null,
                    onTap: () => showPlaceSheet(context, p.id).then((_) {
                      if (mounted) _load();
                    }),
                    trailing: IconButton(
                      icon: Icon(
                        Icons.remove_circle_outline_rounded,
                        color: theme.hintColor,
                      ),
                      tooltip: 'Take ${p.name} out of this list',
                      onPressed: () => _takeOut(col, p),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// The face of whoever put a place in a shared list.
  Widget? _addedBy(Collection col, Place p) {
    final m = col.members.where((m) => m.id == p.addedBy).firstOrNull;
    if (m == null) return null;
    return Semantics(
      label: 'Added by ${m.displayName}',
      excludeSemantics: true,
      child: Avatar(PersonRef(m.id, m.displayName), size: 24, ring: true),
    );
  }

  static String _names(Collection col, int? me) {
    final others = [
      for (final m in col.members)
        if (m.id != me) m.displayName,
    ];
    return others.length <= 3
        ? others.join(', ')
        : '${others.take(2).join(', ')} and ${others.length - 2} more';
  }
}

/// The way into planning: what it does, in a line.
class _PlanCard extends StatelessWidget {
  final VoidCallback onTap;
  const _PlanCard({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Pressable(
      onTap: onTap,
      scale: 0.98,
      label: 'Plan the days',
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: Row(
          children: [
            Stamp(
              size: 44,
              tilt: -5,
              color: actionColor(context),
              child: Icon(
                Icons.route_rounded,
                size: 22,
                color: inkOn(actionColor(context)),
              ),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Plan the days',
                    style: display(17, weight: FontWeight.w800),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Nearby places, same day',
                    style: TextStyle(
                      color: theme.hintColor,
                      fontSize: 13.5,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: theme.hintColor),
          ],
        ),
      ),
    );
  }
}

/// The list's own stamp with its first few places fanned out behind it, like stamps tipped out of an envelope.
class _Fan extends StatelessWidget {
  final Collection list;
  final Color paper;
  const _Fan({required this.list, required this.paper});

  @override
  Widget build(BuildContext context) {
    final behind = [
      ...list.items.where((p) => p.photo.isNotEmpty),
      ...list.items.where((p) => p.photo.isEmpty),
    ].take(3).toList();
    return SizedBox(
      height: 84,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (final (i, p) in behind.indexed.toList().reversed)
            Positioned(
              left: 62.0 + i * 56,
              top: i.isOdd ? 6 : 14,
              child: FadeSlideIn(
                index: 2 + i * 2,
                child: _OnPaper(place: p, tilt: const [7.0, -5.0, 9.0][i]),
              ),
            ),
          paperStamp(
            list.displayEmoji,
            size: 78,
            ink: paper,
            tilt: stampTilt(list.id, max: 6),
            elevation: 4,
          ),
        ],
      ),
    );
  }
}

/// A place's stamp on white paper, whatever is behind it.
class _OnPaper extends StatelessWidget {
  final Place place;
  final double tilt;
  const _OnPaper({required this.place, required this.tilt});
  @override
  Widget build(BuildContext context) => Stamp(
    size: 64,
    tilt: tilt,
    elevation: 3,
    color: stampPaper,
    frame: Colors.transparent,
    child: Padding(
      padding: const EdgeInsets.all(8),
      child: PlaceFace(place, emoji: 26),
    ),
  );
}

class _HeaderButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color ink;
  final bool solid;
  final VoidCallback onTap;
  const _HeaderButton({
    required this.icon,
    required this.label,
    required this.ink,
    required this.onTap,
    this.solid = false,
  });

  @override
  Widget build(BuildContext context) {
    final fg = solid ? ink : Colors.white;
    return Pressable(
      onTap: onTap,
      feel: Haptics.tap,
      label: label,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: solid ? Colors.white : Colors.white.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 20, color: fg),
            const SizedBox(width: 7),
            Flexible(
              child: WholeWords(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: fg,
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Who is in a shared list. Its owner can take people out, or swap the invite link for a new one.
class _PeopleSheet extends StatefulWidget {
  final Collection list;
  final VoidCallback onInvite;
  const _PeopleSheet({required this.list, required this.onInvite});
  @override
  State<_PeopleSheet> createState() => _PeopleSheetState();
}

class _PeopleSheetState extends State<_PeopleSheet> {
  late List<Member> people = widget.list.members;
  int? _going;

  Future<bool> _sure(String title, String body, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(yes),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _remove(Member m) async {
    final ok = await _sure(
      'Take ${m.displayName} out?',
      "They won't see this list any more. What they added stays, and the invite link changes so the old one stops working.",
      'Take out',
    );
    if (!ok || !mounted) return;
    setState(() => _going = m.id);
    final s = context.read<AppState>();
    final done = await guard(
      context,
      () => s.api.removeMember(widget.list.id, m.id).then((_) => true),
    );
    if (!mounted) return;
    setState(() {
      _going = null;
      if (done == true) people = people.where((x) => x.id != m.id).toList();
    });
    if (done == true) Haptics.thud();
    s.refreshCollections().catchError((_) {});
  }

  Future<void> _about(Member m, String v) async {
    if (v == 'out') return _remove(m);
    final who = PersonRef(m.id, m.displayName);
    final blocked = v == 'block'
        ? await blockPerson(context, who)
        : await showReport(
            context,
            Reported.person,
            m.id,
            what: m.displayName,
            person: who,
          );
    if (!blocked || !mounted) return;
    // blocking the person whose list this is takes it away from us: the page behind notices when it loads again
    setState(() => people = people.where((x) => x.id != m.id).toList());
  }

  Future<void> _reset() async {
    final ok = await _sure(
      'Make a new invite link?',
      'The link you shared before stops working. Everyone already in the list stays.',
      'New link',
    );
    if (!ok || !mounted) return;
    final s = context.read<AppState>();
    final done = await guard(
      context,
      () => s.api.resetInvite(widget.list.id).then((_) => true),
    );
    if (done != true || !mounted) return;
    Haptics.success();
    toast(context, 'The old link no longer works', kind: ToastKind.good);
    s.refreshCollections().catchError((_) {});
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final me = context.read<AppState>().me?.id;
    final owner = widget.list.isOwner;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.75,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          children: [
            Text('In this list', style: display(24)),
            const SizedBox(height: 10),
            for (final m in people)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: personColor(m.id, m.displayName),
                      ),
                      child: Text(
                        m.initial,
                        textScaler: TextScaler.noScaling,
                        style: display(18, color: Colors.white),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          WholeWords(
                            child: Text(
                              m.id == me
                                  ? '${m.displayName} (you)'
                                  : m.displayName,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 15.5,
                              ),
                            ),
                          ),
                          Text(
                            m.role == 'owner'
                                ? 'Made this list'
                                : 'Can add and remove places',
                            style: TextStyle(
                              color: theme.hintColor,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_going == m.id)
                      const Padding(
                        padding: EdgeInsets.all(14),
                        child: SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.2),
                        ),
                      )
                    else if (m.id != me)
                      PopupMenuButton<String>(
                        tooltip: 'More about ${m.displayName}',
                        icon: Icon(
                          Icons.more_horiz_rounded,
                          color: theme.hintColor,
                        ),
                        onSelected: (v) => _about(m, v),
                        itemBuilder: (_) => [
                          if (owner)
                            menuItem(
                              context,
                              'out',
                              Icons.person_remove_rounded,
                              'Take out of this list',
                            ),
                          ...personMenu(
                            context,
                            PersonRef(m.id, m.displayName),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            if (owner) ...[
              const SizedBox(height: 14),
              MainButton(
                label: 'Invite someone',
                icon: Icons.person_add_alt_1_rounded,
                height: 52,
                onTap: widget.onInvite,
              ),
              const SizedBox(height: 6),
              TextButton.icon(
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: _reset,
                icon: const Icon(Icons.link_off_rounded, size: 19),
                label: const Text('Make a new invite link'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Sends a list's invite link. It opens a page with every place on it, day by day once the list is planned, and
/// whoever has Spotlist can join from there.
void inviteToList(BuildContext context, Collection col) {
  Haptics.tap();
  final s = context.read<AppState>();
  // iOS anchors the share sheet to a point; without one newer versions can drop it
  final box = context.findRenderObject() as RenderBox?;
  SharePlus.instance.share(
    ShareParams(
      sharePositionOrigin: box == null
          ? null
          : Rect.fromLTWH(box.size.width / 2 - 22, 120, 44, 44),
      // the link opens a page whose preview card shows the list (see /i/<code>)
      text:
          '${col.plan == null ? 'Join my list "${col.title}"' : 'The plan for "${col.title}"'} ${col.displayEmoji} on Spotlist\n${s.api.inviteUrl(col.inviteCode)}',
    ),
  );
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
    s.refreshCollections().catchError((_) {});
    if (context.mounted) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => CollectionScreen(id: c.id)),
      );
    }
  }
}
