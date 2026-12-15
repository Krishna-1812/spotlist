import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:provider/provider.dart';

import '../api.dart';
import '../haptics.dart';
import '../hours.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'collections.dart';
import 'friends.dart';
import 'home_map.dart' show kmBetween, pointOf;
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
  LiveDetails _live = LiveDetails
      .none; // Google's rating and hours, asked for each time the sheet opens
  bool _askedLive = false;
  String? error;
  bool _stampNow = false; // just ticked "been": the ink mark lands with a thump
  bool _copying = false; // saving a friend's place to my own map

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final api = context.read<AppState>().api;
      final p = await api.place(widget.placeId);
      if (!mounted) return;
      setState(() => place = p);
      if (p.provider == 'google' && !_askedLive) {
        _askedLive = true; // once per opening: each ask is a paid call
        final live = await api
            .placeLive(p.id)
            .catchError(
              (_) => LiveDetails.none, // the saved details still show
            );
        if (mounted && !live.isEmpty) setState(() => _live = live);
      }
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
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            hintText: 'Who told you about it, what to order, when to go',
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

  /// A friend's place onto my own map.
  Future<void> _copy() async {
    final s = context.read<AppState>();
    final p = place!;
    setState(() => _copying = true);
    final mine = await guard(context, () => s.api.copyPlace(p.id));
    if (!mounted) return;
    setState(() => _copying = false);
    if (mine == null) return;
    Haptics.celebrate();
    s.refreshPlaces().catchError((_) {});
    toast(context, '${p.name} is on your map now');
    _load();
  }

  /// Metres from where the phone last was, when it let us look.
  int? _metres(Place p) {
    final here = context.read<AppState>().here;
    if (here == null || !p.hasLocation) return null;
    return (kmBetween(LatLng(here.lat, here.lng), pointOf(p)) * 1000).round();
  }

  @override
  Widget build(BuildContext context) {
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(error!, textAlign: TextAlign.center),
        ),
      );
    }
    final saved = place;
    if (saved == null) {
      return const Center(child: CircularProgressIndicator(color: brand));
    }
    final p = _live.isEmpty ? saved : saved.withLive(_live);
    final state = context.read<AppState>();
    final theme = Theme.of(context);
    final metres = _metres(p);
    // Open or closed only when the place keeps the phone's time: near enough to be in the same time zone.
    final hours = openState(
      p.openingHours,
      DateTime.now(),
      local: metres != null && metres < 150000,
    );

    // Optimistic: the tile flips (with its feel and burst) the moment it's tapped; the server catches up, and a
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

    final first = p.sources.firstOrNull;
    final others = p.sources.skip(1).toList();
    final dugUp = [
      for (final s in p.sources)
        if (s.evidence.isDugUp) s,
    ];
    final hasWhere =
        p.hasLocation ||
        p.address.isNotEmpty ||
        p.openingHours.isNotEmpty ||
        p.website.isNotEmpty ||
        p.phone.isNotEmpty;

    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(0, 2, 0, 44),
      children: [
        if (!p.mine && p.owner != null) _FromFriend(place: p),
        FadeSlideIn(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Ticket(
              top: _TicketTop(
                place: p,
                metres: metres,
                hours: hours,
                mark: !p.visited
                    ? null
                    : RubberStamp(
                        key: ValueKey('been-${p.verdict}'),
                        text: p.verdict == 'loved' ? 'LOVED IT' : 'BEEN HERE',
                        sub: _stampDate(p.visitedAt),
                        color: p.verdict == 'loved' ? rose : leaf,
                        animate: _stampNow,
                      ),
              ),
              bottom: _TicketMemory(place: p, source: first),
            ),
          ),
        ),
        FadeSlideIn(
          index: 1,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: p.mine
                ? Row(
                    children: [
                      Expanded(
                        child: ActionTile(
                          icon: Icons.directions_rounded,
                          label: 'Directions',
                          filled: true,
                          onTap: () => openUrl(context, mapsLinkFor(p)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ActionTile(
                          icon: p.liked
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          label: p.liked ? 'Liked' : 'Like',
                          active: p.liked,
                          toggled: p.liked,
                          activeColor: rose,
                          feel: null,
                          onTap: () => toggle(like: true),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ActionTile(
                          icon: p.visited
                              ? Icons.check_circle_rounded
                              : Icons.check_circle_outline_rounded,
                          label: p.visited ? 'Been' : 'Been?',
                          active: p.visited,
                          toggled: p.visited,
                          activeColor: leaf,
                          feel: null,
                          onTap: () => toggle(like: false),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ActionTile(
                          icon: Icons.playlist_add_rounded,
                          label: p.collections.isEmpty
                              ? 'Add to list'
                              : 'Lists',
                          onTap: () async {
                            await showAddToListSheet(context, [p.id]);
                            _load();
                          },
                        ),
                      ),
                    ],
                  )
                : Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: p.myCopy != null
                            ? ActionTile(
                                icon: Icons.check_rounded,
                                label: 'On your map too',
                                onTap: () {
                                  Navigator.pop(context);
                                  showPlaceSheet(context, p.myCopy!);
                                },
                              )
                            : ActionTile(
                                icon: _copying
                                    ? Icons.hourglass_top_rounded
                                    : Icons.bookmark_add_rounded,
                                label: 'Save to my map',
                                filled: true,
                                onTap: _copying ? null : _copy,
                              ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ActionTile(
                          icon: Icons.directions_rounded,
                          label: 'Directions',
                          onTap: () => openUrl(context, mapsLinkFor(p)),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
        if (p.friends.any((f) => f.placeId != p.id))
          FadeSlideIn(
            index: 2,
            child: Padding(
              padding: const EdgeInsets.only(top: 14),
              child: _FriendsWhoSaved(
                friends: [
                  for (final f in p.friends)
                    if (f.placeId != p.id) f,
                ],
              ),
            ),
          ),
        if (p.mine && p.visited) ...[
          const SizedBox(height: 14),
          FadeSlideIn(
            index: 2,
            child: PlaceScoreCard(
              place: p,
              onRated: (u) => setState(() => place = _merge(u)),
            ),
          ),
        ],
        if (p.recommended.isNotEmpty)
          _Section(
            label: 'What to try',
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final r in p.recommended)
                  _TryChip(r, color: typeColor(p.type)),
              ],
            ),
          ),
        if (p.mine)
          _Section(
            label: 'Your note',
            action: p.note.isEmpty ? null : 'Edit',
            onAction: _editNote,
            child: p.note.isEmpty
                ? _AddNote(onTap: _editNote)
                : Pressable(
                    scale: 0.99,
                    onTap: _editNote,
                    child: Text(
                      p.note,
                      style: const TextStyle(
                        fontSize: TextSize.body,
                        height: 1.5,
                      ),
                    ),
                  ),
          ),
        if (hasWhere)
          _Section(
            label: 'Where',
            child: Column(
              children: [
                if (p.hasLocation)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Pressable(
                      scale: 0.98,
                      label: 'Open ${p.name} in maps',
                      onTap: () => openUrl(context, mapsLinkFor(p)),
                      child: MiniMap(
                        places: [p],
                        height: 150,
                        radius: BorderRadius.circular(20),
                        zoom: 15.5,
                      ),
                    ),
                  ),
                if (p.address.isNotEmpty)
                  _InfoRow(
                    icon: Icons.place_outlined,
                    text: p.address,
                    onTap: () => openUrl(context, mapsLinkFor(p)),
                  ),
                if (p.openingHours.isNotEmpty)
                  _HoursRow(lines: p.openingHours, now: hours),
                if (p.website.isNotEmpty)
                  _InfoRow(
                    icon: Icons.language_rounded,
                    text: p.website
                        .replaceFirst(RegExp(r'^https?://(www\.)?'), '')
                        .replaceFirst(RegExp(r'/$'), ''),
                    onTap: () => openUrl(context, p.website),
                  ),
                if (p.phone.isNotEmpty)
                  _InfoRow(
                    icon: Icons.call_outlined,
                    text: p.phone,
                    onTap: () => openUrl(context, 'tel:${p.phone}'),
                  ),
              ],
            ),
          ),
        if (p.collections.isNotEmpty)
          _Section(
            label: 'In your lists',
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [for (final c in p.collections) _ListChip(c)],
            ),
          ),
        if (others.isNotEmpty || dugUp.isNotEmpty)
          _Section(
            label: others.isNotEmpty ? 'Also saved from' : 'How it was found',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final s in others)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _SourceLine(source: s),
                  ),
                for (final s in dugUp)
                  EvidenceCard(
                    evidence: s.evidence,
                    margin: const EdgeInsets.only(bottom: 10),
                  ),
              ],
            ),
          ),
        if (p.mine)
          Padding(
            padding: const EdgeInsets.only(top: 26),
            child: Center(
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: theme.hintColor,
                  textStyle: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: TextSize.body,
                  ),
                ),
                icon: const Icon(Icons.delete_outline_rounded, size: 19),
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

  // PATCH returns the bare place; keep the detail-only fields we already have.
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
      provider: u.provider,
      openingHours: u.openingHours,
      recommended: u.recommended,
      priceHint: u.priceHint,
      liked: liked ?? u.liked,
      visited: visited ?? u.visited,
      verdict: visited == false ? '' : u.verdict,
      rank: visited == false ? null : u.rank,
      visitedAt: u.visitedAt,
      createdAt: u.createdAt ?? p.createdAt,
      sources: p.sources,
      sourceKind: p.sourceKind,
      sourceAuthor: p.sourceAuthor,
      collections: p.collections,
      mine: p.mine,
      friends: p.friends,
      owner: p.owner,
      myCopy: p.myCopy,
    );
  }
}

