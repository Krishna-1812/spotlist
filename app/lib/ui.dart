import 'dart:math' as math;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_maplibre/flutter_map_maplibre.dart'
    show MapLibreLayer;
import 'package:latlong2/latlong.dart' hide Path;
import 'package:maplibre/maplibre.dart' as ml show MapStyle;

import 'haptics.dart';
import 'map_pins.dart';
import 'map_style.dart';
import 'map_tiles.dart';
import 'models.dart';
import 'photos.dart';
import 'theme.dart';

export 'map_style.dart' show mapAttribution;

/// Spotlist's building blocks: flat panels, flat buttons, type tiles, pins, the map style and entrance motion.

// ------------------------------------------------------------------ map style
/// The base map, drawn by the phone in Spotlist's own colours (see map_style.dart). Tests have no map engine,
/// so there it is just the land colour. When the server names another provider's tiles, those show instead.
Widget spotTiles(BuildContext context, {bool labels = true}) =>
    ValueListenableBuilder<MapTiles?>(
      valueListenable: mapTiles,
      builder: (context, _, _) => _spotTiles(context, labels),
    );

Widget _spotTiles(BuildContext context, bool labels) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  final land = dark ? nightInk.land : dayInk.land;
  if (_inTests) return ColoredBox(color: land, child: const SizedBox.expand());
  final other = tilesFor(dark: dark);
  if (other != null) return providerTiles(context, other);
  return ColoredBox(
    color: land,
    child: MapLibreLayer(
      key: ValueKey('map-$dark-$labels'),
      style: ml.MapStyle.json(mapStyle(dark: dark, labels: labels)),
    ),
  );
}

final _inTests = !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

/// Keep in step with `version:` in pubspec.yaml.
const appVersionLabel = '1.4.1 (9)';

// ------------------------------------------------------------------ press feedback
/// Shrinks a touch while pressed and springs back on release, with a haptic matched to what it does:
/// everything tappable feels physical. [feel] defaults to a light detent; pass Haptics.tap for buttons, or
/// null when the action plays its own (a like's heartbeat). A long press lands with a thud.
class Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;
  final void Function()? feel;

  /// What a screen reader says. Leave it out when the words inside already say it.
  final String? label;
  final bool? selected;
  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = 0.96,
    this.feel = Haptics.select,
    this.label,
    this.selected,
  });

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  void _set(bool v) {
    if (widget.onTap == null && widget.onLongPress == null) return;
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: widget.onTap != null || widget.onLongPress != null ? true : null,
    label: widget.label,
    selected: widget.selected,
    excludeSemantics: widget.label != null,
    onTap: widget.label == null ? null : widget.onTap,
    onLongPress: widget.label == null ? null : widget.onLongPress,
    child: _detector(),
  );

  Widget _detector() => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTapDown: (_) => _set(true),
    onTapUp: (_) => _set(false),
    onTapCancel: () => _set(false),
    onLongPress: widget.onLongPress == null
        ? null
        : () {
            _set(false);
            Haptics.thud();
            widget.onLongPress!();
          },
    onTap: widget.onTap == null
        ? null
        : () {
            widget.feel?.call();
            widget.onTap!();
          },
    child: AnimatedScale(
      scale: _down && !calm(context) ? widget.scale : 1,
      // in fast; out with a little overshoot, like a spring letting go
      duration: Duration(milliseconds: _down ? 90 : 320),
      curve: _down ? Curves.easeOut : Curves.elasticOut,
      child: widget.child,
    ),
  );
}

// ------------------------------------------------------------------ buttons
/// The signature button: a flat mint pill with a soft shadow. Grows with the text size instead of cutting words.
class MainButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool busy;
  final bool expand;
  final double height;
  final Color? color;
  const MainButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.busy = false,
    this.expand = true,
    this.height = 56,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null && !busy;
    final fill = color ?? actionColor(context);
    final fg = inkOn(fill);
    final content = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (busy)
          SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2.4, color: fg),
          )
        else ...[
          if (icon != null) ...[
            Icon(icon, color: fg, size: 20),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: WholeWords(
              child: Text(
                label,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                  height: 1.2,
                  letterSpacing: -0.1,
                ),
              ),
            ),
          ),
        ],
      ],
    );
    return Pressable(
      onTap: enabled ? onTap : null,
      feel: Haptics.tap,
      label: busy ? '$label, working' : label,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 150),
        opacity: enabled || busy ? 1 : 0.45,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          constraints: BoxConstraints(minHeight: height),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(height / 2),
            boxShadow: enabled
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.12),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: content,
        ),
      ),
    );
  }
}

