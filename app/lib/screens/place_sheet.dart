import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'collections.dart';
import 'friends.dart';
import 'rate.dart';

Future<void> showPlaceSheet(BuildContext context, int placeId) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        minChildSize: 0.35,
        maxChildSize: 0.95,
        builder: (ctx, scroll) => PlaceDetail(placeId: placeId, scroll: scroll),
      ),
    );

class PlaceDetail extends StatefulWidget {
  final int placeId;
  final ScrollController scroll;
  const PlaceDetail({super.key, required this.placeId, required this.scroll});

  @override
  State<PlaceDetail> createState() => _PlaceDetailState();
}

class _PlaceDetailState extends State<PlaceDetail> {
  Place? place;
  String? error;
  bool _stampNow = false; // just ticked "been": the ink mark lands with a thump

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await context.read<AppState>().api.place(widget.placeId);
      if (mounted) setState(() => place = p);
    } catch (e) {
      if (mounted) setState(() => error = friendlyError(e));
    }
  }

  Future<void> _editNote() async {
    final p = place!;
    final ctl = TextEditingController(text: p.note);
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Your note'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          maxLines: 5,
          decoration: const InputDecoration(
            hintText: 'Add a note about this place',
          ),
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
    if (saved == null || !mounted) return;
    final u = await guard(
      context,
      () => context.read<AppState>().saveNote(p, saved.trim()),
    );
    if (u != null) {
      Haptics.success();
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (error != null) return Center(child: Text(error!));
    final p = place;
    if (p == null)
      return const Center(child: CircularProgressIndicator(color: brand));
    final state = context.read<AppState>();
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    final tc = typeColor(p.type);

    // Optimistic: the button flips (with its feel and burst) the moment it's tapped; the server catches up, and a
    // failure puts it back.
    Future<void> toggle({required bool like}) async {
      final before = place!;
      final now = _merge(
        before,
        liked: like ? !before.liked : null,
        visited: like ? null : !before.visited,
      );
      setState(() {
        place = now;
        if (!like) _stampNow = now.visited;
      });
      if (like) {
        now.liked ? Haptics.heartbeat() : Haptics.select();
      } else {
        now.visited ? Haptics.success() : Haptics.select();
      }
      final u = await guard(
        context,
        () => like ? state.toggleLiked(before) : state.toggleVisited(before),
      );
      if (mounted) setState(() => place = u != null ? _merge(u) : before);
      // just went: ask how it was while it's fresh (skippable)
      if (!like && u != null && u.visited && mounted) {
        final rated = await showRateSheet(context, u);
        if (rated != null && mounted) setState(() => place = _merge(rated));
      }
    }

    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(0, 0, 0, 40),
      children: [
        if (p.hasLocation)
          FadeSlideIn(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Pressable(
                scale: 0.98,
                onTap: () => openUrl(context, mapsLinkFor(p)),
                child: MiniMap(
                  places: [p],
                  height: 150,
                  radius: BorderRadius.circular(24),
                  zoom: 15.5,
                ),
              ),
            ),
          ),
        FadeSlideIn(
          index: 1,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Ticket(
                  top: Padding(
                    padding: EdgeInsets.fromLTRB(
                      18,
                      20,
                      p.visited ? 84 : 18,
                      18,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Stamp.type(
                          context,
                          type: p.type,
                          emoji: p.emoji,
                          size: 66,
                          tilt: stampTilt(p.id, max: 5),
                          elevation: 1.5,
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                p.typeLabel.toUpperCase(),
                                style: tagStyle(context, color: tc),
                              ),
                              const SizedBox(height: 5),
                              Text(
                                p.name,
                                style: display(26, weight: FontWeight.w800),
                              ),
                              if (p.rating != null ||
                                  p.priceHint.isNotEmpty) ...[
                                const SizedBox(height: 9),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    if (p.rating != null)
                                      Pill(
                                        '${p.rating!.toStringAsFixed(1)}${p.ratingCount != null ? ' · ${_compact(p.ratingCount!)}' : ''}',
                                        icon: Icons.star_rounded,
                                        color: const Color(0xFFC9964F),
                                      ),
                                    if (p.priceHint.isNotEmpty)
                                      Pill(p.priceHint, color: leaf),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  bottom: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (p.where.isNotEmpty)
                          Row(
                            children: [
                              Icon(Icons.place_rounded, size: 14, color: hint),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  p.where.toUpperCase(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tagStyle(context),
                                ),
                              ),
                            ],
                          ),
                        if (p.mine) ...[
                          const SizedBox(height: 16),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              RoundAction(
                                icon: p.liked
                                    ? Icons.favorite_rounded
                                    : Icons.favorite_border_rounded,
                                label: p.liked ? 'Liked' : 'Like',
                                active: p.liked,
                                activeColor: rose,
                                idleColor: theme.colorScheme.surface,
                                feel: null,
                                onTap: () => toggle(like: true),
                              ),
                              RoundAction(
                                icon: p.visited
                                    ? Icons.check_circle_rounded
                                    : Icons.check_circle_outline_rounded,
                                label: p.visited ? 'Been here' : 'Been?',
                                active: p.visited,
                                activeColor: leaf,
                                idleColor: theme.colorScheme.surface,
                                feel: null,
                                onTap: () => toggle(like: false),
                              ),
                              RoundAction(
                                icon: Icons.playlist_add_rounded,
                                label: 'Add to list',
                                idleColor: theme.colorScheme.surface,
                                onTap: () async {
                                  await showAddToListSheet(context, [p.id]);
                                  _load();
                                },
                              ),
                              RoundAction(
                                icon: Icons.directions_rounded,
                                label: 'Directions',
                                active: true,
                                activeColor: const Color(0xFF5A8DB8),
                                onTap: () => openUrl(context, mapsLinkFor(p)),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (p.visited)
                  Positioned(
                    right: 12,
                    top: 18,
                    child: RubberStamp(
                      key: ValueKey('been-${p.verdict}'),
                      text: p.verdict == 'loved' ? 'LOVED IT' : 'BEEN HERE',
                      sub: _stampDate(p.visitedAt),
                      color: p.verdict == 'loved' ? rose : leaf,
                      animate: _stampNow,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),
        if (!p.mine && p.owner != null)
          FadeSlideIn(
            index: 2,
            child: _FriendsSave(place: p, onSaved: _load),
          ),
        if (p.friends.any((f) => f.placeId != p.id))
          FadeSlideIn(
            index: 3,
            child: _FriendsWhoSaved(
              friends: [
                for (final f in p.friends)
                  if (f.placeId != p.id) f,
              ],
            ),
          ),
        if (p.mine && p.visited) ...[
          const SizedBox(height: 18),
          FadeSlideIn(
            index: 3,
            child: PlaceScoreCard(
              place: p,
              onRated: (u) => setState(() => place = _merge(u)),
            ),
          ),
        ],
        if (p.summary.isNotEmpty)
          _Card(
            title: 'Why it was saved',
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 3.5,
                  height: 44,
                  margin: const EdgeInsets.only(right: 12, top: 2),
                  decoration: BoxDecoration(
                    color: brand,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Expanded(
                  child: Text(
                    p.summary,
                    style: const TextStyle(fontSize: 15.5, height: 1.5),
                  ),
                ),
              ],
            ),
          ),
        if (p.recommended.isNotEmpty)
          _Card(
            title: 'What to try',
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final r in p.recommended)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: tc.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      r,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        if (p.mine)
          _Card(
            title: 'Your note',
            onTap: _editNote,
            trailing: Icon(Icons.edit_rounded, size: 18, color: hint),
            child: Text(
              p.note.isEmpty
                  ? 'Add a note: who told you about it, what to order, when to go…'
                  : p.note,
              style: TextStyle(
                color: p.note.isEmpty ? hint : null,
                fontSize: 15,
                height: 1.45,
                fontStyle: p.note.isEmpty ? FontStyle.italic : null,
              ),
            ),
          ),
        if (p.openingHours.isNotEmpty)
          _Card(
            title: 'Opening hours',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final h in p.openingHours)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2.5),
                    child: Text(
                      h,
                      style: TextStyle(
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.8,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        if (p.address.isNotEmpty || p.website.isNotEmpty || p.phone.isNotEmpty)
          _Card(
            title: 'Details',
            padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
            child: Column(
              children: [
                if (p.address.isNotEmpty)
                  _DetailRow(
                    icon: Icons.place_rounded,
                    text: p.address,
                    color: brand,
                    onTap: () => openUrl(context, mapsLinkFor(p)),
                  ),
                if (p.website.isNotEmpty)
                  _DetailRow(
                    icon: Icons.language_rounded,
                    text: p.website.replaceFirst(
                      RegExp(r'^https?://(www\.)?'),
                      '',
                    ),
                    color: const Color(0xFF5A8DB8),
                    onTap: () => openUrl(context, p.website),
                  ),
                if (p.phone.isNotEmpty)
                  _DetailRow(
                    icon: Icons.call_rounded,
                    text: p.phone,
                    color: leaf,
                    onTap: () => openUrl(context, 'tel:${p.phone}'),
                  ),
              ],
            ),
          ),
        if (p.collections.isNotEmpty)
          _Card(
            title: 'In your lists',
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in p.collections)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: nameColor('${c.id}${c.title}'),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      '${c.emoji} ${c.title}'.trim(),
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        if (p.sources.isNotEmpty) ...[
          const SectionLabel('Saved from'),
          for (final src in p.sources) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Pressable(
                scale: 0.98,
                onTap: () => openUrl(context, src.url),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.7,
                    ),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox(
                          width: 48,
                          height: 60,
                          child: src.thumbnailUrl.isEmpty
                              ? Container(
                                  decoration: const BoxDecoration(color: brand),
                                  child: const Icon(
                                    Icons.link_rounded,
                                    color: Colors.white,
                                  ),
                                )
                              : Image.network(
                                  src.thumbnailUrl,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) => Container(
                                    decoration: const BoxDecoration(
                                      color: brand,
                                    ),
                                    child: const Icon(
                                      Icons.play_arrow_rounded,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              src.title.isNotEmpty ? src.title : src.url,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                              ),
                            ),
                            if (src.author.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Text(
                                  '@${src.author}',
                                  style: TextStyle(
                                    color: hint,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Icon(Icons.open_in_new_rounded, size: 18, color: hint),
                    ],
                  ),
                ),
              ),
            ),
            if (src.evidence.isDugUp)
              EvidenceCard(
                evidence: src.evidence,
                margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              ),
          ],
        ],
        if (p.mine)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: Center(
              child: TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: brandDeep),
                icon: const Icon(Icons.delete_outline_rounded),
                label: const Text('Remove from my saves'),
                onPressed: () {
                  Haptics.thud();
                  state.removePlaceWithUndo(p, ScaffoldMessenger.of(context));
                  Navigator.pop(context);
                },
              ),
            ),
          ),
      ],
    );
  }

  static String _compact(int n) =>
      n >= 1000 ? '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}k' : '$n';

  // PATCH returns the bare place; keep the detail-only fields we already have.
  static const _mon = [
    'JAN',
    'FEB',
    'MAR',
    'APR',
    'MAY',
    'JUN',
    'JUL',
    'AUG',
    'SEP',
    'OCT',
    'NOV',
    'DEC',
  ];
  String _stampDate(double? at) {
    final d = at == null
        ? DateTime.now()
        : DateTime.fromMillisecondsSinceEpoch((at * 1000).round());
    return '${d.day} ${_mon[d.month - 1]} ${d.year}';
  }

  Place _merge(Place u, {bool? liked, bool? visited}) {
    final p = place!;
    return Place(
      id: u.id,
      name: u.name,
      type: u.type,
      address: u.address,
      city: u.city,
      country: u.country,
      countryCode: u.countryCode,
      lat: u.lat,
      lng: u.lng,
      rating: u.rating,
      ratingCount: u.ratingCount,
      website: u.website,
      phone: u.phone,
      mapsUrl: u.mapsUrl,
      summary: u.summary,
      note: u.note,
      openingHours: u.openingHours,
      recommended: u.recommended,
      priceHint: u.priceHint,
      liked: liked ?? u.liked,
      visited: visited ?? u.visited,
      verdict: visited == false ? '' : u.verdict,
      rank: visited == false ? null : u.rank,
      visitedAt: u.visitedAt,
      sources: p.sources,
      collections: p.collections,
      mine: p.mine,
      friends: p.friends,
      owner: p.owner,
      myCopy: p.myCopy,
    );
  }
}

