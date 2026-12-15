import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

// ------------------------------------------------------------------ avatar
/// A round flat badge with someone's initial. Same colours as their add-me card.
class Avatar extends StatelessWidget {
  final PersonRef person;
  final double size;
  final bool ring;
  const Avatar(this.person, {super.key, this.size = 44, this.ring = false});

  @override
  Widget build(BuildContext context) {
    final g = nameColor('${person.id}${person.displayName}');
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(ring ? size * 0.06 : 0),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: ring ? Theme.of(context).colorScheme.surface : null,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: size * 0.25,
            offset: Offset(0, size * 0.08),
          ),
        ],
      ),
      child: Container(
        decoration: BoxDecoration(shape: BoxShape.circle, color: g),
        alignment: Alignment.center,
        child: Text(
          person.initial,
          style: display(
            size * 0.44,
            weight: FontWeight.w800,
            color: Colors.white,
            height: 1,
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ sharing my link
Rect? _origin(BuildContext context) {
  final box = context.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// Share my add-me link. Its preview card shows my name, how many spots and which cities, never the places.
Future<void> shareMyLink(BuildContext context) async {
  final s = context.read<AppState>();
  if (s.friendLink.isEmpty) await guard(context, s.refreshFriends);
  if (!context.mounted || s.friendLink.isEmpty) return;
  Haptics.tap();
  await SharePlus.instance.share(
    ShareParams(
      sharePositionOrigin: _origin(context),
      text:
          "Let's swap maps on Spotlist: see the places I've saved and show me yours 📍\n${s.friendLink}",
    ),
  );
}

/// Opening someone's add-me link (spotlist://friend/<code> or https://…/f/<code>).
Future<void> addFriendFromLink(BuildContext context, String code) async {
  final s = context.read<AppState>();
  final r = await guard(context, () => s.api.addFriendByCode(code));
  if (r == null || !context.mounted) return;
  Haptics.celebrate();
  s.refreshFriends().catchError((_) {});
  await showModalBottomSheet(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (_) => _NewFriendSheet(friend: r.friend, already: r.already),
  );
}

class _NewFriendSheet extends StatelessWidget {
  final Friend friend;
  final bool already;
  const _NewFriendSheet({required this.friend, required this.already});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.all(12),
      padding: EdgeInsets.fromLTRB(
        24,
        28,
        24,
        20 + MediaQuery.of(context).padding.bottom,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(32),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FadeSlideIn(
            child: Floaty(
              lift: 6,
              child: Avatar(friend.person, size: 92, ring: true),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            already
                ? "You're already friends"
                : "You and ${friend.person.first} are friends",
            textAlign: TextAlign.center,
            style: display(TextSize.heading),
          ),
          const SizedBox(height: 8),
          Text(
            friend.places == 0
                ? "Their map is empty for now. You'll see their saves here as they add them."
                : 'Their ${friend.places} saved ${friend.places == 1 ? 'spot is' : 'spots are'} on your Friends tab now.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: theme.hintColor,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 22),
          MainButton(
            label: friend.places == 0
                ? 'Done'
                : "See ${friend.person.first}'s map",
            icon: friend.places == 0 ? Icons.check_rounded : Icons.map_rounded,
            onTap: () {
              Navigator.pop(context);
              if (friend.places > 0) openFriend(context, friend.id);
            },
          ),
        ],
      ),
    );
  }
}

void openFriend(BuildContext context, int id) {
  Haptics.tap();
  Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => FriendScreen(friendId: id)));
}

// ------------------------------------------------------------------ the Friends tab
/// Friends' maps: who's asking, who you swap with, and what they've been saving lately.
class FriendsScreen extends StatelessWidget {
  const FriendsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final friends = s.friendsInfo.friends;
    final spots = friends.fold(0, (n, f) => n + f.places);
    return TabPage(
      title: 'Friends',
      subtitle: friends.isEmpty
          ? null
          : [
              '${friends.length} ${friends.length == 1 ? 'friend' : 'friends'}',
              if (spots > 0)
                '$spots ${spots == 1 ? 'spot' : 'spots'} between them',
            ].join(' · '),
      action: friends.isEmpty
          ? null
          : HeaderButton(
              icon: Icons.person_add_alt_1_rounded,
              label: 'Add',
              onTap: () => showAddFriends(context),
            ),
      onRefresh: () async {
        await guard(context, () => s.refreshFriends().then((_) => true));
      },
      slivers: friendsTab(context, s),
    );
  }
}