/// A quiet pill button that sits next to a MainButton.
class SoftButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final double height;
  const SoftButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.height = 56,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Pressable(
      onTap: onTap,
      label: label,
      child: Opacity(
        opacity: onTap == null ? 0.45 : 1,
        child: Container(
          constraints: BoxConstraints(minHeight: height),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(height / 2),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 20, color: scheme.onSurface),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: WholeWords(
                  child: Text(
                    label,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15.5,
                      height: 1.2,
                      color: scheme.onSurface,
                    ),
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

/// A round icon button with a caption under it (the place sheet's action row).
class RoundAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;
  final Color? activeColor;
  final Color? idleColor;
  final void Function()? feel;
  const RoundAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.activeColor,
    this.idleColor,
    this.feel = Haptics.tap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = activeColor ?? brand;
    return Pressable(
      onTap: onTap,
      feel: feel,
      label: label,
      selected: active,
      child: SizedBox(
        width: 74,
        child: Column(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutBack,
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: active
                    ? c
                    : (idleColor ?? scheme.surfaceContainerHighest),
                shape: BoxShape.circle,
                boxShadow: active
                    ? [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.14),
                          blurRadius: 14,
                          offset: const Offset(0, 6),
                        ),
                      ]
                    : null,
              ),
              child: _Burst(
                on: active,
                color: c,
                child: Icon(
                  icon,
                  color: active ? Colors.white : scheme.onSurface,
                  size: 24,
                ),
              ),
            ),
            const SizedBox(height: 7),
            WholeWords(
              child: Text(
                label,
                textScaler: MediaQuery.textScalerOf(
                  context,
                ).clamp(maxScaleFactor: 1.35),
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// When [on] turns true: the child pops (squash, then spring) and a ring of [color] bursts out behind it.
class _Burst extends StatefulWidget {
  final bool on;
  final Color color;
  final Widget child;
  const _Burst({required this.on, required this.color, required this.child});

  @override
  State<_Burst> createState() => _BurstState();
}

class _BurstState extends State<_Burst> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
    value: 1,
  );

  @override
  void didUpdateWidget(_Burst old) {
    super.didUpdateWidget(old);
    if (widget.on && !old.on && !calm(context)) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (_, child) {
      final t = _c.value;
      // squash to 0.6 in the first fifth, then an elastic spring back to full size
      final pop = t < 0.18
          ? 1 - 0.4 * (t / 0.18)
          : 0.6 +
                0.4 *
                    Curves.elasticOut.transform(
                      ((t - 0.18) / 0.82).clamp(0.0, 1.0),
                    );
      return Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          if (t < 1)
            IgnorePointer(
              child: CustomPaint(
                size: const Size(24, 24),
                painter: _RingPainter(t, widget.color),
              ),
            ),
          Transform.scale(scale: pop, child: child),
        ],
      );
    },
    child: widget.child,
  );
}

class _RingPainter extends CustomPainter {
  final double t;
  final Color color;
  _RingPainter(this.t, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final e = Curves.easeOutCubic.transform(t);
    final center = size.center(Offset.zero);
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5 * (1 - e) + 0.5
      ..color = color.withValues(alpha: 0.7 * (1 - e));
    canvas.drawCircle(center, 14 + 30 * e, ring);
    // six sparks flying out with the ring
    final spark = Paint()..color = color.withValues(alpha: 1 - e);
    for (var i = 0; i < 6; i++) {
      final a = i * 3.14159 / 3 + 0.3;
      final r = 20 + 26 * e;
      canvas.drawCircle(
        center + Offset.fromDirection(a, r),
        3.2 * (1 - e) + 0.4,
        spark,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.t != t || old.color != color;
}

// ------------------------------------------------------------------ panel
/// A flat, solid card that floats over the map or a page. Nothing shows through it.
class Panel extends StatelessWidget {
  final Widget child;
  final BorderRadius radius;
  final EdgeInsetsGeometry? padding;
  final bool shadow;
  final Color? color;
  const Panel({
    super.key,
    required this.child,
    this.radius = const BorderRadius.all(Radius.circular(24)),
    this.padding,
    this.shadow = true,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return Container(
      padding: padding,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: color ?? theme.colorScheme.surface,
        borderRadius: radius,
        // a hairline keeps the edge crisp on a map of nearly the same colour
        border: Border.all(
          color: dark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.05),
        ),
        boxShadow: shadow
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? 0.35 : 0.10),
                  blurRadius: 20,
                  offset: const Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: child,
    );
  }
}

// ------------------------------------------------------------------ type tile
/// The emoji on a soft tint of its type's colour: used in lists, headers and search.
// Spotlist's signature: every saved place is a postage stamp. Perforated edges, a thin inner frame, flat colour.
// It is the one shape the whole app shares (rows, the place ticket, pins, Ask, the passport in Settings).

/// The outline of a postage stamp: a rectangle with round bites along every edge, one in each corner.
Path stampPath(Size s, {double? bite}) {
  final r = bite ?? stampBite(s);
  return _stampPaths.putIfAbsent((s, r), () {
    // a list and a map reuse a handful of sizes; anything animating through many just starts the store afresh
    if (_stampPaths.length > 60) _stampPaths.clear();
    return _cutStamp(s, r);
  });
}

final _stampPaths = <(Size, double), Path>{};

Path _cutStamp(Size s, double r) {
  final body = Path()..addRect(Offset.zero & s);
  final holes = Path();
  void edge(Offset a, Offset b) {
    final n = math.max(3, ((b - a).distance / (r * 3.4)).round());
    for (var i = 0; i <= n; i++) {
      holes.addOval(
        Rect.fromCircle(center: Offset.lerp(a, b, i / n)!, radius: r),
      );
    }
  }

  edge(Offset.zero, Offset(s.width, 0));
  edge(Offset(0, s.height), Offset(s.width, s.height));
  edge(Offset.zero, Offset(0, s.height));
  edge(Offset(s.width, 0), Offset(s.width, s.height));
  return Path.combine(PathOperation.difference, body, holes);
}

double stampBite(Size s) => (s.shortestSide * 0.05).clamp(1.5, 5.0);

class StampPainter extends CustomPainter {
  final Color fill;
  final Color? frame; // the thin line inside the perforations
  final double elevation; // a neutral drop shadow, for stamps that sit on a map
  const StampPainter({required this.fill, this.frame, this.elevation = 0});

  @override
  void paint(Canvas canvas, Size size) {
    final path = stampPath(size);
    if (elevation > 0) {
      canvas.drawShadow(path, Colors.black, elevation, false);
    }
    canvas.drawPath(path, Paint()..color = fill);
    if (frame != null) {
      final inset = stampBite(size) * 2.3;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(inset),
          const Radius.circular(1.5),
        ),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1
          ..color = frame!,
      );
    }
  }

