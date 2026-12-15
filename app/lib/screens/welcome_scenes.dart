import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme.dart';
import '../ui.dart';

/// The pictures on the welcome pages, drawn in the app's own stamp style: a place being saved and franked,
/// places dropping onto a paper map, and a shared list as a ticket. Each one plays a short entrance when
/// its page comes into view, then keeps a gentle idle motion. With reduced motion they simply appear.
class WelcomeScene extends StatefulWidget {
  /// 0: save from anywhere, 1: one map, 2: plan with friends.
  final int index;
  const WelcomeScene({super.key, required this.index});

  /// Every scene is drawn on this canvas; the page scales it to fit.
  static const size = Size(300, 260);

  @override
  State<WelcomeScene> createState() => _WelcomeSceneState();
}

class _WelcomeSceneState extends State<WelcomeScene>
    with TickerProviderStateMixin {
  late final _intro = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1900),
  );
  late final _idle = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 5),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      _intro.value = 1;
    } else {
      _intro.forward();
      _idle.repeat();
    }
  }

  @override
  void dispose() {
    _intro.dispose();
    _idle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: ExcludeSemantics(
      child: MediaQuery.withNoTextScaling(
        child: SizedBox.fromSize(
          size: WelcomeScene.size,
          child: AnimatedBuilder(
            animation: Listenable.merge([_intro, _idle]),
            builder: (context, _) {
              final a = _intro.value;
              final t = _idle.value * 2 * math.pi;
              return switch (widget.index) {
                0 => _SaveScene(a: a, t: t, phase: _idle.value),
                1 => _MapScene(a: a, t: t, phase: _idle.value),
                _ => _FriendsScene(a: a, t: t, phase: _idle.value),
              };
            },
          ),
        ),
      ),
    ),
  );
}

/// How far through the stretch [from]..[to] of the entrance we are, eased.
double _seg(
  double a,
  double from,
  double to, [
  Curve curve = Curves.easeOutCubic,
]) => curve.transform(((a - from) / (to - from)).clamp(0.0, 1.0));

/// Places [child] with its centre on [c].
Widget _at(Offset c, Widget child) => Positioned(
  left: c.dx - 120,
  top: c.dy - 60,
  width: 240,
  height: 120,
  child: Center(child: child),
);

List<BoxShadow> _lift([double alpha = 0.12]) => [
  BoxShadow(
    color: Colors.black.withValues(alpha: alpha),
    blurRadius: 16,
    offset: const Offset(0, 6),
  ),
];

/// A stamp in a place type's colour with a white icon.
Widget _typeStamp(String type, IconData icon, {double size = 46}) => Stamp(
  size: size,
  color: typeColor(type),
  frame: Colors.white.withValues(alpha: 0.5),
  elevation: 3,
  child: Icon(icon, color: Colors.white, size: size * 0.44),
);

// ------------------------------------------------------------------ 1: save from anywhere

class _SaveScene extends StatelessWidget {
  final double a, t, phase;
  const _SaveScene({required this.a, required this.t, required this.phase});

