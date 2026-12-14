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

/// A saved place as a card: its type tile, name, where it is, and how far.
class PlaceTile extends StatelessWidget {
  final Place place;
  final VoidCallback? onTap;
  final Widget? trailing;
  final EdgeInsets margin;
  const PlaceTile({
    super.key,
    required this.place,
    this.onTap,
    this.trailing,
    this.margin = const EdgeInsets.fromLTRB(16, 5, 16, 5),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final sub = [
      place.typeLabel,
      if (place.where.isNotEmpty) place.where,
    ].join(' · ');
    return Padding(
      padding: margin,
      child: Pressable(
        onTap: onTap,
        scale: 0.975,
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: theme.colorScheme.outlineVariant.withValues(
                alpha: dark ? 0.8 : 0.7,
              ),
            ),
            boxShadow: dark
                ? null
                : [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.05),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
          ),
          child: Row(
            children: [
              // a stamp, stuck on slightly crooked (the same way every time)
              Stamp.type(
                context,
                type: place.type,
                emoji: place.emoji,
                size: 50,
                tilt: stampTilt(place.id, max: 4),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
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
                              fontSize: 15.5,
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
                    const SizedBox(height: 4),
                    Text(
                      sub.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tagStyle(context, size: 10.5),
                    ),
                  ],
                ),
              ),
              if (place.distanceM != null) ...[
                const SizedBox(width: 8),
                Text(
                  fmtDistance(place.distanceM!),
                  style: display(
                    15,
                    weight: FontWeight.w700,
                    color: theme.hintColor,
                  ),
                ),
              ],
              if (trailing != null)
                trailing!
              else if (onTap != null && place.distanceM == null)
                Icon(
                  Icons.chevron_right_rounded,
                  color: theme.hintColor.withValues(alpha: 0.6),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  final String emoji, title, body;
  final Widget? action;
  const EmptyState({
    super.key,
    required this.emoji,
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
        Container(
          width: 84,
          height: 84,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: brand.withValues(alpha: 0.13),
          ),
          alignment: Alignment.center,
          child: Floaty(
            child: Text(emoji, style: const TextStyle(fontSize: 38)),
          ),
        ),
        const SizedBox(height: 16),
        Text(title, textAlign: TextAlign.center, style: display(22)),
        const SizedBox(height: 8),
        Text(
          body,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Theme.of(context).hintColor,
            fontSize: 14.5,
            height: 1.45,
          ),
        ),
        if (action != null) ...[const SizedBox(height: 20), action!],
      ],
    ),
  );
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
        18,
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
                    fontSize: 13.5,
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
                            fontSize: 11,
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
                            fontSize: 13,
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
                            color: brand,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            'Creator',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 10.5,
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
                    style: const TextStyle(fontSize: 14.5, height: 1.42),
                  ),
                ],
              ),
            ),
          ],
          if (e.note.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(e.note, style: const TextStyle(fontSize: 13.5, height: 1.35)),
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
                          fontSize: 13,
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
                    style: TextStyle(fontSize: 12.5, color: muted),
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