  @override
  bool shouldRepaint(StampPainter old) =>
      old.fill != fill || old.frame != frame || old.elevation != elevation;
}

/// A white stamp lying on the map: the light comes from the top left and it throws a flat shade, like the buildings
/// and trees around it. With a [point] it is a pin, whose tip is just below the stamp.
class MapStampPainter extends CustomPainter {
  final bool dark, point;
  final double lift; // how far off the paper it is
  final bool ring; // the open one stands in a mint ring
  const MapStampPainter({
    required this.dark,
    this.point = false,
    this.lift = 1,
    this.ring = false,
  });

  static const pointSize = Size(14, 8);

  Path _pin(Size s) {
    final stamp = stampPath(s);
    if (!point) return stamp;
    final x = s.width / 2, bottom = s.height - stampBite(s);
    return Path.combine(
      PathOperation.union,
      stamp,
      Path()
        ..moveTo(x - pointSize.width / 2 - 1.5, bottom)
        ..lineTo(x - pointSize.width / 2, s.height)
        ..lineTo(x, s.height + pointSize.height)
        ..lineTo(x + pointSize.width / 2, s.height)
        ..lineTo(x + pointSize.width / 2 + 1.5, bottom)
        ..close(),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final shade = dark
        ? Colors.black.withValues(alpha: 0.5)
        : ink.withValues(alpha: 0.24);
    if (point) {
      final tip = Offset(size.width / 2, size.height + pointSize.height);
      if (ring) {
        final r = Rect.fromCenter(center: tip, width: 38, height: 17);
        canvas.drawOval(
          r,
          Paint()..color = (dark ? mintNight : brand).withValues(alpha: 0.28),
        );
        canvas.drawOval(
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = dark ? mintNight : brand,
        );
      }
      canvas.drawOval(
        Rect.fromCenter(center: tip, width: 9, height: 4),
        Paint()..color = shade,
      );
    }
    final path = _pin(size);
    canvas.drawPath(
      path.shift(Offset(1.5 * lift, 2 * lift)),
      Paint()..color = shade,
    );
    canvas.drawPath(path, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(MapStampPainter old) =>
      old.dark != dark ||
      old.point != point ||
      old.lift != lift ||
      old.ring != ring;
}

/// A stamp on a map in one plain [color]: a stop of a trip, or with a [point] the pin of a spot being chosen.
class MapStamp extends StatelessWidget {
  final double size;
  final Color color;
  final bool point;
  final double lift, tilt;
  final Widget child;
  const MapStamp({
    super.key,
    required this.size,
    required this.color,
    required this.child,
    this.point = false,
    this.lift = 1,
    this.tilt = 0,
  });

  @override
  Widget build(BuildContext context) {
    final stamp = CustomPaint(
      painter: MapStampPainter(
        dark: Theme.of(context).brightness == Brightness.dark,
        point: point,
        lift: lift,
      ),
      child: SizedBox.square(
        dimension: size,
        child: Padding(
          padding: EdgeInsets.all(size * 0.12),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2),
            ),
            child: Center(child: child),
          ),
        ),
      ),
    );
    if (point) {
      return Padding(
        padding: EdgeInsets.only(bottom: MapStampPainter.pointSize.height),
        child: stamp,
      );
    }
    return tilt == 0
        ? stamp
        : Transform.rotate(angle: tilt * math.pi / 180, child: stamp);
  }
}

/// The film over a map while a sheet about a spot on it is open: light, so the map still shows where it is.
Color mapFilm(BuildContext context) => Colors.black.withValues(
  alpha: Theme.of(context).brightness == Brightness.dark ? 0.4 : 0.18,
);

/// A postage stamp holding [child] (usually an emoji). [tilt] is in degrees: a stamp stuck on by hand.
class Stamp extends StatelessWidget {
  final double size;
  final Color color;
  final Widget child;
  final double tilt;
  final double elevation;
  final Color? frame;
  const Stamp({
    super.key,
    required this.size,
    required this.color,
    required this.child,
    this.tilt = 0,
    this.elevation = 0,
    this.frame,
  });

