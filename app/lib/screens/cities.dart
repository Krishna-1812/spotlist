import 'package:flutter/material.dart';

import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

/// Where the city picker sent the map: near you, everywhere (no city), or one city.
class CityPick {
  final String? city, country;
  final bool near;
  const CityPick({this.city, this.country, this.near = false});
}

/// "Your cities": every city with saves, grouped by country, plus everywhere and near you.
class CitySheet extends StatelessWidget {
  final List<CountryGroup> countries;
  final int total, near;
  final String? current;
  const CitySheet({
    required this.countries,
    required this.total,
    required this.near,
    this.current,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    String real(String s) => s == 'Unknown' ? '' : s;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Your cities', style: display(TextSize.heading)),
                  const SizedBox(height: 4),
                  Text(
                    'Pick where the map goes',
                    style: TextStyle(
                      color: theme.hintColor,
                      fontWeight: FontWeight.w600,
                      fontSize: TextSize.body,
                    ),
                  ),
                ],
              ),
            ),
            _CityGroup(
              children: [
                if (near > 0)
                  _CityRow(
                    icon: Icons.near_me_rounded,
                    title: 'Near you',
                    count: near,
                    onTap: () =>
                        Navigator.pop(context, const CityPick(near: true)),
                  ),
                _CityRow(
                  icon: Icons.public_rounded,
                  title: 'Everywhere',
                  count: total,
                  current: current == 'Everywhere',
                  onTap: () => Navigator.pop(context, const CityPick()),
                ),
              ],
            ),
            for (final c in countries) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
                child: Row(
                  children: [
                    Text(c.flag, style: const TextStyle(fontSize: 14)),
                    const SizedBox(width: 8),
                    Text(
                      (real(c.country).isEmpty ? 'Somewhere' : c.country)
                          .toUpperCase(),
                      style: tagStyle(context, size: TextSize.tiny),
                    ),
                  ],
                ),
              ),
              _CityGroup(
                children: [
                  for (final city in c.cities)
                    _CityRow(
                      title: real(city.city).isEmpty
                          ? 'Elsewhere in ${real(c.country).isEmpty ? 'the world' : c.country}'
                          : city.city,
                      count: city.count,
                      current: current == city.city,
                      onTap: () => Navigator.pop(
                        context,
                        CityPick(
                          city: real(city.city),
                          country: real(c.country),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _CityGroup extends StatelessWidget {
  final List<Widget> children;
  const _CityGroup({required this.children});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.55,
        ),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        children: [
          for (final (i, c) in children.indexed) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                indent: 18,
                endIndent: 18,
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.8),
              ),
            c,
          ],
        ],
      ),
    );
  }
}

class _CityRow extends StatelessWidget {
  final IconData? icon;
  final String title;
  final int count;
  final bool current;
  final VoidCallback onTap;
  const _CityRow({
    this.icon,
    required this.title,
    required this.count,
    this.current = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final mint = dark ? const Color(0xFF5BE0B5) : brandDeep;
    return Pressable(
      scale: 0.985,
      onTap: onTap,
      child: SizedBox(
        height: 58,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 20, color: mint),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: TextSize.title,
                    color: current ? mint : null,
                  ),
                ),
              ),
              if (current) ...[
                Icon(Icons.check_rounded, size: 20, color: mint),
                const SizedBox(width: 10),
              ],
              Text(
                '$count',
                style: display(TextSize.title, color: theme.hintColor),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Asks which of your cities to show. [current] marks the one in view.
Future<CityPick?> pickCity(
  BuildContext context,
  AppState s, {
  String? current,
}) => showModalBottomSheet<CityPick>(
  context: context,
  isScrollControlled: true,
  builder: (_) => CitySheet(
    countries: s.countries,
    total: s.places.length,
    near: s.nearbyNow.length,
    current: current,
  ),
);

/// The saves a pick stands for.
List<Place> placesFor(AppState s, CityPick pick) => switch (pick) {
  CityPick(near: true) => s.nearbyNow,
  CityPick(city: null) => s.places,
  CityPick(:final city?, :final country) => [
    for (final p in s.places)
      if (p.city == city && p.country == country) p,
  ],
};