List<Widget> friendsTab(BuildContext context, AppState s) {
  final info = s.friendsInfo;
  if (!s.friendsLoaded) {
    return const [
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.all(48),
          child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
        ),
      ),
    ];
  }
  return [
    if (info.incoming.isNotEmpty) ...[
      const SliverToBoxAdapter(child: SectionLabel('Asking to be friends')),
      SliverList.builder(
        itemCount: info.incoming.length,
        itemBuilder: (_, i) => FadeSlideIn(
          index: i,
          child: _RequestCard(friend: info.incoming[i]),
        ),
      ),
    ],
    if (info.friends.isEmpty)
      SliverToBoxAdapter(child: _NoFriendsYet(outgoing: info.outgoing))
    else ...[
      SliverToBoxAdapter(child: _FriendRow(friends: info.friends)),
      SliverToBoxAdapter(
        child: SectionLabel(s.feed.isEmpty ? 'Lately' : 'Lately from friends'),
      ),
      if (s.feed.isEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Text(
              "Nothing new in the last month. When a friend saves a spot or goes somewhere, it shows up here.",
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontWeight: FontWeight.w600,
                height: 1.4,
              ),
            ),
          ),
        )
      else
        SliverList.builder(
          itemCount: s.feed.length,
          itemBuilder: (_, i) => FadeSlideIn(
            index: math.min(i, 8),
            child: _FeedCard(g: s.feed[i]),
          ),
        ),
      if (info.outgoing.isNotEmpty) ...[
        const SliverToBoxAdapter(child: SectionLabel('Waiting for them')),
        SliverList.builder(
          itemCount: info.outgoing.length,
          itemBuilder: (_, i) => _PendingRow(friend: info.outgoing[i]),
        ),
      ],
    ],
  ];
}

class _NoFriendsYet extends StatelessWidget {
  final List<Friend> outgoing;
  const _NoFriendsYet({required this.outgoing});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(22, 26, 22, 22),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              color: brand.withValues(alpha: 0.10),
              border: Border.all(color: brand.withValues(alpha: 0.18)),
            ),
            child: Column(
              children: [
                const _AvatarCluster(),
                const SizedBox(height: 18),
                Text(
                  'Swap maps with friends',
                  style: display(TextSize.heading),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  "See every spot your friends saved, where they've been and what they loved. "
                  'Find out who already saved the place you\'re looking at.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: theme.hintColor,
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 20),
                Builder(
                  builder: (bc) => MainButton(
                    label: 'Send my link',
                    icon: Icons.ios_share_rounded,
                    onTap: () => shareMyLink(bc),
                  ),
                ),
                const SizedBox(height: 10),
                SoftButton(
                  label: 'Add by username',
                  icon: Icons.alternate_email_rounded,
                  height: 50,
                  onTap: () => showAddFriends(context, focusUsername: true),
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.lock_rounded, size: 14, color: theme.hintColor),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        'Your notes and screenshots are never shared.',
                        style: TextStyle(
                          color: theme.hintColor,
                          fontSize: TextSize.small,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (outgoing.isNotEmpty) ...[
            const SectionLabel(
              'Waiting for them',
              padding: EdgeInsets.fromLTRB(4, 22, 4, 8),
            ),
            for (final f in outgoing)
              _PendingRow(friend: f, margin: EdgeInsets.zero),
          ],
        ],
      ),
    );
  }
}

/// Three overlapping avatar bubbles with little pins, for the empty state.
class _AvatarCluster extends StatelessWidget {
  const _AvatarCluster();

  @override
  Widget build(BuildContext context) {
    Widget bubble(IconData icon, Color g, double size) => Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: g,
        border: Border.all(
          color: Theme.of(context).colorScheme.surface,
          width: 4,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: size * 0.44, color: Colors.white),
    );
    return SizedBox(
      height: 96,
      width: 210,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned(
            left: 8,
            top: 18,
            child: Floaty(
              lift: 4,
              child: bubble(Icons.ramen_dining_rounded, nameColor('a1'), 64),
            ),
          ),
          Positioned(
            right: 8,
            top: 18,
            child: Floaty(
              lift: 5,
              child: bubble(Icons.beach_access_rounded, nameColor('c3'), 64),
            ),
          ),
          Floaty(lift: 6, child: bubble(Icons.local_cafe_rounded, brand, 86)),
        ],
      ),
    );
  }
}

class _RequestCard extends StatefulWidget {
  final Friend friend;
  const _RequestCard({required this.friend});
  @override
  State<_RequestCard> createState() => _RequestCardState();
}

class _RequestCardState extends State<_RequestCard> {
  bool busy = false;

  Future<void> _answer(bool yes) async {
    final s = context.read<AppState>();
    setState(() => busy = true);
    final ok = await guard(context, () async {
      yes
          ? await s.api.acceptFriend(widget.friend.id)
          : await s.api.removeFriend(widget.friend.id);
      return true;
    });
    if (!mounted) return;
    setState(() => busy = false);
    if (ok == true) {
      yes ? Haptics.celebrate() : Haptics.tap();
      await s.refreshFriends();
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.friend;
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: brand.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Avatar(f.person, size: 48),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  f.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: display(TextSize.title),
                ),
                const SizedBox(height: 2),
                Text(
                  'wants to swap maps',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.hintColor,
                    fontWeight: FontWeight.w600,
                    fontSize: TextSize.small,
                  ),
                ),
              ],
            ),
          ),
          if (busy)
            const Padding(
              padding: EdgeInsets.all(12),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              ),
            )
          else ...[
            IconButton(
              tooltip: 'Not now',
              onPressed: () => _answer(false),
              icon: Icon(Icons.close_rounded, color: theme.hintColor),
            ),
            MainButton(
              label: 'Accept',
              expand: false,
              height: 40,
              onTap: () => _answer(true),
            ),
          ],
        ],
      ),
    );
  }
}

