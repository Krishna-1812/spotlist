import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../api.dart';
import '../haptics.dart';
import '../map_pins.dart';
import '../map_tiles.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'place_sheet.dart';
import 'safety.dart';

// ------------------------------------------------------------------ avatar
/// A round flat badge with someone's initial. Same colours as their add-me card.
class Avatar extends StatelessWidget {
  final PersonRef person;
  final double size;
  final bool ring;
  const Avatar(this.person, {super.key, this.size = 44, this.ring = false});

  @override
  Widget build(BuildContext context) {
    final g = personColor(person.id, person.displayName);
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
          textScaler: TextScaler.noScaling,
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
    showDragHandle: false,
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
            style: display(26),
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

// ------------------------------------------------------------------ the Friends tab on home
List<Widget> friendsTab(BuildContext context, AppState s) {
  final info = s.friendsInfo;
  if (!s.friendsLoaded && (s.offline || s.friendsError != null)) {
    return [
      SliverToBoxAdapter(
        child: EmptyState(
          emoji: '📡',
          title: "Couldn't load your friends",
          body: s.friendsError ?? 'Check your connection, then try again.',
          action: SoftHug(
            child: SoftButton(
              label: 'Try again',
              icon: Icons.refresh_rounded,
              onTap: () => s.refreshFriends().catchError((_) {}),
            ),
          ),
        ),
      ),
    ];
  }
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
                  style: display(25),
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
                          fontSize: 12.5,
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
    Widget bubble(String emoji, Color g, double size) => Container(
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
      child: Text(emoji, style: TextStyle(fontSize: size * 0.42)),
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
            child: Floaty(lift: 4, child: bubble('🍜', nameColor('a1'), 64)),
          ),
          Positioned(
            right: 8,
            top: 18,
            child: Floaty(lift: 5, child: bubble('🏝️', nameColor('c3'), 64)),
          ),
          Floaty(lift: 6, child: bubble('☕', brand, 86)),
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
    // on a yes the card stays busy until the refreshed list replaces it
    if (ok != true) setState(() => busy = false);
    if (ok == true) {
      yes ? Haptics.celebrate() : Haptics.tap();
      s.refreshFriends().catchError((_) {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.friend;
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: brand.withValues(alpha: 0.25)),
      ),
      child: Column(
        children: [
          Row(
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
                      style: display(17),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'wants to swap maps',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: theme.hintColor,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'More about ${f.person.first}',
                enabled: !busy,
                icon: Icon(Icons.more_horiz_rounded, color: theme.hintColor),
                onSelected: (v) async {
                  final s = context.read<AppState>();
                  final gone = v == 'block'
                      ? await blockPerson(context, f.person)
                      : await showReport(
                          context,
                          Reported.person,
                          f.id,
                          what: f.name,
                          person: f.person,
                        );
                  if (gone) s.refreshFriends().catchError((_) {});
                },
                itemBuilder: (_) => personMenu(context, f.person),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: SoftButton(
                  label: 'Not now',
                  height: 46,
                  onTap: busy ? null : () => _answer(false),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: MainButton(
                  label: 'Accept',
                  height: 46,
                  busy: busy,
                  onTap: () => _answer(true),
                ),
              ),
            ],
          ),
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
        title: WholeWords(
          child: Text(
            friend.name,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        subtitle: Text(
          friend.at == null
              ? 'Request sent'
              : 'Request sent ${ago(friend.at!)}',
          style: TextStyle(color: theme.hintColor, fontSize: 12.5),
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
              s.refreshFriends().catchError((_) {});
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
    Widget cell({
      required Widget top,
      required String label,
      String? sub,
      required VoidCallback onTap,
    }) => Pressable(
      onTap: onTap,
      child: SizedBox(
        width: math.min(wordsRoom(context, 76), 132),
        child: Column(
          children: [
            top,
            const SizedBox(height: 7),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
            ),
            if (sub != null)
              Text(
                sub,
                maxLines: 1,
                style: TextStyle(
                  color: theme.hintColor,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
      ),
    );
    return SizedBox(
      height: 84 + wordsRoom(context, 38),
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
              child: Icon(
                Icons.person_add_alt_1_rounded,
                color: theme.colorScheme.primary,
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
  /// Saved from this card just now: ticked before the feed loads again and says so itself.
  final _saved = <int>{}, _saving = <int>{};

  bool _yours(Place p) => p.alsoMine || _saved.contains(p.id);

  Future<void> _save(Place p) async {
    if (_yours(p) || _saving.contains(p.id)) return;
    setState(() => _saving.add(p.id));
    final s = context.read<AppState>();
    final mine = await guard(context, () => s.api.copyPlace(p.id));
    if (!mounted) return;
    setState(() {
      _saving.remove(p.id);
      if (mine != null) _saved.add(p.id);
    });
    if (mine == null) return;
    Haptics.success();
    toast(context, '${p.name} is on your map now', kind: ToastKind.good);
    s.refreshPlaces().catchError((_) {});
    s.refreshFriends().catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final g = widget.g;
    final theme = Theme.of(context);
    // of the whole group, not only the places shown: the server counts the rest
    final yours =
        g.yoursToo +
        g.places.where((p) => !p.alsoMine && _saved.contains(p.id)).length;
    final what = g.visited
        ? (g.count == 1
              ? 'went to ${g.places.first.name}'
              : 'went to ${g.count} spots')
        : (g.count == 1
              ? 'saved ${g.places.first.name}'
              : 'saved ${g.count} spots');
    final where = g.city.isNotEmpty ? ' in ${g.city}' : '';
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
                        WholeWords(
                          child: Text.rich(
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
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                              height: 1.3,
                            ),
                          ),
                        ),
                        // slides open when the first one is saved, so the stamps below don't jump
                        AnimatedSize(
                          duration: Duration(
                            milliseconds: calm(context) ? 0 : 240,
                          ),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topLeft,
                          child: yours == 0
                              ? const SizedBox(width: double.infinity)
                              : Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(
                                    g.count == 1
                                        ? 'You saved this too'
                                        : yours >= g.count
                                        ? 'You have every one of them'
                                        : 'You have $yours of these',
                                    style: TextStyle(
                                      color: goodInk(context),
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    ago(g.at),
                    style: TextStyle(
                      color: theme.hintColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(
            height: 92 + wordsRoom(context, 34),
            child: ListView(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.hardEdge,
              padding: const EdgeInsets.fromLTRB(14, 2, 6, 12),
              children: [
                for (final p in g.places)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    // the save button sits on the stamp's corner, a target of its own over the stamp's
                    child: Stack(
                      children: [
                        Pressable(
                          label: p.name,
                          onTap: () => showPlaceSheet(context, p.id),
                          child: SizedBox(
                            width: 84,
                            child: Column(
                              children: [
                                PlaceStamp(
                                  p,
                                  size: 74,
                                  tilt: stampTilt(p.id, max: 3),
                                  elevation: 1.5,
                                ),
                                const SizedBox(height: 6),
                                WholeWords(
                                  child: Text(
                                    p.name,
                                    maxLines: 2,
                                    textAlign: TextAlign.center,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12.5,
                                      height: 1.25,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Positioned(
                          right: 0,
                          top: 35,
                          child: _SaveDot(
                            name: p.name,
                            yours: _yours(p),
                            saving: _saving.contains(p.id),
                            onSave: () => _save(p),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (g.count > g.places.length)
                  Pressable(
                    onTap: () => openFriend(context, g.friend.id),
                    child: SizedBox(
                      width: 72,
                      child: Center(
                        child: Text(
                          '+${g.count - g.places.length} more',
                          style: TextStyle(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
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

/// The round button on the corner of a friend's stamp that puts the place on your own map in one tap. Once it's
/// yours it turns into a green tick.
class _SaveDot extends StatelessWidget {
  final String name;
  final bool yours, saving;
  final VoidCallback onSave;
  const _SaveDot({
    required this.name,
    required this.yours,
    required this.saving,
    required this.onSave,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dot = AnimatedSwitcher(
      duration: Duration(milliseconds: calm(context) ? 0 : 320),
      switchInCurve: Curves.easeOutBack,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, a) => ScaleTransition(scale: a, child: child),
      child: Container(
        key: ValueKey(yours ? 'yours' : (saving ? 'saving' : 'save')),
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: yours ? leaf : theme.colorScheme.surface,
          shape: BoxShape.circle,
          border: Border.all(
            color: yours
                ? theme.colorScheme.surface
                : theme.colorScheme.outlineVariant,
            width: yours ? 2 : 1.4,
          ),
        ),
        child: saving
            ? SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: theme.colorScheme.primary,
                ),
              )
            : Icon(
                yours ? Icons.check_rounded : Icons.bookmark_add_rounded,
                size: yours ? 17 : 16,
                color: yours ? Colors.white : theme.colorScheme.primary,
              ),
      ),
    );
    // 44 points to touch, with the dot in the corner nearest the stamp's edge
    final box = SizedBox(
      width: 44,
      height: 44,
      child: Align(
        alignment: Alignment.bottomRight,
        child: Padding(padding: const EdgeInsets.all(1), child: dot),
      ),
    );
    if (yours) {
      // nothing left to tap: a tap here opens the place, as on the rest of the stamp
      return Semantics(
        label: '$name is on your map',
        child: IgnorePointer(child: box),
      );
    }
    return Pressable(
      label: saving ? 'Saving $name' : 'Save $name to my map',
      onTap: saving ? null : onSave,
      scale: 0.88,
      child: box,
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
    showDragHandle: false,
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
    } catch (e) {
      Haptics.error();
      result = friendlyError(e);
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
      s.refreshFriends().catchError((_) {});
      if (mounted) {
        toast(
          context,
          'New link ready. The old one no longer works.',
          kind: ToastKind.good,
        );
      }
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
              Text('Add friends', style: display(28)),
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
                  color: personColor(s.me?.id, s.me?.displayName ?? ''),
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
                                style: display(19, color: Colors.white),
                              ),
                              Text(
                                link.isEmpty
                                    ? 'Getting your link…'
                                    : 'Your add-me link · /f/${link.split('/').last}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.85),
                                  fontSize: 12.5,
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
                                    toast(
                                      context,
                                      'Link copied',
                                      kind: ToastKind.good,
                                    );
                                  },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              Text('Or add by username', style: display(18)),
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
                    fontSize: 13,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                children: [
                  TextButton.icon(
                    onPressed: () {
                      FocusManager.instance.primaryFocus?.unfocus();
                      showShareSettings(context);
                    },
                    icon: const Icon(Icons.visibility_rounded, size: 18),
                    label: const Text('What friends see'),
                  ),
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
    label: label,
    child: Container(
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: ghost ? Colors.white.withValues(alpha: 0.18) : Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 18, color: ghost ? Colors.white : brandDeep),
          const SizedBox(width: 8),
          Flexible(
            child: WholeWords(
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: ghost ? Colors.white : brandDeep,
                ),
              ),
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
    showDragHandle: false,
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
      '🗺️',
      'All my saves',
      'Friends see every spot on your map, what you liked and where you\'ve been.',
    ),
    (
      'lists',
      '📚',
      'Only my lists',
      'Friends see the spots in your lists. Turn off any list in its menu to keep it to yourself.',
    ),
    (
      'none',
      '🔒',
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
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('What friends see', style: display(26)),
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
            for (final (mode, emoji, title, body) in options)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Pressable(
                  selected: mode == current,
                  onTap: saving == null ? () => _pick(mode) : null,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(22),
                      color: mode == current
                          ? brand.withValues(alpha: 0.10)
                          : theme.colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.5),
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
                          child: Text(
                            emoji,
                            style: const TextStyle(fontSize: 22),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              WholeWords(
                                child: Text(
                                  title,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 15.5,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                body,
                                style: TextStyle(
                                  color: theme.hintColor,
                                  fontSize: 13,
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

class _FriendScreenState extends State<FriendScreen>
    with TickerProviderStateMixin {
  FriendMap? data;
  String? error;
  int? listId; // null = everything
  int? selectedId;
  final map = MapController();
  late final MapFlight _flight = MapFlight(map, this);
  bool _ready = false;

  @override
  void dispose() {
    _flight.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final first = data == null;
    try {
      final d = await context.read<AppState>().api.friendMap(widget.friendId);
      if (!mounted) return;
      setState(() {
        data = d;
        error = null;
        if (!d.lists.any((l) => l.id == listId)) listId = null;
      });
      if (first) {
        Haptics.drops(math.min(d.places.length, 6));
        afterFrame(() => _fit(jump: true));
      }
    } catch (e) {
      if (!mounted) return;
      final gone = e is ApiException && e.status == 404;
      if (first || gone) {
        setState(() {
          data = null;
          error = gone ? "You're not friends any more." : friendlyError(e);
        });
      } else {
        toast(context, friendlyError(e), kind: ToastKind.bad);
      }
    }
  }

  List<Place> get shown {
    final d = data;
    if (d == null) return [];
    if (listId == null) return d.places;
    final ids = d.lists.firstWhere((l) => l.id == listId).placeIds.toSet();
    return d.places.where((p) => ids.contains(p.id)).toList();
  }

  void _fit({bool jump = false, List<Place>? to}) {
    if (!_ready || !mounted) return;
    final pts = [
      for (final p in to ?? shown)
        if (p.hasLocation) LatLng(p.lat!, p.lng!),
    ];
    if (pts.isEmpty) return;
    final still = jump || calm(context);
    final box = LatLngBounds.fromPoints(pts);
    if (box.north == box.south && box.east == box.west) {
      _flight.to(pts.first, to == null ? 14 : 17, jump: still);
      return;
    }
    final cam = CameraFit.coordinates(
      coordinates: pts,
      padding: const EdgeInsets.fromLTRB(56, 140, 56, 40),
      maxZoom: 16,
    ).fit(map.camera);
    _flight.to(cam.center, cam.zoom, jump: still);
  }

  void _open(Place p) {
    setState(() => selectedId = p.id);
    showPlaceSheet(context, p.id).then((_) {
      if (!mounted) return;
      setState(() => selectedId = null);
      _load();
    });
  }

  Future<void> _copy(Place p) async {
    final s = context.read<AppState>();
    final mine = await guard(context, () => s.api.copyPlace(p.id));
    if (mine == null || !mounted) return;
    Haptics.success();
    s.refreshPlaces().catchError((_) {});
    s.refreshFriends().catchError((_) {}); // the feed ticks it too
    toast(context, '${p.name} is on your map now', kind: ToastKind.good);
    _load();
  }

  Future<void> _menu(String v) async {
    final who = data?.friend.person;
    if (who == null) return;
    if (v == 'remove') return _unfriend();
    final blocked = v == 'block'
        ? await blockPerson(context, who)
        : await showReport(
            context,
            Reported.person,
            who.id,
            what: who.displayName,
            person: who,
          );
    if (blocked && mounted) Navigator.pop(context);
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
      s.refreshFriends().catchError((_) {});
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
                      emoji: '🫥',
                      title: error!,
                      body: 'You can go back, or give it another try.',
                      action: Column(
                        children: [
                          SoftHug(
                            child: SoftButton(
                              label: 'Try again',
                              icon: Icons.refresh_rounded,
                              onTap: () {
                                setState(() => error = null);
                                _load();
                              },
                            ),
                          ),
                          const SizedBox(height: 4),
                          TextButton(
                            style: TextButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            onPressed: () => Navigator.pop(context),
                            child: const Text('Back'),
                          ),
                        ],
                      ),
                    ),
            )
          : CustomScrollView(
              slivers: [
                SliverAppBar(
                  pinned: true,
                  expandedHeight: 360,
                  // the buttons' shadows would otherwise stop in a hard line
                  clipBehavior: Clip.none,
                  backgroundColor: theme.scaffoldBackgroundColor,
                  surfaceTintColor: Colors.transparent,
                  title: CollapsedTitle("${d.friend.person.first}'s map"),
                  leading: Padding(
                    padding: const EdgeInsets.all(6),
                    child: _RoundIcon(
                      icon: Icons.arrow_back_rounded,
                      label: 'Back',
                      onTap: () => Navigator.pop(context),
                    ),
                  ),
                  actions: [
                    Padding(
                      padding: const EdgeInsets.all(6),
                      child: PopupMenuButton<String>(
                        onSelected: _menu,
                        itemBuilder: (_) => [
                          menuItem(
                            context,
                            'remove',
                            Icons.person_remove_rounded,
                            'Remove ${d.friend.person.first}',
                          ),
                          ...personMenu(context, d.friend.person),
                        ],
                        child: const IgnorePointer(
                          child: _RoundIcon(
                            icon: Icons.more_horiz_rounded,
                            label: 'More',
                            onTap: _noop,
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
                        : FlutterMap(
                            mapController: map,
                            options: MapOptions(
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
                              SpotMarkers(
                                places: pins,
                                selectedId: selectedId,
                                onPlace: (p) {
                                  Haptics.pop();
                                  _open(p);
                                },
                                onPile: (ps) {
                                  Haptics.pop();
                                  _fit(to: ps);
                                },
                              ),
                              const MapCredits(),
                            ],
                          ),
                  ),
                ),
                SliverToBoxAdapter(child: _FriendHeader(data: d)),
                if (d.lists.isNotEmpty)
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 38 + wordsRoom(context, 18),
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
                                afterFrame(() => _fit());
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
                if (places.isEmpty)
                  SliverToBoxAdapter(
                    child: EmptyState(
                      emoji: d.friend.shares == 'none' ? '🔒' : '🌱',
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
                          onTap: () => _open(p),
                          trailing: p.alsoMine
                              ? const Pill(
                                  'You too',
                                  color: leaf,
                                  icon: Icons.check_rounded,
                                )
                              : IconButton(
                                  tooltip: 'Save to my map',
                                  onPressed: () => _copy(p),
                                  icon: Icon(
                                    Icons.bookmark_add_rounded,
                                    color: theme.colorScheme.primary,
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
            style: display(24, weight: FontWeight.w800),
          ),
          const SizedBox(height: 2),
          WholeWords(
            child: Text(
              label,
              style: TextStyle(
                color: theme.hintColor,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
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
                          style: display(26),
                        ),
                        if (f.username.isNotEmpty)
                          WholeWords(
                            child: Text(
                              '@${f.username}',
                              style: TextStyle(
                                color: theme.hintColor,
                                fontWeight: FontWeight.w600,
                              ),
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
        selected: selected,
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
          child: WholeWords(
            child: Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13.5,
                color: selected ? Colors.white : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RoundIcon extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final String label;
  const _RoundIcon({
    required this.icon,
    required this.onTap,
    required this.label,
  });

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    label: label,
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
