import 'package:flutter/material.dart';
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
Future<Collection?> showNewListDialog(BuildContext context) async {
  final ctl = TextEditingController();
  var emoji = _emojiChoices.first;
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
            onPressed: () => Navigator.pop(ctx, true),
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
              leading: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: brand,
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

/// A list as a poster: its emoji on a muted colour picked from its name, with who's in it.
class CollectionCard extends StatelessWidget {
  final Collection c;
  final VoidCallback onTap;
  const CollectionCard({super.key, required this.c, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final g = nameColor('${c.id}${c.title}');
    return Pressable(
      onTap: onTap,
      child: Container(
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
            // a big faded emoji as texture
            Positioned(
              right: -14,
              bottom: -18,
              child: Opacity(
                opacity: 0.22,
                child: Text(
                  c.displayEmoji,
                  style: const TextStyle(fontSize: 110),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (c.members.length > 1)
                        _Faces(members: c.members)
                      else if (c.auto)
                        const _AutoTag(label: 'Auto'),
                      const Spacer(),
                      // a postcard: the list's stamp stuck in the corner
                      paperStamp(
                        c.displayEmoji,
                        size: 48,
                        ink: g,
                        tilt: stampTilt(c.id, max: 6),
                      ),
                    ],
                  ),
                  const Spacer(),
                  Text(
                    c.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: display(
                      19,
                      color: Colors.white,
                      weight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    [
                      '${c.count} ${c.count == 1 ? 'place' : 'places'}',
                      if (c.cities.isNotEmpty) c.cities.first,
                    ].join(' · '),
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
                  child: Text('Add from your saves', style: display(24)),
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

  Widget _circle(IconData icon, VoidCallback onTap, {String? tooltip}) =>
      Tooltip(
        message: tooltip ?? '',
        child: Pressable(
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
                            () => Navigator.pop(context),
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
                              tooltip: 'Let friends pick',
                            ),
                            const SizedBox(width: 8),
                          ],
                          if (col.isOwner) ...[
                            _circle(Icons.person_add_alt_1_rounded, () {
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
                            }, tooltip: 'Invite'),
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
                          col.title.length > 40
                              ? 26
                              : col.title.length > 22
                              ? 30
                              : 34,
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
                                  col.cities.take(3).join(', '),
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
                              fontSize: 13,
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

  Future<void> _newList(BuildContext context) async {
    final c = await showNewListDialog(context);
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
              crossAxisCount: 2,
              mainAxisSpacing: 14,
              crossAxisSpacing: 14,
              childAspectRatio: 0.92,
              children: [
                for (final (i, c) in lists.indexed)
                  FadeSlideIn(
                    index: i,
                    child: CollectionCard(
                      c: c,
                      onTap: () => _open(context, c.id),
                    ),
                  ),
              ],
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
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