  /// A stamp for a kind of place: its emoji on the type's colour, framed in paper.
  factory Stamp.type(
    BuildContext context, {
    required String type,
    required String emoji,
    double size = 52,
    double tilt = 0,
    double elevation = 1.5,
  }) {
    return Stamp(
      size: size,
      tilt: tilt,
      elevation: elevation,
      color: stampPaper,
      frame: Colors.transparent,
      child: Padding(
        padding: EdgeInsets.all(size * 0.13),
        child: ColoredBox(
          color: typeColor(type),
          child: Center(
            child: Text(
              emoji,
              textScaler: TextScaler.noScaling,
              style: TextStyle(fontSize: size * 0.4),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final w = CustomPaint(
      painter: StampPainter(
        fill: color,
        elevation: elevation,
        frame:
            frame ??
            (dark
                ? Colors.white.withValues(alpha: 0.16)
                : Colors.black.withValues(alpha: 0.10)),
      ),
      child: SizedBox.square(
        dimension: size,
        child: Center(child: child),
      ),
    );
    return tilt == 0
        ? w
        : Transform.rotate(angle: tilt * math.pi / 180, child: w);
  }
}

/// What a place looks like on its stamp: the cover of the post it came from, or its emoji on its type's colour.
/// Fills whatever holds it.
class PlaceFace extends StatelessWidget {
  final Place place;
  final double emoji; // the emoji's size when there is no picture
  final Color? background;
  const PlaceFace(
    this.place, {
    super.key,
    required this.emoji,
    this.background,
  });

  @override
  Widget build(BuildContext context) {
    final plain = ColoredBox(
      color: background ?? typeColor(place.type),
      child: Center(
        child: Text(
          place.emoji,
          textScaler: TextScaler.noScaling,
          style: TextStyle(fontSize: emoji),
        ),
      ),
    );
    if (place.photo.isEmpty || _inTests) return plain;
    return LayoutBuilder(
      builder: (context, box) {
        final px = box.maxWidth.isFinite
            ? (box.maxWidth * MediaQuery.devicePixelRatioOf(context)).round()
            : 400;
        return Image(
          image: ResizeImage(
            KeptPhoto(place.photo),
            // a few steps rather than every size, so a stamp that grows doesn't load again
            width: ((px / 160).ceil() * 160).clamp(160, 960),
            policy: ResizeImagePolicy.fit,
          ),
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => plain,
          frameBuilder: (_, child, frame, sync) => sync
              ? child
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    plain,
                    AnimatedOpacity(
                      opacity: frame == null ? 0 : 1,
                      duration: const Duration(milliseconds: 260),
                      child: child,
                    ),
                  ],
                ),
        );
      },
    );
  }
}

/// The cover of a saved post. Pictures our server keeps are cached on the phone; anything else loads from the web,
/// and a missing one is a plain mint tile.
class Cover extends StatelessWidget {
  final String url;
  const Cover(this.url, {super.key});

  @override
  Widget build(BuildContext context) {
    final plain = ColoredBox(
      color: brand.withValues(alpha: 0.14),
      child: Center(
        child: Icon(
          Icons.play_arrow_rounded,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
    if (url.isEmpty || _inTests) return plain;
    final own = url.startsWith('/') || url.startsWith(KeptPhoto.base);
    return Stack(
      fit: StackFit.expand,
      children: [
        plain, // until it arrives, and if it never does
        Image(
          image: own
              ? KeptPhoto(
                  url.startsWith('/')
                      ? url
                      : url.substring(KeptPhoto.base.length),
                )
              : NetworkImage(url) as ImageProvider,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ],
    );
  }
}

/// A place as a square stamp, the same everywhere: its picture (or its emoji on the type's colour) framed in paper.
class PlaceStamp extends StatelessWidget {
  final Place place;
  final double size, tilt, elevation;
  const PlaceStamp(
    this.place, {
    super.key,
    this.size = 52,
    this.tilt = 0,
    this.elevation = 1.5, // paper needs a little lift off a white card
  });

  @override
  Widget build(BuildContext context) {
    return Stamp(
      size: size,
      tilt: tilt,
      elevation: elevation,
      color: stampPaper,
      frame: Colors.transparent,
      child: Padding(
        padding: EdgeInsets.all(size * 0.13),
        child: PlaceFace(place, emoji: size * 0.4),
      ),
    );
  }
}

/// The paper every stamp is printed on.
const stampPaper = Color(0xFFFBF8F2);

/// A small, steady tilt for a stamp, picked from an id so it never jiggles between rebuilds.
double stampTilt(int seed, {double max = 5}) =>
    (((seed * 2654435761) & 0xffff) / 0xffff * 2 - 1) * max;

class TypeTile extends StatelessWidget {
  final String type;
  final String emoji;
  final double size;
  const TypeTile({
    super.key,
    required this.type,
    required this.emoji,
    this.size = 52,
  });
  factory TypeTile.of(Place p, {double size = 52}) =>
      TypeTile(type: p.type, emoji: p.emoji, size: size);

  @override
  Widget build(BuildContext context) =>
      Stamp.type(context, type: type, emoji: emoji, size: size);
}

// ------------------------------------------------------------------ ticket
/// The place sheet's header: a ticket in two halves joined by a dashed tear line, with round notches cut
/// into both sides where they meet.
class Ticket extends StatelessWidget {
  final Widget top;
  final Widget bottom;
  final Color? color;
  final double radius;
  final double notch;
  const Ticket({
    super.key,
    required this.top,
    required this.bottom,
    this.color,
    this.radius = 22,
    this.notch = 11,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = color ?? theme.colorScheme.surfaceContainerHighest;
    final dash = theme.brightness == Brightness.dark
        ? Colors.white.withValues(alpha: 0.16)
        : Colors.black.withValues(alpha: 0.14);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipPath(
          clipper: _TicketHalf(top: true, radius: radius, notch: notch),
          child: ColoredBox(color: c, child: top),
        ),
        ClipPath(
          clipper: _TicketHalf(top: false, radius: radius, notch: notch),
          child: ColoredBox(
            color: c,
            child: Column(
              children: [
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: notch + 8),
                  child: CustomPaint(
                    size: const Size(double.infinity, 1.4),
                    painter: _DashPainter(dash),
                  ),
                ),
                bottom,
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _TicketHalf extends CustomClipper<Path> {
  final bool top;
  final double radius, notch;
  _TicketHalf({required this.top, required this.radius, required this.notch});

  @override
  Path getClip(Size s) {
    final r = Radius.circular(radius);
    final body = Path()
      ..addRRect(
        RRect.fromRectAndCorners(
          Offset.zero & s,
          topLeft: top ? r : Radius.zero,
          topRight: top ? r : Radius.zero,
          bottomLeft: top ? Radius.zero : r,
          bottomRight: top ? Radius.zero : r,
        ),
      );
    final y = top ? s.height : 0.0;
    final bites = Path()
      ..addOval(Rect.fromCircle(center: Offset(0, y), radius: notch))
      ..addOval(Rect.fromCircle(center: Offset(s.width, y), radius: notch));
    return Path.combine(PathOperation.difference, body, bites);
  }

  @override
  bool shouldReclip(_TicketHalf old) =>
      old.top != top || old.radius != radius || old.notch != notch;
}

class _DashPainter extends CustomPainter {
  final Color color;
  _DashPainter(this.color);
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..color = color
      ..strokeWidth = s.height
      ..strokeCap = StrokeCap.round;
    for (double x = 0; x < s.width; x += 9) {
      canvas.drawLine(Offset(x, 0), Offset(math.min(x + 4.5, s.width), 0), p);
    }
  }

  @override
  bool shouldRepaint(_DashPainter old) => old.color != color;
}

// ------------------------------------------------------------------ rubber stamp
/// The ink mark pressed onto a place's ticket once you've been: "BEEN HERE" (or "LOVED IT"), slightly
/// crooked, with the date. When [animate] it lands like a real stamp: from big and faint down onto the page.
class RubberStamp extends StatelessWidget {
  final String text;
  final String sub;
  final Color color;
  final bool animate;
  const RubberStamp({
    super.key,
    required this.text,
    this.sub = '',
    required this.color,
    this.animate = false,
  });

  @override
  Widget build(BuildContext context) {
    final mark = Transform.rotate(
      angle: -11 * math.pi / 180,
      child: Container(
        padding: const EdgeInsets.fromLTRB(9, 4, 9, 5),
        decoration: BoxDecoration(
          border: Border.all(color: color, width: 2.2),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              text,
              style: display(
                15,
                weight: FontWeight.w800,
                color: color,
              ).copyWith(letterSpacing: 1.6, height: 1.1),
            ),
            if (sub.isNotEmpty)
              Text(
                sub,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.4,
                  color: color,
                ),
              ),
          ],
        ),
      ),
    );
    if (!animate || calm(context)) return Opacity(opacity: 0.88, child: mark);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 340),
      curve: Curves.easeOutBack,
      builder: (_, t, c) => Opacity(
        opacity: (t * 0.88).clamp(0.0, 0.88),
        child: Transform.scale(scale: 1.9 - 0.9 * t, child: c),
      ),
      child: mark,
    );
  }
}

/// Small caps for labels: "RESTAURANT · BENGALURU".
TextStyle tagStyle(BuildContext context, {Color? color, double size = 11}) =>
    TextStyle(
      fontSize: size,
      fontWeight: FontWeight.w800,
      letterSpacing: size * 0.12,
      color: color ?? Theme.of(context).hintColor,
    );

/// A small rounded label: "☕ Cafe", "1.2 km", "Creator".
class Pill extends StatelessWidget {
  final String text;
  final Color? color;
  final Color? textColor;
  final IconData? icon;
  final bool solid;
  const Pill(
    this.text, {
    super.key,
    this.color,
    this.textColor,
    this.icon,
    this.solid = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.onSurface;
    final fg = textColor ?? (solid ? Colors.white : c);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: solid ? c : c.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ pins
/// A map pin: a bubble in the place's colour with its emoji, a little pointer, and badges for liked and visited.
/// Drops in with a bounce; when selected it grows and shows the name above.
class SpotPin extends StatelessWidget {
  final Place place;
  final bool selected;
  final int index; // for a staggered drop-in
  final bool
  fresh; // just saved: it is stamped onto the map, and mint rings ripple out from it
  final bool drop; // drops in when it first appears
  const SpotPin({
    super.key,
    required this.place,
    this.selected = false,
    this.index = 0,
    this.fresh = false,
    this.drop = true,
  });

  static const double width = 160,
      height = 110; // marker box; the pin's tip sits at the bottom centre

  @override
  Widget build(BuildContext context) {
    final c = typeColor(place.type);
    final photo = place.photo.isNotEmpty;
    final size = selected
        ? 56.0
        : photo
        ? 46.0
        : 42.0;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final delay = (index.clamp(0, 12)) * 40;
    final still = !drop || calm(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: still ? 1 : 0, end: 1),
      duration: Duration(milliseconds: 520 + delay),
      curve: Interval(
        delay / (520 + delay),
        1,
        curve: fresh ? Curves.easeOutBack : Curves.elasticOut,
      ),
      // a new save comes down onto the map like a stamp onto paper; the rest pop up from their point
      builder: (_, t, child) => Transform.scale(
        scale: fresh ? 2.4 - 1.4 * t : t,
        alignment: Alignment.bottomCenter,
        child: fresh
            ? Opacity(opacity: (t * 2).clamp(0.0, 1.0), child: child)
            : child,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            transitionBuilder: (w, a) => FadeTransition(
              opacity: a,
              child: ScaleTransition(
                scale: a,
                alignment: Alignment.bottomCenter,
                child: w,
              ),
            ),
            child: selected
                ? Container(
                    key: const ValueKey('label'),
                    margin: const EdgeInsets.only(bottom: 6),
                    constraints: const BoxConstraints(maxWidth: 156),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: dark ? const Color(0xFF23252D) : Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: [
                        BoxShadow(
                          color: dark
                              ? Colors.black.withValues(alpha: 0.5)
                              : ink.withValues(alpha: 0.24),
                          offset: const Offset(1.5, 2),
                        ),
                      ],
                    ),
                    child: Text(
                      place.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: dark ? Colors.white : ink,
                        letterSpacing: -0.1,
                      ),
                    ),
                  )
                : const SizedBox.shrink(key: ValueKey('none')),
          ),
          AnimatedContainer(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutBack,
            width: size,
            height: size,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                if (fresh) Positioned.fill(child: _Ripple(color: brand)),
                // a white paper stamp with the place's colour inside it
                CustomPaint(
                  painter: MapStampPainter(
                    dark: dark,
                    point: true,
                    lift: selected ? 1.7 : 1,
                    ring: selected,
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(size * 0.13),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: PlaceFace(place, emoji: size * 0.40),
                    ),
                  ),
                ),
                if (photo) // what kind of place, tucked on the corner of its picture
                  Positioned(
                    left: -5,
                    bottom: -3,
                    child: Container(
                      width: 20,
                      height: 20,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 1.6),
                      ),
                      child: Text(
                        place.emoji,
                        textScaler: TextScaler.noScaling,
                        style: const TextStyle(fontSize: 9.5, height: 1.2),
                      ),
                    ),
                  ),
                if (place.visited || place.liked)
                  Positioned(
                    right: -3,
                    top: -3,
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        color: place.visited ? leaf : rose,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                      child: Icon(
                        place.visited
                            ? Icons.check_rounded
                            : Icons.favorite_rounded,
                        size: 10,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          SizedBox.fromSize(size: MapStampPainter.pointSize), // its point
        ],
      ),
    );
  }
}

/// Rings that ripple out from a just-saved pin, three times, then stop.
class _Ripple extends StatefulWidget {
  final Color color;
  const _Ripple({required this.color});
  @override
  State<_Ripple> createState() => _RippleState();
}

class _RippleState extends State<_Ripple> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    await Future.delayed(
      const Duration(milliseconds: 450),
    ); // after the pin has dropped
    for (var i = 0; i < 3 && mounted; i++) {
      await _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: AnimatedBuilder(
      animation: _c,
      builder: (_, _) =>
          CustomPaint(painter: _RipplePainter(_c.value, widget.color)),
    ),
  );
}

class _RipplePainter extends CustomPainter {
  final double t;
  final Color color;
  _RipplePainter(this.t, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (t == 0 || t == 1) return;
    final c = size.center(Offset.zero);
    final base = size.width / 2;
    for (final lag in const [0.0, 0.28]) {
      final u = ((t - lag) / (1 - lag)).clamp(0.0, 1.0);
      if (u == 0) continue;
      final e = Curves.easeOutCubic.transform(u);
      canvas.drawCircle(
        c,
        base + base * 1.6 * e,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3 * (1 - e) + 0.6
          ..color = color.withValues(alpha: 0.75 * (1 - u)),
      );
    }
  }

  @override
  bool shouldRepaint(_RipplePainter old) => old.t != t;
}

/// "You are here": a blue dot with a soft breathing halo.
class MeDot extends StatefulWidget {
  const MeDot({super.key});
  @override
  State<MeDot> createState() => _MeDotState();
}

class _MeDotState extends State<MeDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (calm(context)) {
      _c.value = 0.3;
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (_, _) => Stack(
      alignment: Alignment.center,
      children: [
        Container(
          width: 18 + 30 * _c.value,
          height: 18 + 30 * _c.value,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(
              0xFF2F80ED,
            ).withValues(alpha: 0.28 * (1 - _c.value)),
          ),
        ),
        Container(
          width: 18,
          height: 18,
          decoration: BoxDecoration(
            color: const Color(0xFF2F80ED),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 3),
            boxShadow: const [
              BoxShadow(color: Colors.black26, offset: Offset(1.2, 1.6)),
            ],
          ),
        ),
      ],
    ),
  );
}

