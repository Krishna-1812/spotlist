import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'haptics.dart';
import 'models.dart';
import 'theme.dart';
import 'ui.dart';

void toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));
}

/// Run an API call and show its error as a toast instead of crashing.
Future<T?> guard<T>(BuildContext context, Future<T> Function() fn) async {
  try {
    return await fn();
  } on ApiException catch (e) {
    Haptics.error();
    if (context.mounted) toast(context, e.message);
  } catch (e) {
    Haptics.error();
    if (context.mounted) toast(context, friendlyError(e));
  }
  return null;
}

/// Opens a link. Other apps' links (Instagram, Maps) go to those apps; our own pages pass
/// [inApp] so they slide up inside Spotlist and the person never loses their place.
Future<void> openUrl(
  BuildContext context,
  String url, {
  bool inApp = false,
}) async {
  final ok = await launchUrl(
    Uri.parse(url),
    mode: inApp ? LaunchMode.inAppBrowserView : LaunchMode.externalApplication,
  );
  if (!ok) Haptics.error();
  if (!ok && context.mounted) toast(context, "Couldn't open that link");
}

/// Opens the place in Google Maps (app if installed, else web).
String mapsLinkFor(Place p) {
  final where = p.address.isNotEmpty ? p.address : p.where;
  return 'https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent('${p.name}, $where')}';
}

/// A saved place as a list row: its stamp, its name, and the line that brings back why it was saved (who
/// posted it and what to try there). Plain rows, no cards and no chevrons: the whole row is the button.
class PlaceTile extends StatelessWidget {
  final Place place;
  final VoidCallback? onTap;
  final Widget? trailing;
  final EdgeInsets padding;

  /// Metres away, when known (else the place's own distance, if it has one).
  final int? distance;

  /// A hairline above the row, for every row of a list but the first.
  final bool divider;
  const PlaceTile({
    super.key,
    required this.place,
    this.onTap,
    this.trailing,
    this.padding = const EdgeInsets.fromLTRB(20, 10, 16, 10),
    this.distance,
    this.divider = false,
  });

  static const double _stamp = 46;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final metres = distance ?? place.distanceM;
    final row = Padding(
      padding: padding,
      child: Row(
        children: [
          // a stamp, stuck on slightly crooked (the same way every time)
          Stamp.type(
            context,
            type: place.type,
            size: _stamp,
            tilt: stampTilt(place.id, max: 4),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        place.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: TextSize.title,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                    if (place.liked)
                      const Padding(
                        padding: EdgeInsets.only(left: 6),
                        child: Icon(
                          Icons.favorite_rounded,
                          size: 15,
                          color: rose,
                        ),
                      ),
                    if (place.visited)
                      const Padding(
                        padding: EdgeInsets.only(left: 4),
                        child: Icon(
                          Icons.check_circle_rounded,
                          size: 15,
                          color: leaf,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    if (place.note.isEmpty &&
                        place.fromVideo &&
                        place.sourceAuthor.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Icon(
                          Icons.play_circle_rounded,
                          size: 14,
                          color: theme.hintColor,
                        ),
                      ),
                    Flexible(
                      child: Text(
                        place.memory,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: theme.hintColor,
                          fontWeight: FontWeight.w600,
                          fontSize: TextSize.small,
                          height: 1.25,
                          fontStyle: place.note.isNotEmpty
                              ? FontStyle.italic
                              : FontStyle.normal,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 10),
            trailing!,
          ] else if (metres != null) ...[
            const SizedBox(width: 10),
            Text(
              fmtDistance(metres),
              style: display(
                TextSize.body,
                weight: FontWeight.w700,
                color: theme.hintColor,
              ),
            ),
          ],
        ],
      ),
    );
    return Pressable(
      onTap: onTap,
      scale: 0.985,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (divider)
            Padding(
              padding: EdgeInsets.only(left: padding.left + _stamp + 14),
              child: Container(
                height: 1,
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.75),
              ),
            ),
          row,
        ],
      ),
    );
  }
}

