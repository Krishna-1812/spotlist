import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'own_place.dart';
import 'place_sheet.dart';

/// Looks places up on the map as someone types: waits for a pause, drops answers to old questions, and always
/// knows whether it is still looking, so "no matches" never flashes up before the search has even run.
class MapLookup extends ChangeNotifier {
  final Future<List<SearchHit>> Function(String q) _find;
  MapLookup(this._find);

  static const _minimum = 3;
  Timer? _pause;
  String _q = '';
  List<SearchHit> hits = [];
  bool looking = false;
  String? error;

  bool get tooShort => _q.length < _minimum;
  bool get nothing => !tooShort && !looking && hits.isEmpty && error == null;

  void typed(String text) {
    final q = text.trim();
    if (q == _q) return;
    _q = q;
    _pause?.cancel();
    error = null;
    if (tooShort) {
      hits = [];
      looking = false;
    } else {
      looking = true;
      _pause = Timer(const Duration(milliseconds: 500), now);
    }
    notifyListeners();
  }

  Future<void> now() async {
    _pause?.cancel();
    if (tooShort) return;
    final q = _q;
    looking = true;
    error = null;
    notifyListeners();
    List<SearchHit>? found;
    String? wrong;
    try {
      found = await _find(q);
    } catch (e) {
      wrong = friendlyError(e);
    }
    if (_gone || q != _q) return; // they have typed on: a newer search answers
    hits = found ?? [];
    error = wrong;
    looking = false;
    notifyListeners();
  }

  bool _gone = false;
  @override
  void dispose() {
    _gone = true;
    _pause?.cancel();
    super.dispose();
  }
}

/// Search your saves; if nothing matches, look the place up and save it by hand.
class SearchScreen extends StatefulWidget {
  final double? lat, lng;
  final String initial; // already typed in, and looked up at once
  const SearchScreen({super.key, this.lat, this.lng, this.initial = ''});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _q = TextEditingController();
  late final _lookup = MapLookup(
    (q) => context.read<AppState>().api.searchNew(
      q,
      lat: widget.lat,
      lng: widget.lng,
    ),
  );
  SearchHit? _saving;

  @override
  void initState() {
    super.initState();
    if (widget.initial.isEmpty) return;
    _q.text = widget.initial;
    afterFrame(() {
      if (mounted) _lookup.typed(widget.initial);
    });
  }

  List<Place> _mine(AppState s) {
    // every word has to match somewhere, in any order: "coffee mumbai" finds a cafe in Mumbai
    final words = _q.text
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return [];
    return s.places.where((p) {
      final all = [
        p.name,
        p.city,
        p.country,
        p.typeLabel,
        p.note,
        p.summary,
        ...p.recommended,
      ].join(' ').toLowerCase();
      return words.every(all.contains);
    }).toList();
  }

  void _set(String text) {
    _q.text = text;
    _q.selection = TextSelection.collapsed(offset: text.length);
    _changed(text);
  }

  void _changed(String text) {
    setState(() {});
    _lookup.typed(text);
  }

  Future<void> _save(SearchHit h) async {
    if (_saving != null) return;
    setState(() => _saving = h);
    final p = await guard(
      context,
      () => context.read<AppState>().saveSearchHit(h),
    );
    if (!mounted) return;
    setState(() => _saving = null);
    if (p == null) return;
    Haptics.celebrate();
    toast(context, '${p.name} is on your map', kind: ToastKind.good);
    showPlaceSheet(context, p.id);
  }

  /// Not on the map at all: they show us where it is.
  Future<void> _pinIt() async {
    Haptics.tap();
    FocusManager.instance.primaryFocus?.unfocus();
    final p = await pinItYourself(
      context,
      near: widget.lat == null ? null : LatLng(widget.lat!, widget.lng!),
      name: _q.text.trim(),
    );
    if (p == null || !mounted) return;
    toast(context, '${p.name} is on your map', kind: ToastKind.good);
    showPlaceSheet(context, p.id);
  }