  static const _tags = [
    // icon, label, colour, centre, tilt (degrees), where it flies in from
    (
      Icons.photo_camera_rounded,
      'Reel',
      'shopping',
      Offset(66, 64),
      -8.0,
      Offset(-50, -24),
    ),
    (
      Icons.play_arrow_rounded,
      'Video',
      'restaurant',
      Offset(244, 190),
      6.0,
      Offset(50, 20),
    ),
    (
      Icons.link_rounded,
      'Maps link',
      'attraction',
      Offset(72, 214),
      4.0,
      Offset(-50, 26),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final surface = theme.colorScheme.surface;
    final fg = theme.colorScheme.onSurface;
    final bob = 3 * math.sin(t);

    final drop = _seg(a, 0.28, 0.72, Curves.easeOutBack);
    final dropFade = _seg(a, 0.28, 0.42, Curves.linear);
    final frank = _seg(a, 0.7, 0.86);
    final frankFade = _seg(a, 0.7, 0.78, Curves.linear);

    Widget tag(int i) {
      final (icon, label, type, c, tilt, from) = _tags[i];
      final e = _seg(a, 0.04 + i * 0.08, 0.42 + i * 0.08);
      final fade = _seg(a, 0.04 + i * 0.08, 0.2 + i * 0.08, Curves.linear);
      return _at(
        c + from * (1 - e) + Offset(0, 5 * math.sin(t + i * 2.1)),
        Opacity(
          opacity: fade,
          child: Transform.rotate(
            angle: (tilt + 2 * math.sin(t + i)) * math.pi / 180,
            child: Container(
              padding: const EdgeInsets.fromLTRB(7, 7, 12, 7),
              decoration: BoxDecoration(
                color: surface,
                borderRadius: BorderRadius.circular(14),
                boxShadow: _lift(),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: typeColor(type),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, size: 17, color: Colors.white),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: fg,
                      letterSpacing: -0.1,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // where links come from; the video sits in front of the stamp, the others behind
        tag(0),
        tag(2),
        // the place, as a big mint stamp, dropped onto the page
        _at(
          Offset(150, 136 + bob - 26 * (1 - drop)),
          Opacity(
            opacity: dropFade,
            child: Transform.scale(
              scale: 1.25 - 0.25 * drop,
              child: Transform.rotate(
                angle: (-4 + 10 * (1 - drop)) * math.pi / 180,
                child: CustomPaint(
                  painter: StampPainter(
                    fill: brand,
                    frame: Colors.white.withValues(alpha: 0.55),
                    elevation: 6,
                  ),
                  child: SizedBox(
                    width: 128,
                    height: 152,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'No. 1',
                            style: display(
                              13,
                              weight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                          const Expanded(
                            child: Icon(
                              Icons.location_on_rounded,
                              color: Colors.white,
                              size: 64,
                            ),
                          ),
                          Text(
                            'SPOTLIST',
                            textAlign: TextAlign.center,
                            style: tagStyle(
                              context,
                              color: Colors.white,
                              size: 10.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        tag(1),
        // the postmark that lands on it: saved today
        Positioned(
          left: 172,
          top: 36 + bob,
          child: Opacity(
            opacity: frankFade * 0.9,
            child: Transform.scale(
              scale: 1.8 - 0.8 * frank,
              alignment: const Alignment(-0.44, 0),
              child: Transform.rotate(
                angle: -12 * math.pi / 180,
                alignment: const Alignment(-0.44, 0),
                child: CustomPaint(
                  size: const Size(128, 72),
                  painter: PostmarkPainter(
                    ink: dark
                        ? Colors.white.withValues(alpha: 0.9)
                        : ink.withValues(alpha: 0.82),
                    date: _today(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  static String _today() {
    const months = [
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
    final d = DateTime.now();
    return '${d.day} ${months[d.month - 1]}';
  }
}

/// A round postmark with a word ("SAVED") and the date or the town, and wavy lines running off to the right.
/// Drawn for a 128 x 72 box.
class PostmarkPainter extends CustomPainter {
  final Color ink;
  final String word, date;
  const PostmarkPainter({
    required this.ink,
    required this.date,
    this.word = 'SAVED',
  });

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(36, size.height / 2);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..color = ink
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(c, 33, line..strokeWidth = 2.4);
    canvas.drawCircle(c, 27, line..strokeWidth = 1.1);

    // a long town ("BENGALURU") is set smaller so it stays inside the ring
    void text(String s, double fontSize, double dy, double spacing) {
      TextPainter set(double size) => TextPainter(
        text: TextSpan(
          text: s,
          style: display(
            size,
            weight: FontWeight.w800,
            color: ink,
            height: 1,
          ).copyWith(letterSpacing: spacing * size / fontSize),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final room = 2 * math.sqrt(27 * 27 - dy * dy) - 9;
      var p = set(fontSize);
      if (p.width > room) {
        final smaller = fontSize * room / p.width;
        p.dispose();
        p = set(smaller);
      }
      p.paint(
        canvas,
        c + Offset(-p.width / 2 + spacing / 2, dy - p.height / 2),
      );
      p.dispose();
    }

    text(word, 11, -3, 0.8);
    text(date, 7.5, 9, 0.8);

    line.strokeWidth = 2.2;
    for (final dy in const [-10.0, 0.0, 10.0]) {
      final y = c.dy + dy;
      final wave = Path()..moveTo(76, y);
      for (double x = 76; x <= size.width; x += 2) {
        wave.lineTo(x, y + 2.6 * math.sin((x - 76) / 16 * 2 * math.pi));
      }
      canvas.drawPath(wave, line);
    }
  }

  @override
  bool shouldRepaint(PostmarkPainter old) =>
      old.ink != ink || old.date != date || old.word != word;
}

// ------------------------------------------------------------------ 2: every place on one map

class _MapScene extends StatelessWidget {
  final double a, t, phase;
  const _MapScene({required this.a, required this.t, required this.phase});

  static const _map = Rect.fromLTWH(14, 14, 272, 200);
  static const _pins = [
    // type, icon, tip of the pin on the map
    ('restaurant', Icons.ramen_dining_rounded, Offset(58, 108)),
    ('nature', Icons.park_rounded, Offset(198, 60)),
    ('bar', Icons.local_bar_rounded, Offset(230, 146)),
    ('cafe', Icons.local_cafe_rounded, Offset(118, 174)),
  ];

  static double _start(int i) => 0.24 + i * 0.12;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final fg = theme.colorScheme.onSurface;
    final show = _seg(a, 0, 0.3);
    final landed = [
      for (var i = 0; i < _pins.length; i++)
        if (a >= _start(i) + 0.1) i,
    ].length;
    final chip = _seg(a, 0.3, 0.5, Curves.easeOutBack);
    final chipFade = _seg(a, 0.3, 0.4, Curves.linear);

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fromRect(
          rect: _map,
          child: Opacity(
            opacity: _seg(a, 0, 0.2, Curves.linear),
            child: Transform.scale(
              scale: 0.94 + 0.06 * show,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: _lift(0.14),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: CustomPaint(
                    size: _map.size,
                    painter: _MapPainter(
                      dark: dark,
                      edge: theme.colorScheme.surface,
                      stops: [for (final p in _pins) p.$3],
                      route: _seg(a, 0.66, 0.95, Curves.easeInOut),
                      march: phase,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        for (var i = 0; i < _pins.length; i++)
          () {
            final (type, icon, tip) = _pins[i];
            final s = _seg(a, _start(i), _start(i) + 0.32, Curves.elasticOut);
            final at = tip + _map.topLeft;
            return Positioned(
              left: at.dx - 19,
              top: at.dy - 45,
              child: Transform.scale(
                scale: s,
                alignment: Alignment.bottomCenter,
                child: _MapPin(type: type, icon: icon),
              ),
            );
          }(),
        // "4 places found", counting up as the pins land
        _at(
          Offset(150, _map.bottom + 4 + 14 * (1 - chip)),
          Opacity(
            opacity: chipFade,
            child: Container(
              padding: const EdgeInsets.fromLTRB(7, 7, 14, 7),
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius: BorderRadius.circular(30),
                boxShadow: _lift(0.16),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 24,
                    height: 24,
                    decoration: const BoxDecoration(
                      color: brandDeep,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.check_rounded,
                      size: 16,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '$landed ${landed == 1 ? 'place' : 'places'} found',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: fg,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The app's map pin, small: a white paper stamp with the type's colour and icon, and a pointer.
class _MapPin extends StatelessWidget {
  final String type;
  final IconData icon;
  const _MapPin({required this.type, required this.icon});

  @override
  Widget build(BuildContext context) {
    final c = typeColor(type);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        CustomPaint(
          painter: const StampPainter(fill: Colors.white, elevation: 3.5),
          child: SizedBox.square(
            dimension: 38,
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: Container(
                decoration: BoxDecoration(
                  color: c,
                  borderRadius: BorderRadius.circular(2),
                ),
                child: Icon(icon, size: 17, color: Colors.white),
              ),
            ),
          ),
        ),
        CustomPaint(size: const Size(12, 7), painter: _TipPainter(c)),
      ],
    );
  }
}

class _TipPainter extends CustomPainter {
  final Color color;
  const _TipPainter(this.color);

  @override
  void paint(Canvas canvas, Size s) {
    canvas.drawPath(
      Path()
        ..moveTo(0, 0)
        ..lineTo(s.width, 0)
        ..lineTo(s.width / 2, s.height)
        ..close(),
      Paint()..color = Colors.white,
    );
    canvas.drawPath(
      Path()
        ..moveTo(2.5, 0)
        ..lineTo(s.width - 2.5, 0)
        ..lineTo(s.width / 2, s.height - 2.6)
        ..close(),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_TipPainter old) => old.color != color;
}

/// A folded paper map: land, a park, a river, roads, the fold lines, and a dashed walk between the pins.
class _MapPainter extends CustomPainter {
  final bool dark;
  final Color edge;
  final List<Offset> stops;
  final double route; // how much of the walk is drawn, 0..1
  final double march; // 0..1, keeps the dashes walking
  const _MapPainter({
    required this.dark,
    required this.edge,
    required this.stops,
    required this.route,
    required this.march,
  });

  @override
  void paint(Canvas canvas, Size s) {
    final land = dark ? const Color(0xFF1E2128) : const Color(0xFFE6F0EA);
    final park = dark ? const Color(0xFF22362C) : const Color(0xFFCBE5D2);
    final tree = dark ? const Color(0xFF2A4436) : const Color(0xFFB5DABF);
    final water = dark ? const Color(0xFF1B2A37) : const Color(0xFFC9E0EE);
    final road = dark ? const Color(0xFF2F333C) : Colors.white;

    canvas.drawRect(Offset.zero & s, Paint()..color = land);

    // park, with a few trees
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(150, 16, 98, 70),
        const Radius.circular(18),
      ),
      Paint()..color = park,
    );
    for (final c in const [
      Offset(168, 34),
      Offset(184, 66),
      Offset(226, 30),
      Offset(232, 70),
    ]) {
      canvas.drawCircle(c, 7, Paint()..color = tree);
    }

    // river
    canvas.drawPath(
      Path()
        ..moveTo(-20, 150)
        ..cubicTo(70, 112, 130, 214, s.width + 20, 168),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 22
        ..color = water,
    );

    // roads: two main ones and two side streets
    final main = Paint()
      ..color = road
      ..strokeWidth = 8
      ..strokeCap = StrokeCap.round;
    final side = Paint()
      ..color = road
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(-10, 78), Offset(s.width + 10, 104), main);
    canvas.drawLine(const Offset(98, -10), Offset(124, s.height + 10), main);
    canvas.drawLine(const Offset(26, -10), const Offset(40, 220), side);
    canvas.drawLine(const Offset(140, 132), Offset(s.width + 10, 124), side);

    // fold lines
    final fold = Paint()
      ..color = (dark ? Colors.white : Colors.black).withValues(alpha: 0.05)
      ..strokeWidth = 1.2;
    for (final x in [s.width / 3, s.width * 2 / 3]) {
      canvas.drawLine(Offset(x, 0), Offset(x, s.height), fold);
    }
    canvas.drawLine(
      Offset(0, s.height / 2),
      Offset(s.width, s.height / 2),
      fold,
    );

    // the walk between the pins, drawn in as they land, then marching
    if (route > 0 && stops.length > 1) {
      final path = Path()..moveTo(stops.first.dx, stops.first.dy);
      for (var i = 1; i < stops.length; i++) {
        final p = stops[i - 1], q = stops[i];
        final d = q - p;
        final bend = (p + q) / 2 + Offset(-d.dy, d.dx) * 0.18;
        path.quadraticBezierTo(bend.dx, bend.dy, q.dx, q.dy);
      }
      final dash = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..color = dark ? brand : brandDeep;
      const on = 7.0, period = 13.0;
      for (final m in path.computeMetrics()) {
        final end = m.length * route;
        for (
          var d = (march * period * 4) % period - period;
          d < end;
          d += period
        ) {
          final a = math.max(0.0, d), b = math.min(end, d + on);
          if (b > a) canvas.drawPath(m.extractPath(a, b), dash);
        }
      }
    }

    // a paper margin round the edge
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & s, const Radius.circular(24)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10
        ..color = edge,
    );
  }

  @override
  bool shouldRepaint(_MapPainter old) =>
      old.route != route ||
      old.march != march ||
      old.dark != dark ||
      old.edge != edge;
}

// ------------------------------------------------------------------ 3: plan it with friends

class _FriendsScene extends StatelessWidget {
  final double a, t, phase;
  const _FriendsScene({required this.a, required this.t, required this.phase});

  static const _ticket = Rect.fromLTWH(38, 24, 224, 200);
  static const _tear = 134.0;
  static const _friends = ['Asha', 'Marco', 'Jun'];
  static const _code = 'K7Q 2M4';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final surface = theme.colorScheme.surface;
    final hint = theme.hintColor;

    final rise = _seg(a, 0, 0.36, Curves.easeOutBack);
    final typed = (_seg(a, 0.52, 0.82, Curves.linear) * _code.length).round();
    final vote = _seg(a, 0.72, 0.88, Curves.easeOutBack);
    final votes = 1 + (_seg(a, 0.8, 0.98, Curves.linear) * 2).round();

    Widget avatar(int i, Widget child, Color color) {
      final s = _seg(a, 0.3 + i * 0.08, 0.5 + i * 0.08, Curves.easeOutBack);
      return Positioned(
        left: i * 24.0,
        child: Transform.scale(
          scale: s,
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: surface, width: 2.5),
            ),
            alignment: Alignment.center,
            child: child,
          ),
        ),
      );
    }

    Widget stuck(Offset c, double tilt, int i, Widget stamp) {
      final s = _seg(a, 0.14 + i * 0.1, 0.44 + i * 0.1, Curves.easeOutBack);
      return _at(
        c + Offset(0, 4 * math.sin(t + i * 2.4)),
        Transform.scale(
          scale: s,
          child: Transform.rotate(
            angle: (tilt + 2 * math.sin(t + i)) * math.pi / 180,
            child: stamp,
          ),
        ),
      );
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // the list as a ticket: what it is and who is in, then the code that lets friends join
        Positioned.fromRect(
          rect: _ticket.shift(Offset(0, 30 * (1 - rise) + 2 * math.sin(t))),
          child: Opacity(
            opacity: _seg(a, 0, 0.2, Curves.linear),
            child: Transform.rotate(
              angle: -3 * math.pi / 180,
              child: CustomPaint(
                painter: _TicketPainter(
                  fill: surface,
                  dash: dark
                      ? Colors.white.withValues(alpha: 0.16)
                      : Colors.black.withValues(alpha: 0.14),
                  tear: _tear,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      height: _tear,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(18, 18, 16, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Stamp(
                                  size: 42,
                                  color: nameColor('Lisbon trip'),
                                  frame: Colors.white.withValues(alpha: 0.5),
                                  child: const Icon(
                                    Icons.flight_takeoff_rounded,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Lisbon trip',
                                        maxLines: 1,
                                        overflow: TextOverflow.fade,
                                        softWrap: false,
                                        style: display(
                                          18,
                                          weight: FontWeight.w800,
                                          color: theme.colorScheme.onSurface,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        '12 places',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                          color: hint,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 18),
                            SizedBox(
                              height: 34,
                              width: 34 + 24.0 * _friends.length,
                              child: Stack(
                                children: [
                                  for (var i = 0; i < _friends.length; i++)
                                    avatar(
                                      i,
                                      Text(
                                        _friends[i][0],
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w800,
                                          fontSize: 14,
                                        ),
                                      ),
                                      nameColor(_friends[i]),
                                    ),
                                  avatar(
                                    _friends.length,
                                    const Icon(
                                      Icons.add_rounded,
                                      color: Colors.white,
                                      size: 18,
                                    ),
                                    brand,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(18, 4, 14, 4),
                        child: Row(
                          children: [
                            Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'JOIN CODE',
                                  style: tagStyle(context, size: 9.5),
                                ),
                                const SizedBox(height: 2),
                                Text.rich(
                                  TextSpan(
                                    children: [
                                      TextSpan(text: _code.substring(0, typed)),
                                      TextSpan(
                                        text: _code.substring(typed),
                                        style: const TextStyle(
                                          color: Colors.transparent,
                                        ),
                                      ),
                                    ],
                                  ),
                                  style: display(
                                    20,
                                    weight: FontWeight.w800,
                                    color: theme.colorScheme.onSurface,
                                  ).copyWith(letterSpacing: 2),
                                ),
                              ],
                            ),
                            const Spacer(),
                            Container(
                              width: 36,
                              height: 36,
                              decoration: const BoxDecoration(
                                color: brandDeep,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.ios_share_rounded,
                                color: Colors.white,
                                size: 18,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        // places stuck on its edges
        stuck(
          const Offset(30, 104),
          -10,
          0,
          _typeStamp('restaurant', Icons.restaurant_rounded),
        ),
        stuck(
          const Offset(272, 126),
          9,
          1,
          _typeStamp('accommodation', Icons.hotel_rounded, size: 44),
        ),
        // a friend's vote on the list
        _at(
          Offset(238, 22 + 3 * math.sin(t + 1)),
          Opacity(
            opacity: vote.clamp(0.0, 1.0),
            child: Transform.scale(
              scale: vote,
              child: Container(
                padding: const EdgeInsets.fromLTRB(9, 6, 11, 6),
                decoration: BoxDecoration(
                  color: surface,
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: _lift(0.16),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.favorite_rounded, color: rose, size: 16),
                    const SizedBox(width: 5),
                    Text(
                      '$votes',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// A ticket: a rounded card with a notch cut into each side at the tear line, and the dashed tear.
class _TicketPainter extends CustomPainter {
  final Color fill, dash;
  final double tear;
  const _TicketPainter({
    required this.fill,
    required this.dash,
    required this.tear,
  });

  @override
  void paint(Canvas canvas, Size s) {
    final body = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & s, const Radius.circular(22)),
      );
    final notches = Path()
      ..addOval(Rect.fromCircle(center: Offset(0, tear), radius: 11))
      ..addOval(Rect.fromCircle(center: Offset(s.width, tear), radius: 11));
    final shape = Path.combine(PathOperation.difference, body, notches);
    canvas.drawShadow(shape, Colors.black, 6, false);
    canvas.drawPath(shape, Paint()..color = fill);
    final p = Paint()
      ..color = dash
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    for (double x = 20; x < s.width - 20; x += 9) {
      canvas.drawLine(
        Offset(x, tear),
        Offset(math.min(x + 4.5, s.width - 20), tear),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(_TicketPainter old) =>
      old.fill != fill || old.dash != dash || old.tear != tear;
}