// ------------------------------------------------------------------ mini map
/// A small, still map of some places: the hero of the place sheet and the "saved" screen.
class MiniMap extends StatefulWidget {
  final List<Place> places;
  final double height;
  final BorderRadius radius;
  final double zoom;
  const MiniMap({
    super.key,
    required this.places,
    this.height = 180,
    this.radius = const BorderRadius.all(Radius.circular(24)),
    this.zoom = 15,
  });

  @override
  State<MiniMap> createState() => _MiniMapState();
}

class _MiniMapState extends State<MiniMap> {
  final _map = MapController();
  bool _ready = false;

  List<LatLng> get _coords => [
    for (final p in widget.places)
      if (p.hasLocation) LatLng(p.lat!, p.lng!),
  ];

  CameraFit? get _fit => _coords.length > 1
      ? CameraFit.coordinates(
          coordinates: _coords,
          padding: const EdgeInsets.fromLTRB(36, 62, 36, 18),
          maxZoom: widget.zoom,
        )
      : null;

  @override
  void didUpdateWidget(MiniMap old) {
    super.didUpdateWidget(old);
    Set<String> spots(MiniMap m) => {
      for (final p in m.places) '${p.lat},${p.lng}',
    };
    if (setEquals(spots(old), spots(widget))) return;
    // places came or went: frame them all again
    afterFrame(() {
      if (!mounted || !_ready || _coords.isEmpty) return;
      final fit = _fit;
      fit == null ? _map.move(_coords.first, widget.zoom) : _map.fitCamera(fit);
    });
  }

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pts = widget.places.where((p) => p.hasLocation).toList();
    if (pts.isEmpty) {
      _ready = false; // the map goes; the next one starts framed
      return const SizedBox.shrink();
    }
    return ClipRRect(
      borderRadius: widget.radius,
      child: SizedBox(
        height: widget.height,
        child: FlutterMap(
          mapController: _map,
          options: MapOptions(
            initialCenter: _coords.first,
            initialZoom: widget.zoom,
            initialCameraFit: _fit,
            onMapReady: () => _ready = true,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.none,
            ),
          ),
          children: [
            spotTiles(context),
            IgnorePointer(
              child: SpotMarkers(places: pts, onPlace: (_) {}, onPile: (_) {}),
            ),
            const MapCredits(data: false),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ motion
/// Fades and lifts its child into place, a little later for each [index]: lists arrive like a deck being dealt.
class FadeSlideIn extends StatelessWidget {
  final Widget child;
  final int index;
  final double offset;
  const FadeSlideIn({
    super.key,
    required this.child,
    this.index = 0,
    this.offset = 18,
  });

  @override
  Widget build(BuildContext context) {
    if (calm(context)) return child;
    final delay = (index.clamp(0, 10)) * 45;
    final total = 380 + delay;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: total),
      curve: Interval(delay / total, 1, curve: Curves.easeOutCubic),
      builder: (_, t, c) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, (1 - t) * offset),
          child: c,
        ),
      ),
      child: child,
    );
  }
}