  @override
  void dispose() {
    _lookup.dispose();
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final mine = _mine(s);
    final q = _q.text.trim();
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 16, 6),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Back',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _q,
                      autofocus: true,
                      onChanged: _changed,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _lookup.now(),
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                      ),
                      decoration: InputDecoration(
                        hintText: 'Places, cities, notes',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: q.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'Clear',
                                icon: const Icon(Icons.close_rounded),
                                onPressed: () {
                                  Haptics.select();
                                  _set('');
                                },
                              ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: _lookup,
                builder: (context, _) => ListView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.only(
                    bottom: 32 + MediaQuery.paddingOf(context).bottom,
                  ),
                  children: [
                    if (q.isEmpty) ..._ideas(s),
                    if (mine.isNotEmpty) ...[
                      const SectionLabel('In your saves'),
                      for (final (i, p) in mine.indexed)
                        FadeSlideIn(
                          key: ValueKey('m${p.id}'),
                          index: i < 6 ? i : 0,
                          child: PlaceTile(
                            place: p,
                            onTap: () => showPlaceSheet(context, p.id),
                          ),
                        ),
                    ],
                    if (q.isNotEmpty && _lookup.tooShort && mine.isEmpty)
                      const _Hint('Keep typing to search the whole map.'),
                    if (!_lookup.tooShort)
                      ...hitList(
                        context,
                        _lookup,
                        title: 'Add a new spot',
                        actionLabel: 'Save',
                        busy: _saving,
                        onPick: _save,
                      ),
                    if (!_lookup.tooShort && !_lookup.looking)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: SoftButton(
                          label: _lookup.hits.isEmpty
                              ? 'Put the pin there yourself'
                              : 'Not here? Put the pin there yourself',
                          icon: Icons.push_pin_rounded,
                          onTap: _pinIt,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Before anything is typed: a tap on a city or a kind of place starts the search.
  List<Widget> _ideas(AppState s) {
    if (s.places.isEmpty) {
      return const [
        Padding(
          padding: EdgeInsets.only(top: 60),
          child: EmptyState(
            emoji: '🔎',
            title: 'Find a spot',
            body: 'Type a name to look up any place and pin it on your map.',
          ),
        ),
      ];
    }
    List<String> top(String Function(Place) of) {
      final n = <String, int>{};
      for (final p in s.places) {
        final k = of(p);
        if (k.isNotEmpty) n[k] = (n[k] ?? 0) + 1;
      }
      return (n.keys.toList()..sort((a, b) => n[b]!.compareTo(n[a]!)))
          .take(8)
          .toList();
    }

    final cities = top((p) => p.city);
    final kinds = top((p) => p.type == 'other' ? '' : p.type);
    Widget chips(List<(String, String)> items) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (label, icon) in items)
            _IdeaChip(label: label, emoji: icon, onTap: () => _set(label)),
        ],
      ),
    );
    return [
      if (cities.isNotEmpty) ...[
        const SectionLabel('Your cities'),
        chips([for (final c in cities) (c, '')]),
      ],
      if (kinds.isNotEmpty) ...[
        const SectionLabel('In the mood for'),
        chips([for (final k in kinds) (placeTypes[k]!, placeEmoji[k]!)]),
      ],
    ];
  }
}

class _IdeaChip extends StatelessWidget {
  final String label, emoji;
  final VoidCallback onTap;
  const _IdeaChip({
    required this.label,
    required this.emoji,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Pressable(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (emoji.isNotEmpty) ...[
              ExcludeSemantics(
                child: Text(emoji, style: const TextStyle(fontSize: 15)),
              ),
              const SizedBox(width: 7),
            ],
            Flexible(
              child: WholeWords(
                child: Text(
                  label,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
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

class _Hint extends StatelessWidget {
  final String text;
  const _Hint(this.text);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 6, 20, 20),
    child: Text(
      text,
      style: TextStyle(color: Theme.of(context).hintColor, height: 1.4),
    ),
  );
}

/// What a [MapLookup] has found so far, as rows with one button each. Shared by search and "move this pin".
List<Widget> hitList(
  BuildContext context,
  MapLookup lookup, {
  required String title,
  required String actionLabel,
  required void Function(SearchHit) onPick,
  SearchHit? busy,
}) => [
  Padding(
    padding: const EdgeInsets.fromLTRB(20, 22, 20, 8),
    child: Row(
      children: [
        Expanded(child: Text(title, style: display(18))),
        if (lookup.looking)
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2.2, color: brand),
          ),
      ],
    ),
  ),
  if (lookup.error != null)
    Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 12, 12),
      child: Row(
        children: [
          Expanded(child: Text(lookup.error!)),
          TextButton(onPressed: lookup.now, child: const Text('Try again')),
        ],
      ),
    ),
  for (final (i, h) in lookup.hits.indexed)
    FadeSlideIn(
      key: ValueKey('h${h.name}${h.address}'),
      index: i,
      child: _HitTile(
        hit: h,
        actionLabel: actionLabel,
        busy: identical(h, busy),
        onTap: busy == null ? () => onPick(h) : null,
      ),
    ),
  if (lookup.looking && lookup.hits.isEmpty) const _Hint('Looking on the map…'),
  if (lookup.nothing)
    const _Hint('No matches on the map. Try adding the city.'),
];

class _HitTile extends StatelessWidget {
  final SearchHit hit;
  final String actionLabel;
  final bool busy;
  final VoidCallback? onTap;
  const _HitTile({
    required this.hit,
    required this.actionLabel,
    required this.busy,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fill = actionColor(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      child: Pressable(
        scale: 0.98,
        onTap: onTap,
        label: '$actionLabel ${hit.name}, ${hit.address}',
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: Row(
            children: [
              Stamp(
                size: 46,
                tilt: stampTilt(hit.name.hashCode & 0xffff, max: 4),
                color: theme.colorScheme.surfaceContainerHighest,
                child: Icon(
                  Icons.location_on_rounded,
                  color: theme.colorScheme.primary,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    WholeWords(
                      child: Text(
                        hit.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hit.address,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: theme.hintColor, fontSize: 13),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                constraints: const BoxConstraints(minWidth: 62, minHeight: 34),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: fill,
                  borderRadius: BorderRadius.circular(17),
                ),
                child: busy
                    ? SizedBox.square(
                        dimension: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: inkOn(fill),
                        ),
                      )
                    : Text(
                        actionLabel,
                        style: TextStyle(
                          color: inkOn(fill),
                          fontWeight: FontWeight.w800,
                          fontSize: 13,
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
