import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'place_sheet.dart';

/// Search your saves; if nothing matches, look the place up and save it by hand.
class SearchScreen extends StatefulWidget {
  final double? lat, lng;
  const SearchScreen({super.key, this.lat, this.lng});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _q = TextEditingController();
  Timer? _debounce;
  List<SearchHit> hits = [];
  bool searchingNew = false;
  String? newError;

  List<Place> _mine(AppState s) {
    final q = _q.text.trim().toLowerCase();
    if (q.isEmpty) return [];
    return s.places
        .where(
          (p) =>
              p.name.toLowerCase().contains(q) ||
              p.city.toLowerCase().contains(q) ||
              p.country.toLowerCase().contains(q) ||
              p.typeLabel.toLowerCase().contains(q) ||
              p.note.toLowerCase().contains(q),
        )
        .toList();
  }

  void _changed(String _) {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), _searchNew);
  }

  Future<void> _searchNew() async {
    final q = _q.text.trim();
    if (q.length < 3) {
      setState(() => hits = []);
      return;
    }
    setState(() {
      searchingNew = true;
      newError = null;
    });
    try {
      final r = await context.read<AppState>().api.searchNew(
        q,
        lat: widget.lat,
        lng: widget.lng,
      );
      if (mounted && _q.text.trim() == q) setState(() => hits = r);
    } catch (e) {
      if (mounted) setState(() => newError = friendlyError(e));
    } finally {
      if (mounted) setState(() => searchingNew = false);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final theme = Theme.of(context);
    final mine = _mine(s);
    final q = _q.text.trim();
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 16, 6),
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
                      onSubmitted: (_) => _searchNew(),
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: TextSize.title,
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
                                  _q.clear();
                                  _changed('');
                                },
                              ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 32),
                children: [
                  if (mine.isNotEmpty) ...[
                    const SectionLabel('In your saves'),
                    for (final (i, p) in mine.indexed)
                      FadeSlideIn(
                        key: ValueKey('m${p.id}'),
                        index: i < 6 ? i : 0,
                        child: PlaceTile(
                          place: p,
                          divider: i > 0,
                          onTap: () => showPlaceSheet(context, p.id),
                        ),
                      ),
                  ],
                  if (q.length >= 3) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 22, 20, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Add a new spot',
                              style: display(TextSize.title),
                            ),
                          ),
                          if (searchingNew)
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: brand,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (newError != null)
                      Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(newError!),
                      ),
                    for (final (i, h) in hits.indexed)
                      FadeSlideIn(
                        key: ValueKey('h${h.name}${h.address}'),
                        index: i,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 5, 16, 5),
                          child: Pressable(
                            scale: 0.98,
                            onTap: () async {
                              final p = await guard(
                                context,
                                () => s.saveSearchHit(h),
                              );
                              if (p != null && context.mounted) {
                                Haptics.celebrate();
                                toast(context, 'Saved ${p.name}');
                                showPlaceSheet(context, p.id);
                              }
                            },
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.surface,
                                borderRadius: BorderRadius.circular(22),
                                border: Border.all(
                                  color: theme.colorScheme.outlineVariant
                                      .withValues(alpha: 0.7),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 46,
                                    height: 46,
                                    decoration: BoxDecoration(
                                      color: brand.withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(15),
                                    ),
                                    child: const Icon(
                                      Icons.add_location_alt_rounded,
                                      color: brand,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          h.name,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                            fontSize: TextSize.body,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          h.address,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: theme.hintColor,
                                            fontSize: TextSize.small,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 7,
                                    ),
                                    decoration: BoxDecoration(
                                      color: brandDeep,
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                    child: const Text(
                                      'Save',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w800,
                                        fontSize: TextSize.small,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (!searchingNew && hits.isEmpty && newError == null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                        child: Text(
                          'No matches on the map yet. Try adding the city.',
                          style: TextStyle(color: theme.hintColor),
                        ),
                      ),
                  ],
                  if (q.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 60),
                      child: EmptyState(
                        icon: Icons.search_rounded,
                        title: 'Find a spot',
                        body:
                            'Search what you saved, or look up a new place to add.',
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