/// Bobs its child gently up and down a few times: empty states feel alive rather than broken.
class Floaty extends StatefulWidget {
  final Widget child;
  final double lift;
  const Floaty({super.key, required this.child, this.lift = 6});
  @override
  State<Floaty> createState() => _FloatyState();
}

class _FloatyState extends State<Floaty> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2600),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (calm(context)) {
      _c.value = 0;
    } else if (!_c.isAnimating) {
      _bob();
    }
  }

  /// A few bobs to say hello, then still: nothing keeps moving (or using the battery) for ever.
  Future<void> _bob() async {
    for (var i = 0; i < 3 && mounted; i++) {
      await _c.forward();
      if (mounted) await _c.reverse();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (_, child) {
      final e = Curves.easeInOutSine.transform(_c.value);
      return Transform.translate(
        offset: Offset(0, -widget.lift * e),
        child: Transform.rotate(angle: (e - 0.5) * 0.08, child: child),
      );
    },
    child: widget.child,
  );
}

/// A number that counts to its value, and rolls to each new value: "12 spots" ticks up as places land.
class CountUp extends StatelessWidget {
  final int value;
  final String Function(int) text;
  final TextStyle? style;
  const CountUp({
    super.key,
    required this.value,
    required this.text,
    this.style,
  });

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: value.toDouble()),
    duration: const Duration(milliseconds: 900),
    curve: Curves.easeOutCubic,
    builder: (_, v, _) => Text(text(v.round()), style: style),
  );
}

