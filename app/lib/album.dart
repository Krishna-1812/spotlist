import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'models.dart';
import 'theme.dart';
import 'ui.dart';

/// Your saves as a page of a stamp album: tall stamps with their picture, name and town, and a postmark across
/// the ones you've been to.
class AlbumStamp extends StatelessWidget {
  final Place place;
  final VoidCallback? onTap;
  const AlbumStamp({super.key, required this.place, this.onTap});

  /// How tall a stamp of this width is, leaving room for the words at the reader's text size.
  static double heightFor(BuildContext context, double width) =>
      width * 0.86 + 20 + wordsRoom(context, 41);

  @override
  Widget build(BuildContext context) {
    final p = place;
    final been = p.visited;
    // sorted by distance, how far says more than which city
    final where = p.distanceM != null
        ? '${fmtDistance(p.distanceM!)} away'
        : p.city.isNotEmpty
        ? p.city
        : p.country;
    return Pressable(
      onTap: onTap,
      label: [
        p.name,
        p.line,
        if (p.liked) 'liked',
        if (been) 'been',
      ].join(', '),
      child: Transform.rotate(
        angle: stampTilt(p.id, max: 1.6) * math.pi / 180,
        child: CustomPaint(
          painter: const StampPainter(fill: stampPaper, elevation: 2.5),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(9, 9, 9, 7),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Stack(
                    clipBehavior: Clip.none,
                    fit: StackFit.expand,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: PlaceFace(p, emoji: 40),
                      ),
                      if (p.photo.isNotEmpty)
                        Positioned(
                          left: 5,
                          top: 5,
                          child: _Dot(
                            color: typeColor(p.type),
                            child: Text(
                              p.emoji,
                              textScaler: TextScaler.noScaling,
                              style: const TextStyle(fontSize: 10, height: 1.2),
                            ),
                          ),
                        ),
                      if (p.liked)
                        const Positioned(
                          right: 5,
                          top: 5,
                          child: _Dot(
                            color: rose,
                            child: Icon(
                              Icons.favorite_rounded,
                              size: 11,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      if (been)
                        Positioned(
                          right: -4,
                          bottom: -8,
                          child: Postmark(
                            word: switch (p.verdict) {
                              'loved' => 'LOVED',
                              'meh' => 'MEH',
                              _ => 'BEEN',
                            },
                            at: p.visitedAt,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  p.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: ink,
                    fontSize: 12.5,
                    height: 1.25,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                  ),
                ),
                Text(
                  (where.isEmpty ? p.typeLabel : where).toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF6B6660),
                    fontSize: 8.8,
                    height: 1.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.9,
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

class _Dot extends StatelessWidget {
  final Color color;
  final Widget child;
  const _Dot({required this.color, required this.child});
  @override
  Widget build(BuildContext context) => Container(
    width: 21,
    height: 21,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: stampPaper, width: 1.6),
    ),
    child: child,
  );
}

/// The round postmark a post office leaves across a stamp, with the word and the month in the middle.
class Postmark extends StatelessWidget {
  final String word;
  final double? at; // epoch seconds
  final double size;
  final Color color;

  /// Paper behind the words, for a mark that lies on a picture. Off for one inked straight onto a page.
  final bool paper;
  const Postmark({
    super.key,
    required this.word,
    this.at,
    this.size = 46,
    this.color = const Color(0xFF14523F),
    this.paper = true,
  });

  static const _months = [
    'JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', //
    'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC',
  ];

  @override
  Widget build(BuildContext context) {
    final d = at == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch((at! * 1000).round());
    return Transform.rotate(
      angle: -13 * math.pi / 180,
      child: CustomPaint(
        painter: _PostmarkPainter(color, paper),
        child: SizedBox.square(
          dimension: size,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  word,
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    color: color,
                    fontSize: size * 0.2,
                    height: 1.1,
                    letterSpacing: 0.4,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (d != null)
                  Text(
                    "${_months[d.month - 1]} '${'${d.year}'.substring(2)}",
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                      color: color,
                      fontSize: size * 0.145,
                      height: 1.2,
                      fontWeight: FontWeight.w800,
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

class _PostmarkPainter extends CustomPainter {
  final Color color;
  final bool paper;
  _PostmarkPainter(this.color, this.paper);

  @override
  void paint(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    final r = s.width / 2;
    // thin paper behind the words, so they read on any picture
    if (paper) {
      canvas.drawCircle(
        c,
        r,
        Paint()..color = stampPaper.withValues(alpha: 0.9),
      );
    }
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = color;
    canvas.drawCircle(c, r - 0.8, line);
    canvas.drawCircle(c, r * 0.8, line..strokeWidth = 0.8);
    // the wavy cancel lines trailing off to the left
    for (var i = -1; i <= 1; i++) {
      final y = c.dy + i * r * 0.42;
      final edge = c.dx - math.sqrt(r * r - math.pow(y - c.dy, 2));
      final p = Path()..moveTo(edge - 1, y);
      for (var x = 0.0; x < r * 0.9; x += 2) {
        p.lineTo(edge - 1 - x, y + math.sin(x / (r * 0.14)) * r * 0.07);
      }
      canvas.drawPath(
        p,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..strokeCap = StrokeCap.round
          ..color = color.withValues(alpha: 0.85),
      );
    }
  }

  @override
  bool shouldRepaint(_PostmarkPainter old) =>
      old.color != color || old.paper != paper;
}

/// A page of empty stamp outlines while the first load is on its way.
class AlbumGhost extends StatelessWidget {
  final int count;
  const AlbumGhost({super.key, this.count = 6});
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme.surfaceContainerHighest;
    return LayoutBuilder(
      builder: (context, box) {
        final w = (box.maxWidth - 32 - 20) / 3;
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Wrap(
            spacing: 10,
            runSpacing: 14,
            children: [
              for (var i = 0; i < count; i++)
                FadeSlideIn(
                  index: i,
                  child: CustomPaint(
                    painter: StampPainter(fill: c),
                    size: Size(w, AlbumStamp.heightFor(context, w)),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