class _PendingRow extends StatelessWidget {
  final Friend friend;
  final EdgeInsets margin;
  const _PendingRow({
    required this.friend,
    this.margin = const EdgeInsets.symmetric(horizontal: 16),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: margin,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        leading: Opacity(opacity: 0.75, child: Avatar(friend.person, size: 40)),
        title: Text(
          friend.name,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          friend.at == null
              ? 'Request sent'
              : 'Request sent ${ago(friend.at!)}',
          style: TextStyle(color: theme.hintColor, fontSize: TextSize.small),
        ),
        trailing: TextButton(
          onPressed: () async {
            final s = context.read<AppState>();
            final ok = await guard(context, () async {
              await s.api.removeFriend(friend.id);
              return true;
            });
            if (ok == true) {
              Haptics.tap();
              await s.refreshFriends();
            }
          },
          child: const Text('Cancel'),
        ),
      ),
    );
  }
}

/// A horizontal row of friend bubbles, with an add bubble first.
class _FriendRow extends StatelessWidget {
  final List<Friend> friends;
  const _FriendRow({required this.friends});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ts = MediaQuery.textScalerOf(context);
    Widget cell({
      required Widget top,
      required String label,
      String? sub,
      required VoidCallback onTap,
    }) => Pressable(
      onTap: onTap,
      child: SizedBox(
        width: (76 * ts.scale(TextSize.small) / TextSize.small).clamp(
          76.0,
          120.0,
        ),
        child: Column(
          children: [
            top,
            const SizedBox(height: 7),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: TextSize.small,
              ),
            ),
            if (sub != null)
              Text(
                sub,
                maxLines: 1,
                style: TextStyle(
                  color: theme.hintColor,
                  fontSize: TextSize.tiny,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
      ),
    );
    // the row is as tall as a face and its two lines of words at the text size in use
    return SizedBox(
      height:
          14 +
          58 +
          7 +
          ts.scale(TextSize.small) * 1.35 +
          ts.scale(TextSize.tiny) * 1.35 +
          6,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 0),
        children: [
          cell(
            top: Container(
              width: 58,
              height: 58,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: brand.withValues(alpha: 0.55),
                  width: 2,
                ),
                color: brand.withValues(alpha: 0.08),
              ),
              child: const Icon(
                Icons.person_add_alt_1_rounded,
                color: brandDeep,
                size: 24,
              ),
            ),
            label: 'Add',
            sub: 'friends',
            onTap: () => showAddFriends(context),
          ),
          for (final (i, f) in friends.indexed)
            FadeSlideIn(
              index: math.min(i, 10),
              child: cell(
                top: Avatar(f.person, size: 58),
                label: f.person.first,
                sub: f.shares == 'none'
                    ? 'private'
                    : '${f.places} ${f.places == 1 ? 'spot' : 'spots'}',
                onTap: () => openFriend(context, f.id),
              ),
            ),
        ],
      ),
    );
  }
}

class _FeedCard extends StatefulWidget {
  final FeedGroup g;
  const _FeedCard({required this.g});

  @override
  State<_FeedCard> createState() => _FeedCardState();
}

class _FeedCardState extends State<_FeedCard> {
  /// Places saved from this card just now, marked before the feed loads again and says so itself.
  final saved = <int>{};
  final saving = <int>{};

  bool _yours(Place p) => p.alsoMine || saved.contains(p.id);

