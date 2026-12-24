import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart' show Distance, LatLng;
import 'package:provider/provider.dart';

import '../album.dart' show Postmark;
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
import 'move_pin.dart';
import 'rate.dart';
import 'safety.dart';

Future<void> showPlaceSheet(BuildContext context, int placeId) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      barrierColor: mapFilm(context),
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
  LiveDetails _live = LiveDetails.none; // today's rating and hours, from Google
  bool _askedLive = false;
  String? error;
  bool _stampNow = false; // just ticked "been": the ink mark lands with a thump

  @override
  void initState() {
    super.initState();
    // what the app already knows shows at once; the rest (sources, lists, friends) fills in behind it
    place = context
        .read<AppState>()
        .places
        .where((p) => p.id == widget.placeId)
        .firstOrNull;
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await context.read<AppState>().api.place(widget.placeId);
      if (!mounted) return;
      setState(() {
        place = p;
        error = null;
      });
      unawaited(_loadLive(p));
    } catch (e) {
      if (mounted) setState(() => error = friendlyError(e));
    }
  }

  /// Once per opening: each ask is a paid call.
  Future<void> _loadLive(Place p) async {
    if (p.provider != 'google' || _askedLive) return;
    _askedLive = true;
    try {
      final live = await context.read<AppState>().api.placeLive(p.id);
      if (mounted && !live.isEmpty) setState(() => _live = live);
    } catch (_) {
      // the page is whole without them
    }
  }

  Future<void> _movePin() async {
    final moved = await movePin(context, place!);
    if (moved == null || !mounted) return;
    setState(() {
      place = moved.withDetailsOf(place!);
      _live = LiveDetails.none; // they were the old spot's
      _askedLive = false;
    });
    _load();
  }

  Future<void> _pinIsRight() async {
    final p = place!;
    final u = await guard(
      context,
      () => context.read<AppState>().confirmPin(p),
    );
    if (u == null || !mounted) return;
    Haptics.success();
    setState(() => place = u.withDetailsOf(p));
    _load();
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
          minLines: 3,
          maxLines: 6,
          textCapitalization: TextCapitalization.sentences,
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
    if (saved == null || !mounted || saved.trim() == p.note) return;
    final u = await guard(
      context,
      () => context.read<AppState>().saveNote(p, saved.trim()),
    );
    if (u != null && mounted) {
      Haptics.success();
      setState(() => place = u.withDetailsOf(place!));
    }
  }

  /// Near enough to share the phone's clock. Otherwise the page says what today's hours are, not whether it's open.
  static bool _nearMe(Place p, (double, double)? here) =>
      here != null &&
      p.hasLocation &&
      const Distance()(LatLng(here.$1, here.$2), LatLng(p.lat!, p.lng!)) <
          150000;

  TextStyle _hourStyle(bool today) => TextStyle(
    fontWeight: today ? FontWeight.w800 : FontWeight.w500,
    color: Theme.of(
      context,
    ).colorScheme.onSurface.withValues(alpha: today ? 1 : 0.8),
  );

  @override
  Widget build(BuildContext context) {
    final p = _live.isEmpty ? place : place?.copyWith(live: _live);
    if (p == null) {
      return ListView(
        controller: widget.scroll,
        children: [
          if (error == null)
            const Padding(
              padding: EdgeInsets.only(top: 80),
              child: Center(child: CircularProgressIndicator(color: brand)),
            )
          else
            EmptyState(
              emoji: '📡',
              title: "Couldn't open this place",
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
        ],
      );
    }
    final state = context.read<AppState>();
    final theme = Theme.of(context);
    final hint = theme.hintColor;
    final tc = typeColor(p.type);
    final hours = openState(
      p.openingHours,
      DateTime.now(),
      local: _nearMe(p, state.here),
    );
    final week = weekLines(p.openingHours, DateTime.now());

    // Optimistic: the button flips (with its feel and burst) the moment it's tapped; the server catches up, and a
    // failure puts it back.
    Future<void> toggle({required bool like}) async {
      final before = place!;
      final now = before.copyWith(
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
      if (!mounted) return;
      setState(() => place = u?.withDetailsOf(place!) ?? before);
      // just went: ask how it was while it's fresh (skippable)
      if (!like && u != null && u.visited) {
        final rated = await showRateSheet(context, u);
        if (rated != null && mounted) {
          setState(() => place = rated.withDetailsOf(place!));
        }
      }
    }

    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(0, 0, 0, 40),
      children: [
        FadeSlideIn(
          index: 1,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Ticket(
                  top: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        PlaceStamp(
                          p,
                          size: p.photo.isEmpty ? 92 : 124,
                          tilt: stampTilt(p.id, max: 5),
                          elevation: 2,
                        ),
                        const SizedBox(height: 14),
                        if (p.type != 'other') ...[
                          Text(
                            p.typeLabel.toUpperCase(),
                            semanticsLabel: p.typeLabel,
                            style: tagStyle(context, color: tc),
                          ),
                          const SizedBox(height: 4),
                        ],
                        WholeWords(
                          child: Text(
                            p.name,
                            style: display(27, weight: FontWeight.w800),
                          ),
                        ),
                        if (p.rating != null ||
                            p.priceHint.isNotEmpty ||
                            hours != null) ...[
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              if (p.rating != null)
                                Pill(
                                  '${p.rating!.toStringAsFixed(1)}${p.ratingCount != null ? ' · ${_compact(p.ratingCount!)}' : ''}',
                                  icon: Icons.star_rounded,
                                  color: const Color(0xFFC9964F),
                                  textColor: theme.colorScheme.onSurface,
                                ),
                              if (p.priceHint.isNotEmpty)
                                Pill(
                                  p.priceHint,
                                  color: leaf,
                                  textColor: theme.colorScheme.onSurface,
                                ),
                              if (hours != null)
                                Pill(
                                  '$hours',
                                  icon: Icons.schedule_rounded,
                                  color: switch (hours.kind) {
                                    OpenKind.open => leaf,
                                    OpenKind.closed => dangerInk(context),
                                    OpenKind.unknown => hint,
                                    _ => const Color(0xFFC9964F),
                                  },
                                  textColor: theme.colorScheme.onSurface,
                                ),
                            ],
                          ),
                        ],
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
                                  semanticsLabel: p.where,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: tagStyle(context),
                                ),
                              ),
                            ],
                          ),
                        if (p.mine) ...[
                          const SizedBox(height: 16),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final action in [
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
                                    if (mounted) _load();
                                  },
                                ),
                                RoundAction(
                                  icon: Icons.directions_rounded,
                                  label: 'Directions',
                                  active: true,
                                  activeColor: const Color(0xFF4A7CA6),
                                  onTap: () => openUrl(context, mapsLinkFor(p)),
                                ),
                              ])
                                Expanded(child: action),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                // postmarked the day it was saved, until "been here" is stamped in its place
                if (p.mine && !p.visited)
                  Positioned(
                    right: 26,
                    top: 34,
                    child: ExcludeSemantics(
                      child: Postmark(
                        word: 'SAVED',
                        at: p.createdAt,
                        size: 84,
                        paper: false,
                        color: hint.withValues(alpha: 0.6),
                      ),
                    ),
                  ),
                if (p.visited)
                  Positioned(
                    right: 16,
                    top: 26,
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
        if (p.mine && p.unsure)
          FadeSlideIn(
            index: 2,
            child: _UnsurePin(onMove: _movePin, onRight: _pinIsRight),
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
              onRated: (u) => setState(() => place = u.withDetailsOf(place!)),
            ),
          ),
        ],
        if (p.summary.isNotEmpty)
          _Card(
            title: 'Why it was saved',
            child: Text(
              p.summary,
              style: const TextStyle(fontSize: 15.5, height: 1.5),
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
                if (week != null)
                  for (final (i, (day, times)) in week.$1.indexed)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2.5),
                      // side by side, or the times under the day when text is large
                      child: Flex(
                        direction: bigText(context)
                            ? Axis.vertical
                            : Axis.horizontal,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: bigText(context)
                            ? [
                                Text(day, style: _hourStyle(i == week.$2)),
                                Text(times, style: _hourStyle(i == week.$2)),
                              ]
                            : [
                                SizedBox(
                                  width: wordsRoom(context, 96),
                                  child: Text(
                                    day,
                                    style: _hourStyle(i == week.$2),
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    times,
                                    style: _hourStyle(i == week.$2),
                                  ),
                                ),
                              ],
                      ),
                    )
                else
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
        if (p.hasLocation ||
            p.address.isNotEmpty ||
            p.website.isNotEmpty ||
            p.phone.isNotEmpty ||
            p.mine)
          _Card(
            title: 'Details',
            padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
            child: Column(
              children: [
                if (p.hasLocation)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                    child: Pressable(
                      scale: 0.98,
                      label: 'Open in maps',
                      onTap: () => openUrl(context, mapsLinkFor(p)),
                      child: MiniMap(
                        places: [p],
                        height: 140,
                        radius: BorderRadius.circular(18),
                        zoom: 15.5,
                      ),
                    ),
                  ),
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
                    lines: 1, // a long address has nowhere good to break
                    onTap: () => openUrl(context, p.website),
                  ),
                if (p.phone.isNotEmpty)
                  _DetailRow(
                    icon: Icons.call_rounded,
                    text: p.phone,
                    color: leaf,
                    onTap: () => openUrl(
                      context,
                      'tel:${p.phone.replaceAll(RegExp(r'[^0-9+]'), '')}',
                    ),
                  ),
                if (!_live.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Rating, hours and contact details: Google Maps',
                        style: TextStyle(color: hint, fontSize: 12),
                      ),
                    ),
                  ),
                if (p.mine)
                  _DetailRow(
                    icon: Icons.edit_location_alt_rounded,
                    text: 'Wrong spot? Move this pin',
                    color: hint,
                    onTap: _movePin,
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
                  Pressable(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => CollectionScreen(id: c.id),
                      ),
                    ),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        color: listColor(c.id, c.tone),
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
                          child: Cover(src.thumbnailUrl),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              src.title.isNotEmpty
                                  ? src.title
                                  : src.url.replaceFirst(
                                      RegExp(r'^https?://(www\.)?'),
                                      '',
                                    ),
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
        if (!p.mine)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: Center(
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: hint,
                  minimumSize: const Size(48, 48),
                ),
                icon: const Icon(Icons.flag_outlined, size: 20),
                label: const Text('Report this place'),
                onPressed: () async {
                  final blocked = await showReport(
                    context,
                    Reported.place,
                    p.id,
                    what: p.name,
                    person: p.owner,
                  );
                  if (blocked && context.mounted) Navigator.pop(context);
                },
              ),
            ),
          ),
        if (p.mine)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
            child: Center(
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: theme.brightness == Brightness.dark
                      ? const Color(0xFFFF8F8A)
                      : const Color(0xFFC02F3A),
                  minimumSize: const Size(48, 48),
                ),
                icon: const Icon(Icons.delete_outline_rounded),
                label: const Text('Remove from my saves'),
                onPressed: () {
                  Haptics.thud();
                  state.removePlaceWithUndo(p);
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
}