/// A small heading over a group of saves: "NEAR YOU", "LISBON · 6".
class ListLabel extends StatelessWidget {
  final String text;
  const ListLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
    child: Text(
      text.toUpperCase(),
      style: tagStyle(context, size: TextSize.tiny),
    ),
  );
}

/// A page with nothing on it yet: a stamp with an icon, what this place is for, and the way to start.
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title, body;
  final Widget? action;
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    this.action,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 26, 32, 26),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Floaty(child: _EmptyStamp(icon: icon)),
        const SizedBox(height: 16),
        Text(
          title,
          textAlign: TextAlign.center,
          style: display(TextSize.heading),
        ),
        const SizedBox(height: 8),
        Text(
          body,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Theme.of(context).hintColor,
            fontSize: TextSize.body,
            height: 1.45,
          ),
        ),
        if (action != null) ...[const SizedBox(height: 20), action!],
      ],
    ),
  );
}

class _EmptyStamp extends StatelessWidget {
  final IconData icon;
  const _EmptyStamp({required this.icon});
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final deep = dark ? brand : brandDeep;
    return Stamp(
      size: 76,
      tilt: -4,
      color: Color.alphaBlend(
        brand.withValues(alpha: dark ? 0.22 : 0.13),
        theme.colorScheme.surface,
      ),
      frame: deep.withValues(alpha: 0.35),
      child: Icon(icon, size: 34, color: deep),
    );
  }
}

class SectionLabel extends StatelessWidget {
  final String text;
  final EdgeInsets padding;
  const SectionLabel(
    this.text, {
    super.key,
    this.padding = const EdgeInsets.fromLTRB(20, 22, 20, 8),
  });
  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: Text(
      text,
      style: display(
        TextSize.title,
        weight: FontWeight.w700,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    ),
  );
}

/// Shows where a place came from when we had to dig for it: the comment, quoted, or the web page.
class EvidenceCard extends StatelessWidget {
  final Evidence evidence;
  final EdgeInsets margin;
  const EvidenceCard({
    super.key,
    required this.evidence,
    this.margin = const EdgeInsets.fromLTRB(20, 0, 20, 8),
  });

  @override
  Widget build(BuildContext context) {
    final e = evidence;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final accent = e.via == 'web' ? const Color(0xFF3B82F6) : brand;
    final muted = theme.hintColor;
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: accent.withValues(alpha: dark ? 0.12 : 0.06),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: accent.withValues(alpha: 0.20)),
      ),
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                e.via == 'web' ? Icons.travel_explore : Icons.forum_rounded,
                size: 18,
                color: accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  e.headline,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: TextSize.small,
                    color: dark ? Colors.white : accent,
                  ),
                ),
              ),
            ],
          ),
          if (e.quote.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(4),
                  topRight: Radius.circular(18),
                  bottomLeft: Radius.circular(18),
                  bottomRight: Radius.circular(18),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: dark ? 0.2 : 0.05),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: nameColor(e.author),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          e.author.isEmpty ? '?' : e.author[0].toUpperCase(),
                          style: const TextStyle(
                            fontSize: TextSize.tiny,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '@${e.author}',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: TextSize.small,
                          ),
                        ),
                      ),
                      if (e.isCreator) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: brandDeep,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            'Creator',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: TextSize.tiny,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    e.quote,
                    style: const TextStyle(
                      fontSize: TextSize.body,
                      height: 1.42,
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (e.note.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              e.note,
              style: const TextStyle(fontSize: TextSize.small, height: 1.35),
            ),
          ],
          if (e.url.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: InkWell(
                onTap: () => openUrl(context, e.url),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.open_in_new, size: 14, color: accent),
                      const SizedBox(width: 4),
                      Text(
                        'See the source',
                        style: TextStyle(
                          color: accent,
                          fontWeight: FontWeight.w600,
                          fontSize: TextSize.small,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (e.approximate) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, size: 15, color: muted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    e.pinnedAt.isEmpty || e.pinnedAt.length > 60
                        ? "Pinned from the address given. The place itself isn't on the map yet."
                        : "Pinned by ${e.pinnedAt}, from the address given. The place itself isn't on the map yet.",
                    style: TextStyle(fontSize: TextSize.small, color: muted),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