const _nb = '\u00a0'; // a space a line never breaks at

String _compact(int n) =>
    n >= 1000 ? '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}k' : '$n';

/// "today", "yesterday", "3 weeks ago": when a save went on the map.
String savedWhen(double at) {
  final days = DateTime.now()
      .difference(DateTime.fromMillisecondsSinceEpoch((at * 1000).round()))
      .inDays;
  if (days < 1) return 'today';
  if (days < 2) return 'yesterday';
  if (days < 14) return '$days days ago';
  if (days < 60) return '${days ~/ 7} weeks ago';
  if (days < 365) return '${days ~/ 30} months ago';
  final years = days ~/ 365;
  return years == 1 ? 'a year ago' : '$years years ago';
}

/// The ticket's top half: the stamp, what and where it is, its name, and the line that helps decide whether to go
/// (open or not, how far, how it's rated).
class _TicketTop extends StatelessWidget {
  final Place place;
  final int? metres;
  final OpenState? hours;

  /// The rubber stamp once it's been visited, inked beside the name.
  final Widget? mark;
  const _TicketTop({required this.place, this.metres, this.hours, this.mark});

  @override
  Widget build(BuildContext context) {
    final p = place;
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    // the kind's deep ink: the bright colour is too faint for small capitals on the ticket's tint
    final tc = typeInk(
      p.type,
      dark: Theme.of(context).brightness == Brightness.dark,
    );
    // a fact never breaks inside itself; a long line wraps after a dot
    final dot = TextSpan(
      text: '$_nb$_nb·  ',
      style: TextStyle(color: hint.withValues(alpha: 0.6)),
    );
    final facts = <List<InlineSpan>>[
      if (hours != null)
        [
          if (hours!.lead.isNotEmpty)
            TextSpan(
              text: hours!.lead,
              style: TextStyle(
                color: openColour(context, hours!.kind),
                fontWeight: FontWeight.w800,
              ),
            ),
          if (hours!.lead.isNotEmpty && hours!.rest.isNotEmpty)
            const TextSpan(text: _nb),
          if (hours!.rest.isNotEmpty)
            TextSpan(text: hours!.rest.replaceAll(' ', _nb)),
        ],
      if (p.rating != null)
        [
          const WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: EdgeInsets.only(right: 2),
              child: Icon(Icons.star_rounded, size: 16, color: attention),
            ),
          ),
          TextSpan(
            text: p.rating!.toStringAsFixed(1),
            style: TextStyle(color: theme.colorScheme.onSurface),
          ),
          if (p.ratingCount != null)
            TextSpan(text: '$_nb(${_compact(p.ratingCount!)})'),
        ],
      if (metres != null && metres! < 50000)
        [TextSpan(text: fmtDistance(metres!).replaceAll(' ', _nb))],
      if (p.priceHint.isNotEmpty)
        [TextSpan(text: p.priceHint.replaceAll(' ', _nb))],
    ];
    final tag = [
      p.typeLabel,
      if (p.city.isNotEmpty) p.city,
    ].join(' · ').toUpperCase();
    // with large text the name needs the whole width, so the rubber stamp goes under it instead of beside it
    final bigText =
        MediaQuery.textScalerOf(context).scale(TextSize.body) >
        TextSize.body * 1.3;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stamp.type(
                context,
                type: p.type,
                size: 62,
                tilt: stampTilt(p.id, max: 5),
                elevation: 1.5,
              ),
              const SizedBox(width: 15),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 3),
                    Text(
                      tag,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tagStyle(context, color: tc),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      p.name,
                      style: display(TextSize.heading, weight: FontWeight.w800),
                    ),
                    if (mark != null && bigText)
                      Padding(
                        padding: const EdgeInsets.only(top: 10, left: 2),
                        child: mark,
                      ),
                  ],
                ),
              ),
              // the rubber stamp keeps its own room, so a long name wraps instead of running under the ink
              if (mark != null && !bigText)
                SizedBox(
                  width: 92,
                  height: 62,
                  child: OverflowBox(
                    maxWidth: 160,
                    alignment: Alignment.topRight,
                    child: Transform.scale(
                      scale: 0.9,
                      alignment: Alignment.topRight,
                      child: mark,
                    ),
                  ),
                ),
            ],
          ),
          // the facts that help decide, across the ticket's full width
          if (facts.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text.rich(
              TextSpan(
                children: [
                  for (final (i, f) in facts.indexed) ...[if (i > 0) dot, ...f],
                ],
              ),
              style: TextStyle(
                color: hint,
                fontSize: TextSize.body,
                fontWeight: FontWeight.w700,
                height: 1.4,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The ticket's bottom half: why it was saved, in a sentence, and the post it came from.
class _TicketMemory extends StatelessWidget {
  final Place place;
  final SourceRef? source;
  const _TicketMemory({required this.place, this.source});

  @override
  Widget build(BuildContext context) {
    final p = place;
    final hint = Theme.of(context).hintColor;
    final src = source;
    final why = p.summary.trim();
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (why.isNotEmpty)
            Text(
              why,
              style: display(
                TextSize.title,
                weight: FontWeight.w600,
                height: 1.3,
              ),
            ),
          if (src != null) ...[
            if (why.isNotEmpty) const SizedBox(height: 14),
            _SourceLine(source: src, savedAt: p.createdAt),
          ] else if (why.isEmpty)
            Row(
              children: [
                Icon(Icons.bookmark_rounded, size: 16, color: hint),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    [
                      p.mine ? 'Saved by you' : 'On their map',
                      if (p.createdAt != null) savedWhen(p.createdAt!),
                    ].join(' · '),
                    style: TextStyle(
                      color: hint,
                      fontWeight: FontWeight.w700,
                      fontSize: TextSize.small,
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// The post a save came from: a small picture of it, who posted it, where, and when it was saved. Opens the post.
class _SourceLine extends StatelessWidget {
  final SourceRef source;
  final double? savedAt;
  const _SourceLine({required this.source, this.savedAt});

  @override
  Widget build(BuildContext context) {
    final s = source;
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    final who = s.creator.isNotEmpty
        ? s.creator
        : s.title.isNotEmpty && s.kind != 'google_maps' && s.kind != 'maps'
        ? s.title
        : s.label;
    final sub = [
      if (who != s.label) s.label,
      if (savedAt != null) 'saved ${savedWhen(savedAt!)}',
    ].join(' · ');
    final canOpen = s.url.startsWith('http');
    return Semantics(
      button: canOpen,
      label: 'From $who${sub.isEmpty ? '' : ', $sub'}',
      excludeSemantics: true,
      child: Pressable(
        scale: 0.98,
        onTap: canOpen ? () => openUrl(context, s.url) : null,
        child: Row(
          children: [
            _SourceThumb(source: s),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    who,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: TextSize.body,
                    ),
                  ),
                  if (sub.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: hint,
                        fontWeight: FontWeight.w600,
                        fontSize: TextSize.small,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (canOpen) ...[
              const SizedBox(width: 8),
              Icon(Icons.north_east_rounded, size: 18, color: hint),
            ],
          ],
        ),
      ),
    );
  }
}

/// A still from the post, or (when there's none, or it has expired) a tile with a mark for the kind of post.
class _SourceThumb extends StatelessWidget {
  final SourceRef source;
  const _SourceThumb({required this.source});

  static const double _size = 46;

  @override
  Widget build(BuildContext context) {
    final s = source;
    final video = const {'instagram', 'tiktok', 'youtube'}.contains(s.kind);
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget tile() => Container(
      color: dark ? const Color(0xFF2E3038) : ink,
      alignment: Alignment.center,
      child: Icon(
        switch (s.kind) {
          'instagram' || 'tiktok' || 'youtube' => Icons.play_arrow_rounded,
          'google_maps' || 'maps' => Icons.map_rounded,
          'screenshot' => Icons.image_rounded,
          _ => Icons.link_rounded,
        },
        color: Colors.white,
        size: 24,
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox.square(
        dimension: _size,
        child: s.thumbnailUrl.isEmpty
            ? tile()
            : Stack(
                fit: StackFit.expand,
                children: [
                  Image.network(
                    s.thumbnailUrl,
                    fit: BoxFit.cover,
                    cacheWidth: thumbDecodeWidth(context, _size),
                    errorBuilder: (_, _, _) => tile(),
                  ),
                  if (video)
                    Center(
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.45),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          color: Colors.white,
                          size: 16,
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}

/// On a friend's place, above its ticket: whose map it is from and what they made of it.
class _FromFriend extends StatelessWidget {
  final Place place;
  const _FromFriend({required this.place});

  @override
  Widget build(BuildContext context) {
    final p = place;
    final o = p.owner!;
    final hint = Theme.of(context).hintColor;
    final verdict = p.visited
        ? (p.liked ? 'they loved it' : "they've been")
        : (p.liked ? 'they want to go' : 'on their wish list');
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Pressable(
        scale: 0.98,
        onTap: () => openFriend(context, o.id),
        child: Row(
          children: [
            Avatar(o, size: 30),
            const SizedBox(width: 10),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    const TextSpan(text: 'From '),
                    TextSpan(
                      text: "${o.first}'s map",
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurface,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    TextSpan(text: '  ·  $verdict'),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: hint,
                  fontWeight: FontWeight.w600,
                  fontSize: TextSize.body,
                ),
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: hint),
          ],
        ),
      ),
    );
  }
}

/// A part of the sheet under the ticket: a small-caps label, maybe a text action on the right, and its content.
class _Section extends StatelessWidget {
  final String label;
  final Widget child;
  final String? action;
  final VoidCallback? onAction;
  const _Section({
    required this.label,
    required this.child,
    this.action,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 26, 20, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 24,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    label.toUpperCase(),
                    style: tagStyle(context, size: TextSize.tiny),
                  ),
                ),
              ),
              if (action != null)
                Pressable(
                  onTap: onAction,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      action!,
                      style: const TextStyle(
                        color: brandDeep,
                        fontWeight: FontWeight.w800,
                        fontSize: TextSize.small,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        child,
      ],
    ),
  );
}

class _TryChip extends StatelessWidget {
  final String text;
  final Color color;
  const _TryChip(this.text, {required this.color});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          color.withValues(alpha: dark ? 0.22 : 0.13),
          Theme.of(context).colorScheme.surface,
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: TextSize.body,
        ),
      ),
    );
  }
}

/// No note yet: a dashed space that asks for one.
class _AddNote extends StatelessWidget {
  final VoidCallback onTap;
  const _AddNote({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    return Semantics(
      button: true,
      label: 'Add a note',
      excludeSemantics: true,
      child: Pressable(
        scale: 0.98,
        onTap: onTap,
        child: CustomPaint(
          painter: _DashedBox(hint.withValues(alpha: 0.45)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
            child: Row(
              children: [
                Icon(Icons.edit_outlined, size: 18, color: hint),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Add a note: who told you, what to order, when to go',
                    style: TextStyle(
                      color: hint,
                      fontWeight: FontWeight.w600,
                      fontSize: TextSize.body,
                      height: 1.35,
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

class _DashedBox extends CustomPainter {
  final Color color;
  _DashedBox(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(16)),
      );
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 9) {
        canvas.drawPath(m.extractPath(d, d + 5), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBox old) => old.color != color;
}

/// A line of the Where part: an icon, the text, maybe a quieter line under it, and an arrow when it opens something.
class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String text;
  final InlineSpan? rich;
  final VoidCallback? onTap;
  final Widget? trailing;
  const _InfoRow({
    required this.icon,
    required this.text,
    this.rich,
    this.onTap,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(
          children: [
            Icon(icon, size: 21, color: hint),
            const SizedBox(width: 14),
            Expanded(
              child: Text.rich(
                rich ?? TextSpan(text: text),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: TextSize.body,
                ),
              ),
            ),
            trailing ??
                (onTap == null
                    ? const SizedBox.shrink()
                    : Icon(
                        Icons.chevron_right_rounded,
                        color: hint.withValues(alpha: 0.7),
                      )),
          ],
        ),
      ),
    );
  }
}

/// Today's hours (open or not, when it can tell), opening into the whole week.
class _HoursRow extends StatefulWidget {
  final List<String> lines;
  final OpenState? now;
  const _HoursRow({required this.lines, this.now});

  @override
  State<_HoursRow> createState() => _HoursRowState();
}

class _HoursRowState extends State<_HoursRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    final week = weekLines(widget.lines, DateTime.now());
    final s = widget.now;
    final head = s == null
        ? TextSpan(text: week == null ? widget.lines.first : 'Opening hours')
        : TextSpan(
            children: [
              if (s.lead.isNotEmpty)
                TextSpan(
                  text: s.lead,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: openColour(context, s.kind),
                  ),
                ),
              if (s.lead.isNotEmpty && s.rest.isNotEmpty)
                const TextSpan(text: ' '),
              TextSpan(text: s.rest),
            ],
          );
    final canOpen = week != null || widget.lines.length > 1;
    return Column(
      children: [
        _InfoRow(
          icon: Icons.schedule_rounded,
          text: '',
          rich: head,
          onTap: canOpen ? () => setState(() => _open = !_open) : null,
          trailing: canOpen
              ? AnimatedRotation(
                  turns: _open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: Icon(
                    Icons.expand_more_rounded,
                    color: hint.withValues(alpha: 0.7),
                  ),
                )
              : null,
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: !_open
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.fromLTRB(35, 0, 0, 10),
                  child: Column(
                    children: [
                      if (week == null)
                        for (final l in widget.lines)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Text(
                                l,
                                style: const TextStyle(fontSize: TextSize.body),
                              ),
                            ),
                          )
                      else
                        for (final (i, (day, h)) in week.$1.indexed)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 3.5),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 96,
                                  child: Text(
                                    day,
                                    style: TextStyle(
                                      fontSize: TextSize.body,
                                      fontWeight: i == week.$2
                                          ? FontWeight.w800
                                          : FontWeight.w600,
                                      color: i == week.$2 ? null : hint,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    h,
                                    style: TextStyle(
                                      fontSize: TextSize.body,
                                      fontWeight: i == week.$2
                                          ? FontWeight.w800
                                          : FontWeight.w500,
                                      color: i == week.$2 ? null : hint,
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
      ],
    );
  }
}

/// One of your lists this place is in: its emoji and name on a tint of the list's colour.
class _ListChip extends StatelessWidget {
  final CollectionRef list;
  const _ListChip(this.list);

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final c = nameColor('${list.id}${list.title}');
    return Pressable(
      scale: 0.96,
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => CollectionScreen(id: list.id)),
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 8, 13, 8),
        decoration: BoxDecoration(
          color: Color.alphaBlend(
            c.withValues(alpha: dark ? 0.24 : 0.14),
            Theme.of(context).colorScheme.surface,
          ),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (list.emoji.isEmpty)
              Container(
                width: 8,
                height: 8,
                margin: const EdgeInsets.only(right: 8),
                decoration: BoxDecoration(color: c, shape: BoxShape.circle),
              ),
            Text(
              '${list.emoji} ${list.title}'.trim(),
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: TextSize.body,
              ),
            ),
          ],
        ),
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
                    fontSize: TextSize.body,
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
                          fontSize: TextSize.small,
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

/// Open, closing soon or closed, in words dark enough to read on the ticket's tint (lighter at night).
Color openColour(BuildContext context, OpenKind kind) => inkOf(switch (kind) {
  OpenKind.open => leaf,
  OpenKind.closingSoon || OpenKind.openingSoon => attention,
  _ => rose,
}, dark: Theme.of(context).brightness == Brightness.dark);