  Future<void> _save(Place p) async {
    if (saving.contains(p.id) || _yours(p)) return;
    Haptics.tap();
    setState(() => saving.add(p.id));
    final s = context.read<AppState>();
    final mine = await guard(context, () => s.api.copyPlace(p.id));
    if (!mounted) return;
    setState(() {
      saving.remove(p.id);
      if (mine != null) saved.add(p.id);
    });
    if (mine == null) return;
    Haptics.success();
    toast(context, '${p.name} is on your map now');
    s.refreshPlaces().catchError((_) {});
    s.refreshFriends().catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final g = widget.g;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final ts = MediaQuery.textScalerOf(context);
    final what = g.visited
        ? (g.count == 1
              ? 'went to ${g.places.first.name}'
              : 'went to ${g.count} spots')
        : (g.count == 1
              ? 'saved ${g.places.first.name}'
              : 'saved ${g.count} spots');
    final where = g.city.isNotEmpty ? ' in ${g.city}' : '';
    // of the whole group, not only the places shown: the server counts the rest
    final yours =
        g.yoursToo +
        g.places.where((p) => !p.alsoMine && saved.contains(p.id)).length;
    final single = g.places.length == 1;
    // with big text the time goes under the line, so the line keeps the card's width
    final big = ts.scale(TextSize.body) > TextSize.body * 1.35;
    final when = Text(
      ago(g.at),
      style: TextStyle(
        color: theme.hintColor,
        fontSize: TextSize.small,
        fontWeight: FontWeight.w600,
      ),
    );
    // who posted it and what to try there, else what kind of place it is (the city is in the line above)
    String sub(Place p) {
      final plain = [p.typeLabel, if (p.city.isNotEmpty) p.city].join(' · ');
      if (p.memory != plain) return p.memory;
      return g.city.isEmpty ? plain : p.typeLabel;
    }

    Widget ticket(Place p, {double? width}) => _FeedPlace(
      p: p,
      width: width,
      yours: _yours(p),
      saving: saving.contains(p.id),
      sub: sub(p),
      onSave: () => _save(p),
    );
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.55,
        ),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Pressable(
            onTap: () => openFriend(context, g.friend.id),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
              child: Row(
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Avatar(g.friend, size: 40),
                      Positioned(
                        right: -4,
                        bottom: -4,
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: g.visited ? leaf : brand,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: theme.colorScheme.surface,
                              width: 2,
                            ),
                          ),
                          child: Icon(
                            g.visited
                                ? Icons.check_rounded
                                : Icons.bookmark_rounded,
                            size: 10,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: g.friend.first,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              TextSpan(text: ' $what$where'),
                            ],
                          ),
                          maxLines: big ? 4 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: TextSize.body,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                          ),
                        ),
                        if (g.count > 1 && yours > 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              yours >= g.count
                                  ? 'You have every one of them'
                                  : 'You have $yours of these',
                              style: TextStyle(
                                color: dark ? leaf : leafDeep,
                                fontSize: TextSize.small,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        if (big) when,
                      ],
                    ),
                  ),
                  if (!big) ...[const SizedBox(width: 8), when],
                ],
              ),
            ),
          ),
          if (single)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: ticket(g.places.first),
            )
          else
            SizedBox(
              height: _FeedPlace.heightFor(ts) + 10,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                children: [
                  for (final p in g.places)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ticket(
                        p,
                        width: (264 * ts.scale(TextSize.small) / TextSize.small)
                            .clamp(264.0, 340.0),
                      ),
                    ),
                  if (g.count > g.places.length)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.only(left: 4, right: 6),
                        child: Text(
                          '+${g.count - g.places.length} more',
                          style: TextStyle(
                            color: theme.hintColor,
                            fontWeight: FontWeight.w700,
                            fontSize: TextSize.small,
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

/// One of a friend's places in the feed, as a little ticket: its stamp, its name and a line under it, and at the
/// end a round button that puts it on your own map. Once it's yours the button turns into a green tick and the
/// line says so.
class _FeedPlace extends StatelessWidget {
  final Place p;
  final String sub;
  final bool yours, saving;
  final double? width;
  final VoidCallback onSave;
  const _FeedPlace({
    required this.p,
    required this.sub,
    required this.yours,
    required this.saving,
    required this.onSave,
    this.width,
  });

  /// As tall as a finger needs (48 inside its border), or as its two lines of words at the text size in use.
  static double heightFor(TextScaler ts) => math.max(
    52,
    16 + ts.scale(TextSize.small) * 1.3 + 1 + ts.scale(TextSize.tiny) * 1.3,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final ok = dark ? leaf : leafDeep;
    final h = heightFor(MediaQuery.textScalerOf(context));
    // in the sideways row every ticket is the same height; alone, it takes two lines under the name
    final alone = width == null;
    // a step lighter than the card it sits on: white by day, the raised grey at night
    final fill = dark
        ? theme.colorScheme.surfaceContainerHighest
        : theme.colorScheme.surface;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
      width: width,
      height: alone ? null : h,
      constraints: BoxConstraints(minHeight: h),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: yours ? ok.withValues(alpha: dark ? 0.5 : 0.35) : fill,
          width: 1.2,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Pressable(
              onTap: () {
                Haptics.tap();
                showPlaceSheet(context, p.id);
              },
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  7,
                  alone ? 8 : 0,
                  2,
                  alone ? 8 : 0,
                ),
                child: Row(
                  children: [
                    Stamp.type(context, type: p.type, size: 34),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            p.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: TextSize.small,
                              height: 1.3,
                            ),
                          ),
                          const SizedBox(height: 1),
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 220),
                            layoutBuilder: (cur, prev) => Stack(
                              alignment: Alignment.centerLeft,
                              children: [...prev, ?cur],
                            ),
                            child: Text(
                              yours ? 'You saved this too' : sub,
                              key: ValueKey(yours),
                              maxLines: alone ? 2 : 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: yours ? ok : theme.hintColor,
                                fontWeight: FontWeight.w700,
                                fontSize: TextSize.tiny,
                                height: 1.3,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(
            width: 48,
            height: alone ? 52 : h,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 360),
              switchInCurve: Curves.easeOutBack,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, a) => ScaleTransition(
                scale: a,
                child: FadeTransition(opacity: a, child: child),
              ),
              child: yours
                  ? ExcludeSemantics(
                      key: const ValueKey('yours'),
                      child: Center(
                        child: Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: ok.withValues(alpha: dark ? 0.2 : 0.12),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.check_rounded, size: 18, color: ok),
                        ),
                      ),
                    )
                  : Pressable(
                      key: const ValueKey('save'),
                      label: 'Save ${p.name} to my map',
                      onTap: saving ? null : onSave,
                      scale: 0.85,
                      child: Center(
                        child: Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: brand.withValues(alpha: dark ? 0.2 : 0.13),
                            shape: BoxShape.circle,
                          ),
                          child: saving
                              ? const Padding(
                                  padding: EdgeInsets.all(9),
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: brand,
                                  ),
                                )
                              : Icon(
                                  Icons.bookmark_add_rounded,
                                  size: 19,
                                  color: dark ? brand : brandDeep,
                                ),
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ add friends sheet
Future<void> showAddFriends(
  BuildContext context, {
  bool focusUsername = false,
}) {
  Haptics.tap();
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _AddFriendsSheet(focusUsername: focusUsername),
  );
}

class _AddFriendsSheet extends StatefulWidget {
  final bool focusUsername;
  const _AddFriendsSheet({required this.focusUsername});
  @override
  State<_AddFriendsSheet> createState() => _AddFriendsSheetState();
}

class _AddFriendsSheetState extends State<_AddFriendsSheet> {
  final name = TextEditingController();
  bool sending = false;
  String? result;
  bool resultGood = false;

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final s = context.read<AppState>();
    final u = name.text.trim().replaceFirst('@', '');
    if (u.isEmpty) return;
    setState(() {
      sending = true;
      result = null;
    });
    try {
      final st = await s.api.requestFriend(u);
      Haptics.success();
      if (st == 'friends') Haptics.celebrate();
      result = st == 'friends'
          ? "You're friends now! They'd already asked you."
          : 'Request sent to @$u';
      resultGood = true;
      name.clear();
      s.refreshFriends().catchError((_) {});
    } on ApiException catch (e) {
      Haptics.error();
      result = e.message;
      resultGood = false;
    }
    if (mounted) setState(() => sending = false);
  }

  Future<void> _newLink() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Make a new link?'),
        content: const Text(
          "Your old link stops working, so nobody new can add you with it. Friends you already have stay.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Keep it'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('New link'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final s = context.read<AppState>();
    final code = await guard(context, s.api.resetFriendCode);
    if (code != null && mounted) {
      Haptics.success();
      await s.refreshFriends();
      if (mounted)
        toast(context, 'New link ready. The old one no longer works.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final theme = Theme.of(context);
    final link = s.friendLink;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
        padding: EdgeInsets.fromLTRB(
          22,
          10,
          22,
          18 + MediaQuery.of(context).padding.bottom,
        ),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(32),
        ),
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  width: 42,
                  height: 5,
                  margin: const EdgeInsets.only(bottom: 18),
                  decoration: BoxDecoration(
                    color: theme.hintColor.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              Text('Add friends', style: display(TextSize.heading)),
              const SizedBox(height: 6),
              Text(
                'Anyone who opens your link becomes your friend, and you both see each other\'s maps.',
                style: TextStyle(
                  color: theme.hintColor,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 18),
              // the link card
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: nameColor('${s.me?.id}${s.me?.displayName}'),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (s.me != null)
                          Avatar(
                            PersonRef(s.me!.id, s.me!.displayName),
                            size: 40,
                            ring: true,
                          ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                "${s.me?.displayName ?? 'Your'}'s map",
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: display(
                                  TextSize.title,
                                  color: Colors.white,
                                ),
                              ),
                              Text(
                                link.isEmpty
                                    ? 'Getting your link…'
                                    : 'Your add-me link · /f/${link.split('/').last}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.85),
                                  fontSize: TextSize.small,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: Builder(
                            builder: (bc) => _WhiteButton(
                              icon: Icons.ios_share_rounded,
                              label: 'Send link',
                              onTap: link.isEmpty
                                  ? null
                                  : () => shareMyLink(bc),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _WhiteButton(
                            icon: Icons.copy_rounded,
                            label: 'Copy',
                            ghost: true,
                            onTap: link.isEmpty
                                ? null
                                : () {
                                    Clipboard.setData(
                                      ClipboardData(text: link),
                                    );
                                    Haptics.success();
                                    toast(context, 'Link copied');
                                  },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              Text('Or add by username', style: display(TextSize.title)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: name,
                      autofocus: widget.focusUsername,
                      autocorrect: false,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      onTapOutside: (_) =>
                          FocusManager.instance.primaryFocus?.unfocus(),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                          RegExp(r'[@A-Za-z0-9_.]'),
                        ),
                      ],
                      decoration: InputDecoration(
                        hintText: 'username',
                        prefixIcon: const Icon(Icons.alternate_email_rounded),
                        filled: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  MainButton(
                    label: 'Add',
                    expand: false,
                    height: 52,
                    busy: sending,
                    onTap: _send,
                  ),
                ],
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 220),
                child: result == null
                    ? const SizedBox(width: double.infinity)
                    : Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Row(
                          children: [
                            Icon(
                              resultGood
                                  ? Icons.check_circle_rounded
                                  : Icons.info_rounded,
                              size: 18,
                              color: resultGood ? leaf : rose,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                result!,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
              if (s.me != null && s.me!.username.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  'Your username is @${s.me!.username}',
                  style: TextStyle(
                    color: theme.hintColor,
                    fontWeight: FontWeight.w600,
                    fontSize: TextSize.small,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () {
                      FocusManager.instance.primaryFocus?.unfocus();
                      showShareSettings(context);
                    },
                    icon: const Icon(Icons.visibility_rounded, size: 18),
                    label: const Text('What friends see'),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () {
                      FocusManager.instance.primaryFocus?.unfocus();
                      _newLink();
                    },
                    child: const Text('New link'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WhiteButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool ghost;
  const _WhiteButton({
    required this.icon,
    required this.label,
    this.onTap,
    this.ghost = false,
  });

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    child: Container(
      height: 46,
      decoration: BoxDecoration(
        color: ghost ? Colors.white.withValues(alpha: 0.18) : Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 18, color: ghost ? Colors.white : brandDeep),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: ghost ? Colors.white : brandDeep,
            ),
          ),
        ],
      ),
    ),
  );
}

// ------------------------------------------------------------------ what friends see
Future<void> showShareSettings(BuildContext context) {
  Haptics.tap();
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _ShareSettingsSheet(),
  );
}

class _ShareSettingsSheet extends StatefulWidget {
  const _ShareSettingsSheet();
  @override
  State<_ShareSettingsSheet> createState() => _ShareSettingsSheetState();
}

class _ShareSettingsSheetState extends State<_ShareSettingsSheet> {
  String? saving;

  static const options = [
    (
      'all',
      Icons.map_rounded,
      'All my saves',
      'Friends see every spot on your map, what you liked and where you\'ve been.',
    ),
    (
      'lists',
      Icons.bookmarks_rounded,
      'Only my lists',
      'Friends see the spots in your lists. Turn off any list in its menu to keep it to yourself.',
    ),
    (
      'none',
      Icons.lock_rounded,
      'Nothing',
      'Stay friends, but your map is hidden. You can still see theirs.',
    ),
  ];

  Future<void> _pick(String mode) async {
    final s = context.read<AppState>();
    setState(() => saving = mode);
    final ok = await guard(context, () async {
      await s.setShareMode(mode);
      return true;
    });
    if (!mounted) return;
    setState(() => saving = null);
    if (ok == true) {
      Haptics.success();
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final theme = Theme.of(context);
    final current = s.me?.shareMode ?? 'all';
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      padding: EdgeInsets.fromLTRB(
        20,
        22,
        20,
        16 + MediaQuery.of(context).padding.bottom,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(32),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('What friends see', style: display(TextSize.heading)),
          const SizedBox(height: 6),
          Text(
            'Only people you\'re friends with. Your notes and screenshots stay private either way.',
            style: TextStyle(
              color: theme.hintColor,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 16),
          for (final (mode, icon, title, body) in options)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Pressable(
                onTap: saving == null ? () => _pick(mode) : null,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(22),
                    color: mode == current
                        ? brand.withValues(alpha: 0.10)
                        : theme.colorScheme.surfaceContainerHighest.withValues(
                            alpha: 0.5,
                          ),
                    border: Border.all(
                      color: mode == current ? brand : Colors.transparent,
                      width: 2,
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surface,
                          borderRadius: BorderRadius.circular(15),
                        ),
                        child: Icon(
                          icon,
                          size: 22,
                          color: mode == current
                              ? (theme.brightness == Brightness.dark
                                    ? brand
                                    : brandDeep)
                              : theme.colorScheme.onSurface.withValues(
                                  alpha: 0.7,
                                ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: TextSize.body,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              body,
                              style: TextStyle(
                                color: theme.hintColor,
                                fontSize: TextSize.small,
                                height: 1.3,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (saving == mode)
                        const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2.2),
                        )
                      else
                        AnimatedScale(
                          scale: mode == current ? 1 : 0,
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutBack,
                          child: const Icon(
                            Icons.check_circle_rounded,
                            color: brand,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ a friend's map
class FriendScreen extends StatefulWidget {
  final int friendId;
  const FriendScreen({super.key, required this.friendId});
  @override
  State<FriendScreen> createState() => _FriendScreenState();
}

class _FriendScreenState extends State<FriendScreen> {
  FriendMap? data;
  String? error;
  int? listId; // null = everything
  int? selectedId;
  final map = MapController();
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await context.read<AppState>().api.friendMap(widget.friendId);
      if (!mounted) return;
      setState(() {
        data = d;
        error = null;
      });
      Haptics.drops(math.min(d.places.length, 6));
      WidgetsBinding.instance.addPostFrameCallback((_) => _fit());
    } on ApiException catch (e) {
      if (mounted)
        setState(
          () => error = e.status == 404
              ? "You're not friends anymore."
              : e.message,
        );
    }
  }

  List<Place> get shown {
    final d = data;
    if (d == null) return [];
    if (listId == null) return d.places;
    final ids = d.lists.firstWhere((l) => l.id == listId).placeIds.toSet();
    return d.places.where((p) => ids.contains(p.id)).toList();
  }

  void _fit() {
    if (!_ready) return;
    final pts = [
      for (final p in shown)
        if (p.lat != null && p.lng != null) LatLng(p.lat!, p.lng!),
    ];
    if (pts.isEmpty) return;
    if (pts.length == 1) {
      map.move(pts.first, 14);
    } else {
      map.fitCamera(
        CameraFit.coordinates(
          coordinates: pts,
          padding: const EdgeInsets.fromLTRB(56, 150, 56, 50),
          maxZoom: 15,
        ),
      );
    }
    // tiles can sit as a grey grid until the camera moves once (same as the home map)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final c = map.camera;
      map.move(c.center, c.zoom + 0.0001);
    });
  }

  Future<void> _copy(Place p) async {
    final s = context.read<AppState>();
    final mine = await guard(context, () => s.api.copyPlace(p.id));
    if (mine == null || !mounted) return;
    Haptics.success();
    await s.refreshPlaces();
    if (mounted) toast(context, '${p.name} is on your map now');
    _load();
  }

  Future<void> _unfriend() async {
    final d = data;
    if (d == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Remove ${d.friend.person.first}?'),
        content: const Text(
          "You'll stop seeing each other's maps. You can add each other again any time.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final s = context.read<AppState>();
    final done = await guard(context, () async {
      await s.api.removeFriend(widget.friendId);
      return true;
    });
    if (done == true && mounted) {
      Haptics.thud();
      await s.refreshFriends();
      if (mounted) Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = data;
    final places = shown;
    final pins = places.where((p) => p.lat != null && p.lng != null).toList();
    return Scaffold(
      body: d == null
          ? Center(
              child: error == null
                  ? const CircularProgressIndicator(strokeWidth: 2.4)
                  : EmptyState(
                      icon: Icons.person_off_rounded,
                      title: error!,
                      body: 'Pull back and try again from your Friends tab.',
                      action: SoftButton(
                        label: 'Back',
                        onTap: () => Navigator.pop(context),
                      ),
                    ),
            )
          : CustomScrollView(
              slivers: [
                SliverAppBar(
                  pinned: true,
                  expandedHeight: 360,
                  backgroundColor: theme.colorScheme.surface,
                  surfaceTintColor: Colors.transparent,
                  leading: Padding(
                    padding: const EdgeInsets.all(6),
                    child: _PanelIcon(
                      icon: Icons.arrow_back_rounded,
                      label: 'Back',
                      onTap: () => Navigator.pop(context),
                    ),
                  ),
                  actions: [
                    Padding(
                      padding: const EdgeInsets.all(6),
                      child: PopupMenuButton<String>(
                        onSelected: (v) => v == 'remove' ? _unfriend() : null,
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'remove',
                            child: Text('Remove ${d.friend.person.first}'),
                          ),
                        ],
                        // the menu button around it is the button screen readers find
                        child: const IgnorePointer(
                          child: ExcludeSemantics(
                            child: _PanelIcon(
                              icon: Icons.more_horiz_rounded,
                              label: 'More',
                              onTap: _noop,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  flexibleSpace: FlexibleSpaceBar(
                    collapseMode: CollapseMode.pin,
                    background: pins.isEmpty
                        ? Container(
                            decoration: BoxDecoration(
                              color: nameColor(
                                '${d.friend.id}${d.friend.name}',
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Avatar(
                              d.friend.person,
                              size: 110,
                              ring: true,
                            ),
                          )
                        : Semantics(
                            container: true,
                            label: "Map of ${d.friend.person.first}'s places",
                            child: FlutterMap(
                              mapController: map,
                              options: MapOptions(
                                backgroundColor: mapLand(context),
                                backgroundGridOptions: null,
                                initialCenter: LatLng(
                                  pins.first.lat!,
                                  pins.first.lng!,
                                ),
                                initialZoom: 11,
                                onMapReady: () {
                                  _ready = true;
                                  _fit();
                                },
                                interactionOptions: const InteractionOptions(
                                  flags:
                                      InteractiveFlag.all &
                                      ~InteractiveFlag.rotate,
                                ),
                                onTap: (_, _) =>
                                    setState(() => selectedId = null),
                              ),
                              children: [
                                spotTiles(context),
                                MarkerLayer(
                                  markers: [
                                    for (final (i, p) in pins.indexed)
                                      Marker(
                                        key: ValueKey('fpin-${p.id}'),
                                        point: LatLng(p.lat!, p.lng!),
                                        width: SpotPin.width,
                                        height: SpotPin.height,
                                        alignment: Alignment.topCenter,
                                        child: Align(
                                          alignment: Alignment.bottomCenter,
                                          child: Semantics(
                                            container: true,
                                            button: true,
                                            label: p.name,
                                            child: GestureDetector(
                                              behavior: HitTestBehavior.opaque,
                                              onTap: () {
                                                Haptics.pop();
                                                setState(
                                                  () => selectedId = p.id,
                                                );
                                                showPlaceSheet(
                                                  context,
                                                  p.id,
                                                ).then((_) {
                                                  if (mounted) _load();
                                                });
                                              },
                                              child: ConstrainedBox(
                                                constraints:
                                                    const BoxConstraints(
                                                      minWidth: 48,
                                                      minHeight: 48,
                                                    ),
                                                child: SpotPin(
                                                  place: p,
                                                  selected: p.id == selectedId,
                                                  index: i,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                Align(
                                  alignment: Alignment.bottomRight,
                                  child: Padding(
                                    padding: const EdgeInsets.all(6),
                                    child: Text(
                                      mapAttribution,
                                      textScaler: MediaQuery.textScalerOf(
                                        context,
                                      ).clamp(maxScaleFactor: 1.3),
                                      style: TextStyle(
                                        fontSize: TextSize.tiny,
                                        color: theme.hintColor,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                  ),
                ),
                SliverToBoxAdapter(child: _FriendHeader(data: d)),
                if (d.lists.isNotEmpty)
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 50,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                        children: [
                          _ListChip(
                            label: 'Everything · ${d.places.length}',
                            selected: listId == null,
                            onTap: () {
                              Haptics.select();
                              setState(() => listId = null);
                              _fit();
                            },
                          ),
                          for (final l in d.lists)
                            _ListChip(
                              label:
                                  '${l.emoji.isEmpty ? '🗺️' : l.emoji} ${l.title} · ${l.placeIds.length}',
                              selected: listId == l.id,
                              onTap: () {
                                Haptics.select();
                                setState(() => listId = l.id);
                                WidgetsBinding.instance.addPostFrameCallback(
                                  (_) => _fit(),
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
                if (places.isEmpty)
                  SliverToBoxAdapter(
                    child: EmptyState(
                      icon: d.friend.shares == 'none'
                          ? Icons.lock_rounded
                          : Icons.eco_rounded,
                      title: d.friend.shares == 'none'
                          ? '${d.friend.person.first} keeps their map private'
                          : 'Nothing here yet',
                      body: d.friend.shares == 'none'
                          ? "You're still friends. If they start sharing, their spots show up here."
                          : 'When ${d.friend.person.first} saves a spot, it shows up here.',
                    ),
                  )
                else
                  SliverList.builder(
                    itemCount: places.length,
                    itemBuilder: (_, i) {
                      final p = places[i];
                      return FadeSlideIn(
                        index: math.min(i, 12),
                        child: PlaceTile(
                          place: p,
                          divider: i > 0,
                          onTap: () {
                            Haptics.tap();
                            showPlaceSheet(context, p.id).then((_) {
                              if (mounted) _load();
                            });
                          },
                          trailing: p.alsoMine
                              ? Pill(
                                  'You too',
                                  color: leaf,
                                  textColor: theme.brightness == Brightness.dark
                                      ? leaf
                                      : leafDeep,
                                  icon: Icons.check_rounded,
                                )
                              : IconButton(
                                  tooltip: 'Save to my map',
                                  onPressed: () => _copy(p),
                                  icon: const Icon(
                                    Icons.bookmark_add_rounded,
                                    color: brandDeep,
                                  ),
                                ),
                        ),
                      );
                    },
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 40)),
              ],
            ),
    );
  }
}

class _FriendHeader extends StatelessWidget {
  final FriendMap data;
  const _FriendHeader({required this.data});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final f = data.friend;
    final both = data.places.where((p) => p.alsoMine).length;
    final cities = {
      for (final p in data.places)
        if (p.city.isNotEmpty) p.city,
    }.length;
    final been = data.places.where((p) => p.visited).length;
    Widget stat(int n, String label) => Expanded(
      child: Column(
        children: [
          CountUp(
            value: n,
            text: (v) => '$v',
            style: display(TextSize.heading, weight: FontWeight.w800),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(
              color: theme.hintColor,
              fontSize: TextSize.small,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Ticket(
        top: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('A FRIEND\'S MAP', style: tagStyle(context)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Avatar(f.person, size: 56),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          "${f.person.first}'s map",
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: display(TextSize.heading),
                        ),
                        if (f.username.isNotEmpty)
                          Text(
                            '@${f.username}',
                            style: TextStyle(
                              color: theme.hintColor,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        bottom: Padding(
          padding: const EdgeInsets.fromLTRB(6, 14, 6, 16),
          child: Row(
            children: [
              stat(
                data.places.length,
                data.places.length == 1 ? 'spot' : 'spots',
              ),
              stat(cities, cities == 1 ? 'city' : 'cities'),
              stat(been, 'been to'),
              stat(both, 'you share'),
            ],
          ),
        ),
      ),
    );
  }
}

class _ListChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _ListChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Pressable(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? brandDeep
                : theme.colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.8,
                  ),
            borderRadius: BorderRadius.circular(19),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: TextSize.small,
              color: selected ? Colors.white : null,
            ),
          ),
        ),
      ),
    );
  }
}

class _PanelIcon extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _PanelIcon({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Pressable(
    label: label,
    onTap: onTap,
    child: Panel(
      radius: BorderRadius.circular(22),
      padding: const EdgeInsets.all(8),
      child: Icon(icon, size: 22),
    ),
  );
}

/// The code inside an add-me link: https://…/f/<code> or spotlist://friend/<code>.
String? friendCodeFrom(String text) {
  final m = RegExp(
    r'(?:/f/|spotlist://friend/)([A-Za-z0-9]{4,20})',
  ).firstMatch(text);
  return m?.group(1);
}

void _noop() {}