/// "We're not certain this is the right spot": yes, or put it right.
class _UnsurePin extends StatelessWidget {
  final VoidCallback onMove, onRight;
  const _UnsurePin({required this.onMove, required this.onRight});

  @override
  Widget build(BuildContext context) {
    Widget answer(String label, VoidCallback onTap) => TextButton(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 44),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: const StadiumBorder(),
      ),
      onPressed: onTap,
      child: Text(label),
    );
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFC9964F).withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Text('🤔', style: TextStyle(fontSize: 20)),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'This pin is our best guess. Is it in the right spot?',
                  style: TextStyle(fontWeight: FontWeight.w600, height: 1.35),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              answer('Yes, it is', onRight),
              answer('Move it', onMove),
            ],
          ),
        ],
      ),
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
  final int lines;
  const _DetailRow({
    required this.icon,
    required this.text,
    required this.color,
    required this.onTap,
    this.lines = 3,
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
              maxLines: lines,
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
    s.refreshFriends().catchError((_) {}); // the feed ticks it too
    toast(
      context,
      '${widget.place.name} is on your map now',
      kind: ToastKind.good,
    );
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
                width: 34.0 + 22 * (friends.length.clamp(1, 4) - 1),
                height: 34,
                child: Stack(
                  clipBehavior: Clip.none, // the faces' soft shadow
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
                    Expanded(
                      child: Text(
                        f.person.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    const SizedBox(width: 8),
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