/// A titled section of the place sheet.
class _Card extends StatelessWidget {
  final String title;
  final Widget child;
  final Widget? trailing;
  final VoidCallback? onTap;
  final EdgeInsets padding;
  const _Card({
    required this.title,
    required this.child,
    this.trailing,
    this.onTap,
    this.padding = const EdgeInsets.fromLTRB(16, 14, 16, 16),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final body = Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.55,
        ),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(
              left: padding.left < 16 ? 16 - padding.left : 0,
              bottom: 10,
            ),
            child: Row(
              children: [
                Expanded(child: Text(title, style: display(17))),
                if (trailing != null) trailing!,
              ],
            ),
          ),
          child,
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: onTap == null
          ? body
          : Pressable(scale: 0.98, onTap: onTap, child: body),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;
  final VoidCallback onTap;
  const _DetailRow({
    required this.icon,
    required this.text,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(14),
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.14),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Icon(
            Icons.chevron_right_rounded,
            color: Theme.of(context).hintColor.withValues(alpha: 0.6),
          ),
        ],
      ),
    ),
  );
}

/// On a friend's place: whose it is, and a button to save it to my own map.
class _FriendsSave extends StatefulWidget {
  final Place place;
  final VoidCallback onSaved;
  const _FriendsSave({required this.place, required this.onSaved});
  @override
  State<_FriendsSave> createState() => _FriendsSaveState();
}