/// A white paper stamp for a list or a person: the emoji on paper, framed in [ink].
Widget paperStamp(
  String emoji, {
  required double size,
  required Color ink,
  double tilt = 0,
  double elevation = 2,
}) => Stamp(
  size: size,
  color: stampPaper,
  frame: ink.withValues(alpha: 0.55),
  tilt: tilt,
  elevation: elevation,
  child: Text(
    emoji,
    textScaler: TextScaler.noScaling,
    style: TextStyle(fontSize: size * 0.46),
  ),
);

/// Comes down from above and lands with a small squash, like a stamp pressed onto paper.
class Thump extends StatelessWidget {
  final int order;
  final Widget child;
  const Thump({super.key, this.order = 0, required this.child});

  @override
  Widget build(BuildContext context) {
    if (calm(context)) return child;
    final wait = 120 + order * 190, total = wait + 420;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: total),
      builder: (_, v, c) {
        final t = ((v * total - wait) / 420).clamp(0.0, 1.0);
        final down = Curves.easeInCubic.transform((t / 0.55).clamp(0.0, 1.0));
        final settle = t < 0.55 ? 0.0 : (t - 0.55) / 0.45;
        final squash = t < 0.55 ? 0.0 : 0.07 * math.sin(settle * math.pi);
        return Opacity(
          opacity: (t * 4).clamp(0.0, 1.0),
          child: Transform.scale(scale: 2.1 - 1.1 * down - squash, child: c),
        );
      },
      child: child,
    );
  }
}