class _FriendsSaveState extends State<_FriendsSave> {
  bool busy = false;

  Future<void> _save() async {
    final s = context.read<AppState>();
    setState(() => busy = true);
    final mine = await guard(context, () => s.api.copyPlace(widget.place.id));
    if (!mounted) return;
    setState(() => busy = false);
    if (mine == null) return;
    Haptics.celebrate();
    s.refreshPlaces().catchError((_) {});
    toast(context, '${widget.place.name} is on your map now');
    widget.onSaved();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.place;
    final o = p.owner!;
    final theme = Theme.of(context);
    final mine = p.myCopy;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        color: brand.withValues(alpha: 0.10),
      ),
      child: Column(
        children: [
          Pressable(
            onTap: () => openFriend(context, o.id),
            child: Row(
              children: [
                Avatar(o, size: 42),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text("From ${o.first}'s map", style: display(17)),
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (p.visited) "they've been",
                          if (p.liked) 'they loved it',
                          if (!p.visited && !p.liked) 'on their wish list',
                        ].join(' · '),
                        style: TextStyle(
                          color: theme.hintColor,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                if (p.liked)
                  const Icon(Icons.favorite_rounded, color: rose, size: 20),
                if (p.visited) ...[
                  const SizedBox(width: 6),
                  const Icon(Icons.check_circle_rounded, color: leaf, size: 20),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (mine != null)
            SoftButton(
              label: 'On your map too',
              icon: Icons.check_rounded,
              height: 48,
              onTap: () {
                Navigator.pop(context);
                showPlaceSheet(context, mine);
              },
            )
          else
            MainButton(
              label: 'Save to my map',
              icon: Icons.bookmark_add_rounded,
              height: 50,
              busy: busy,
              onTap: _save,
            ),
        ],
      ),
    );
  }
}

/// "Asha and 2 others saved this", with who has been and who loved it.
class _FriendsWhoSaved extends StatelessWidget {
  final List<FriendSave> friends;
  const _FriendsWhoSaved({required this.friends});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final first = friends.first.person.first;
    final title = friends.length == 1
        ? '$first saved this too'
        : friends.length == 2
        ? '$first and ${friends[1].person.first} saved this'
        : '$first and ${friends.length - 1} friends saved this';
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.55,
        ),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 30.0 + 22 * (friends.length.clamp(1, 4) - 1),
                height: 34,
                child: Stack(
                  children: [
                    for (final (i, f) in friends.take(4).indexed)
                      Positioned(
                        left: 22.0 * i,
                        child: Avatar(f.person, size: 34, ring: true),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final f in friends.take(6))
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => openFriend(context, f.person.id),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                child: Row(
                  children: [
                    Text(
                      f.person.displayName,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const Spacer(),
                    if (f.liked)
                      const Pill(
                        'Liked',
                        color: rose,
                        icon: Icons.favorite_rounded,
                      ),
                    if (f.liked && f.visited) const SizedBox(width: 6),
                    if (f.visited)
                      const Pill(
                        'Been',
                        color: leaf,
                        icon: Icons.check_rounded,
                      ),
                    if (!f.liked && !f.visited)
                      Text(
                        'Wants to go',
                        style: TextStyle(
                          color: theme.hintColor,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