/// The title of a bar that starts out as a big picture: there once the picture has scrolled away.
class CollapsedTitle extends StatelessWidget {
  final String text;
  const CollapsedTitle(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final s = context
        .dependOnInheritedWidgetOfExactType<FlexibleSpaceBarSettings>();
    final left = s == null ? 0.0 : s.currentExtent - s.minExtent;
    final t = (1 - left / 48).clamp(0.0, 1.0);
    return ExcludeSemantics(
      excluding: t < 0.5,
      child: Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 8 * (1 - t)),
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ whole words
/// Keeps words whole: when the longest word is wider than the room (a narrow phone, large text), the words are
/// drawn a little smaller, so it reads "Directions" and never "Directi" over "ons". Otherwise changes nothing.
class WholeWords extends SingleChildRenderObjectWidget {
  const WholeWords({super.key, required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderWholeWords();
}

class _RenderWholeWords extends RenderProxyBox {
  double _k = 1;
  final _layer = LayerHandle<TransformLayer>();

  double _shrink(double room) {
    if (child == null || !room.isFinite || room <= 0) return 1;
    final widest = child!.getMinIntrinsicWidth(double.infinity);
    return widest <= room ? 1 : math.max(0.36, room / (widest + 1));
  }

  BoxConstraints _inside(BoxConstraints c, double k) => k == 1
      ? c
      : BoxConstraints(
          minWidth: c.minWidth / k,
          maxWidth: c.maxWidth / k,
          minHeight: c.minHeight / k,
          maxHeight: c.maxHeight / k,
        );

  @override
  void performLayout() {
    _k = _shrink(constraints.maxWidth);
    child!.layout(_inside(constraints, _k), parentUsesSize: true);
    size = constraints.constrain(child!.size * _k);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final k = _shrink(constraints.maxWidth);
    return constraints.constrain(
      child!.getDryLayout(_inside(constraints, k)) * k,
    );
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    final k = _shrink(width);
    return child!.getMinIntrinsicHeight(width / k) * k;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    final k = _shrink(width);
    return child!.getMaxIntrinsicHeight(width / k) * k;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final d = child?.getDistanceToActualBaseline(baseline);
    return d == null ? null : d * _k;
  }

  @override
  double? computeDryBaseline(BoxConstraints constraints, TextBaseline b) {
    final k = _shrink(constraints.maxWidth);
    final d = child?.getDryBaseline(_inside(constraints, k), b);
    return d == null ? null : d * k;
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) =>
      transform.scaleByDouble(_k, _k, 1, 1);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(
        transform: Matrix4.diagonal3Values(_k, _k, 1),
        position: position,
        hitTest: (r, at) => super.hitTestChildren(r, position: at),
      );

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_k == 1) {
      _layer.layer = null;
      return super.paint(context, offset);
    }
    _layer.layer = context.pushTransform(
      needsCompositing,
      offset,
      Matrix4.diagonal3Values(_k, _k, 1),
      super.paint,
      oldLayer: _layer.layer,
    );
  }

  @override
  void dispose() {
    _layer.layer = null;
    super.dispose();
  }
}

/// Runs [then] once the screen has settled. It asks for that next frame itself: an app sitting idle draws none, and
/// a link shared into it would wait until someone touched the screen.
void afterFrame(VoidCallback then) {
  final w = WidgetsBinding.instance;
  w.addPostFrameCallback((_) => then());
  w.ensureVisualUpdate();
}

/// A line in a "More" menu: an icon and what it does. The ones that take something away are red.
PopupMenuItem<String> menuItem(
  BuildContext context,
  String value,
  IconData icon,
  String label, {
  bool danger = false,
}) {
  final ink = danger
      ? dangerInk(context)
      : Theme.of(context).colorScheme.onSurface;
  return PopupMenuItem(
    value: value,
    padding: const EdgeInsets.symmetric(horizontal: 18),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 21, color: ink),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              color: ink,
              fontSize: 15.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
}
