import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart' hide Path;

import 'haptics.dart';
import 'models.dart';
import 'theme.dart';

/// Spotlist's building blocks: glass, flat buttons, type tiles, pins, the map style and entrance motion.

// ------------------------------------------------------------------ map style
// Colour matrices (4x5, row-major) to restyle the standard OpenStreetMap tiles: no key needed, and the busy default
// palette becomes a calm backdrop that lets the pins carry the colour.
List<double> _saturate(double s) {
  const lr = 0.2126, lg = 0.7152, lb = 0.0722;
  final i = 1 - s;
  return [
    lr * i + s, lg * i, lb * i, 0, 0, //
    lr * i, lg * i + s, lb * i, 0, 0, //
    lr * i, lg * i, lb * i + s, 0, 0, //
    0, 0, 0, 1, 0,
  ];
}

/// [second] applied after [first].
List<double> _then(List<double> first, List<double> second) {
  double a(List<double> m, int r, int c) => m[r * 5 + c];
  final out = List<double>.filled(20, 0);
  for (var r = 0; r < 4; r++) {
    for (var c = 0; c < 5; c++) {
      var v = 0.0;
      for (var k = 0; k < 4; k++) {
        v += a(second, r, k) * a(first, k, c);
      }
      if (c == 4) v += a(second, r, 4);
      out[r * 5 + c] = v;
    }
  }
  return out;
}

List<double> _scaleShift(double scale, double r, double g, double b) => [
  scale, 0, 0, 0, r, //
  0, scale, 0, 0, g, //
  0, 0, scale, 0, b, //
  0, 0, 0, 1, 0,
];

const _invert = <double>[
  -1, 0, 0, 0, 255, //
  0, -1, 0, 0, 255, //
  0, 0, -1, 0, 255, //
  0, 0, 0, 1, 0,
];

// Day: quiet, nearly grey roads on a faint mint, so the stamps carry the colour. Night: inverted to deep ink with
// a cool teal tint, labels light.
final _dayTiles = ColorFilter.matrix(
  _then(_saturate(0.3), _scaleShift(0.88, 18, 32, 27)),
);
final _nightTiles = ColorFilter.matrix(
  _then(_then(_saturate(0.25), _invert), _scaleShift(0.78, 4, 12, 13)),
);

bool _ownColours(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? mapStyle.value.styledDark
    : mapStyle.value.styled;

/// What a map shows while its tiles load: the land colour the recoloured tiles have, so a slow connection shows
/// calm, empty land rather than a grid. A provider's own style gets the page colour instead.
Color mapLand(BuildContext context) {
  if (_ownColours(context)) return Theme.of(context).scaffoldBackgroundColor;
  return Theme.of(context).brightness == Brightness.dark
      ? const Color(0xFF10181B)
      : const Color(0xFFE5F2EC);
}

/// The base map, from the tiles the server names ([mapStyle]). OpenStreetMap's own tiles (no key; fine for light
/// use, not for a busy public app) are restyled to Spotlist's palette with one colour filter over the layer; a
/// provider's own style is shown as it is.
Widget spotTiles(BuildContext context) => ValueListenableBuilder<MapStyle>(
  valueListenable: mapStyle,
  builder: (context, style, _) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final url = dark ? style.darkUrl : style.url;
    final layer = TileLayer(
      key: ValueKey(
        'tiles-$dark-$url',
      ), // reload every tile when the theme or the tiles change
      urlTemplate: url,
      userAgentPackageName: 'app.spotlist.spotlist',
      // sharp tiles on sharp screens, where the provider has them ({r} in its URL)
      retinaMode: url.contains('{r}') && RetinaMode.isHighDensity(context),
      // Fading tiles in never finished on a cold start (a grey grid until the map was touched); show them at once.
      tileDisplay: const TileDisplay.instantaneous(),
    );
    if (dark ? style.styledDark : style.styled) return layer;
    return ColorFiltered(
      colorFilter: dark ? _nightTiles : _dayTiles,
      child: layer,
    );
  },
);

/// The credit the map's tiles ask for, shown on every map.
String get mapAttribution => mapStyle.value.attribution;

/// Google Maps' own logo, which Google's terms ask for on every map drawn from its tiles: unaltered, 16 to 19
/// points high, the outlined version on a map, read out as "Google Maps". Keep 10 points clear of it on the left,
/// right and top, and 5 below.
class GoogleMapsLogo extends StatelessWidget {
  final double height;
  const GoogleMapsLogo({super.key, this.height = 16});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      label: 'Google Maps',
      image: true,
      excludeSemantics: true,
      child: Image.asset(
        dark
            ? 'assets/google/maps_logo_dark.png'
            : 'assets/google/maps_logo_light.png',
        height: height.clamp(16, 19),
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        excludeFromSemantics: true,
      ),
    );
  }
}

/// The data credit for the map in view. Google's changes with what the map shows ("Map data ©2026 Google"), so
/// it is asked of Google once the map settles; any other provider's is fixed.
class MapCreditFeed extends ValueNotifier<String> {
  MapCreditFeed() : super(mapStyle.value.attribution) {
    mapStyle.addListener(_restyled);
  }

  static final _known =
      <String, String>{}; // the same view's credit, asked once per launch
  Timer? _wait;
  MapCamera? _camera;
  bool _dark = false, _gone = false;
  String _asking = '';

  /// The map moved, or opened. [dark] is the theme it's drawn in (Google's dark map has a session of its own).
  void look(MapCamera camera, {required bool dark}) {
    _camera = camera;
    _dark = dark;
    final style = mapStyle.value;
    final base = dark ? style.viewportDark : style.viewport;
    if (!style.isGoogle || base.isEmpty) {
      _wait?.cancel();
      value = style.attribution;
      return;
    }
    final url = _viewportUrl(base, camera);
    final known = _known[url];
    if (known != null) {
      _wait?.cancel();
      value = known;
      return;
    }
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 450), () => _ask(url));
  }

  void _restyled() {
    final c = _camera;
    if (c != null) {
      look(c, dark: _dark);
    } else {
      value = mapStyle.value.attribution;
    }
  }

  static String _viewportUrl(String base, MapCamera camera) {
    final b = camera.visibleBounds;
    final whole = (b.east - b.west).abs() >= 359;
    double lng(double v) {
      final w = v > 180 ? v - 360 : (v < -180 ? v + 360 : v);
      return w.clamp(-179.99, 179.99);
    }

    String f(double v) => v.toStringAsFixed(2);
    return '$base&zoom=${camera.zoom.round().clamp(0, 22)}'
        '&north=${f(b.north.clamp(-89.99, 89.99))}'
        '&south=${f(b.south.clamp(-89.99, 89.99))}'
        '&east=${f(whole ? 179.99 : lng(b.east))}'
        '&west=${f(whole ? -179.99 : lng(b.west))}';
  }

  Future<void> _ask(String url) async {
    if (url == _asking) return;
    _asking = url;
    try {
      final r = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 8));
      if (r.statusCode != 200) return;
      final credit = (jsonDecode(r.body) as Map)['copyright'];
      if (credit is! String || credit.trim().isEmpty) return;
      if (_known.length > 200) _known.clear();
      _known[url] = credit.trim();
      if (!_gone) value = credit.trim();
    } catch (_) {
      // the fixed credit stays up
    } finally {
      if (_asking == url) _asking = '';
    }
  }

  @override
  void dispose() {
    _gone = true;
    _wait?.cancel();
    mapStyle.removeListener(_restyled);
    super.dispose();
  }
}

/// The credits a map's tiles ask for, drawn inside the map (put it last in the map's children): on Google's
/// tiles the Google Maps logo at the bottom left, and the data credit for the view at the bottom right.
/// [data] off is for maps too small for the credit, where the screen shows it once below them.
class MapCredits extends StatefulWidget {
  final bool data;
  const MapCredits({super.key, this.data = true});

  @override
  State<MapCredits> createState() => _MapCreditsState();
}

class _MapCreditsState extends State<MapCredits> {
  final _feed = MapCreditFeed();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // runs again whenever the map moves (the camera is inherited), or the theme changes
    _feed.look(
      MapCamera.of(context),
      dark: Theme.of(context).brightness == Brightness.dark,
    );
  }

  @override
  void dispose() {
    _feed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    return IgnorePointer(
      child: SizedBox.expand(
        child: ListenableBuilder(
          listenable: Listenable.merge([mapStyle, _feed]),
          builder: (context, _) => Stack(
            children: [
              if (mapStyle.value.isGoogle)
                const Positioned(left: 10, bottom: 5, child: GoogleMapsLogo()),
              if (widget.data)
                Positioned(
                  right: 6,
                  bottom: 4,
                  left: mapStyle.value.isGoogle ? 96 : 6,
                  child: Text(
                    _feed.value,
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textScaler: MediaQuery.textScalerOf(
                      context,
                    ).clamp(maxScaleFactor: 1.2),
                    style: TextStyle(fontSize: TextSize.tiny, color: hint),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Keep in step with `version:` in pubspec.yaml.
const appVersionLabel = '1.0.0 (4)';

// ------------------------------------------------------------------ press feedback
/// Shrinks a touch while pressed and springs back on release, with a haptic matched to what it does:
/// everything tappable feels physical. [feel] defaults to a light detent; pass Haptics.tap for buttons, or
/// null when the action plays its own (a like's heartbeat). A long press lands with a thud.
///
/// To VoiceOver and TalkBack it is one button that reads out what is written on it. Give an icon-only one a
/// [label] (it then speaks for the whole thing); [selected] marks a tab or a filter that is on, and [button]
/// keeps a button that is switched off (no [onTap]) announced as one.
class Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;
  final void Function()? feel;
  final String? label;
  final bool? selected;
  final bool? button;
  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = 0.96,
    this.feel = Haptics.select,
    this.label,
    this.selected,
    this.button,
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
  Widget build(BuildContext context) {
    final button = widget.button ?? widget.onTap != null;
    return Semantics(
      container: true,
      button: button,
      enabled: button ? widget.onTap != null : null,
      selected: widget.selected,
      label: widget.label,
      excludeSemantics: widget.label != null,
      onTap: widget.label != null ? widget.onTap : null,
      onLongPress: widget.label != null ? widget.onLongPress : null,
      child: _gestures(),
    );
  }

  Widget _gestures() => GestureDetector(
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
      scale: _down ? widget.scale : 1,
      // in fast; out with a little overshoot, like a spring letting go
      duration: Duration(milliseconds: _down ? 90 : 320),
      curve: _down ? Curves.easeOut : Curves.elasticOut,
      child: widget.child,
    ),
  );
}

// ------------------------------------------------------------------ buttons
/// The signature button: a flat mint pill with a soft shadow.
class MainButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool busy;
  final bool expand;
  final double height;
  final Color color;
  const MainButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.busy = false,
    this.expand = true,
    this.height = 56,
    this.color = brandDeep,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null && !busy;
    final content = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (busy)
          const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              color: Colors.white,
            ),
          )
        else ...[
          if (icon != null) ...[
            Icon(icon, color: Colors.white, size: 20),
            const SizedBox(width: 8),
          ],
          // with large text a long label shrinks to fit the button rather than being cut short
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: TextSize.title,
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
      button: true,
      feel: Haptics.tap,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 150),
        opacity: enabled || busy ? 1 : 0.45,
        child: Container(
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(height),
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
      child: Opacity(
        opacity: onTap == null ? 0.45 : 1,
        child: Container(
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(height),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 20, color: scheme.onSurface),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: TextSize.body,
                    color: scheme.onSurface,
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

/// One of a row of equal tiles under a place: an icon over a short label. The row's main action is [filled]; the
/// others are quiet, and a toggle that is on ([active]) takes a tint of [activeColor] and pops as it turns on.
class ActionTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool filled;
  final bool active;
  final Color activeColor;

  /// For a toggle: whether it is on (read out by screen readers); null for a plain button.
  final bool? toggled;
  final void Function()? feel;
  const ActionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.filled = false,
    this.active = false,
    this.activeColor = brand,
    this.toggled,
    this.feel = Haptics.tap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final bg = filled
        ? brandDeep
        : active
        ? Color.alphaBlend(
            activeColor.withValues(alpha: dark ? 0.26 : 0.15),
            scheme.surface,
          )
        : scheme.surfaceContainerHighest;
    final fg = filled ? Colors.white : scheme.onSurface;
    return Semantics(
      button: true,
      toggled: toggled,
      label: label,
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        feel: feel,
        scale: 0.94,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          // taller with larger text; the word shrinks to fit its quarter rather than being cut short
          height:
              64 +
              (MediaQuery.textScalerOf(context).scale(TextSize.small) -
                      TextSize.small) *
                  1.2,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _Burst(
                on: active,
                color: activeColor,
                child: Icon(
                  icon,
                  size: 23,
                  color: filled ? Colors.white : (active ? activeColor : fg),
                ),
              ),
              const SizedBox(height: 5),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: TextSize.small,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.1,
                      color: fg,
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
    if (widget.on && !old.on) _c.forward(from: 0);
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
/// A flat card that floats over the map: the surface colour, fully opaque, a hairline edge and a soft neutral
/// shadow. No blur and no see-through tint: the map never shows through.
class Panel extends StatelessWidget {
  final Widget child;
  final BorderRadius radius;
  final EdgeInsetsGeometry? padding;
  final bool shadow;
  const Panel({
    super.key,
    required this.child,
    this.radius = const BorderRadius.all(Radius.circular(24)),
    this.padding,
    this.shadow = true,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF16171C) : Colors.white,
        borderRadius: radius,
        border: Border.all(
          color: dark
              ? Colors.white.withValues(alpha: 0.07)
              : Colors.black.withValues(alpha: 0.05),
        ),
        boxShadow: shadow
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? 0.32 : 0.09),
                  blurRadius: 22,
                  offset: const Offset(0, 8),
                ),
              ]
            : null,
      ),
      child: child,
    );
  }
}

// ------------------------------------------------------------------ type tile
/// The kind's icon on a soft tint of its colour: used in lists, headers and search.
// Spotlist's signature: every saved place is a postage stamp. Perforated edges, a thin inner frame, flat colour.
// It is the one shape the whole app shares (rows, the place ticket, pins, Ask, the passport in Settings).

/// The outline of a postage stamp: a rectangle with round bites along every edge, one in each corner.
Path stampPath(Size s, {double? bite}) {
  final r = bite ?? stampBite(s);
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

  /// A stamp for a kind of place: its colour, tinted onto the surface, with a darker frame.
  factory Stamp.type(
    BuildContext context, {
    required String type,
    double size = 52,
    double tilt = 0,
    double elevation = 0,
  }) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final c = typeColor(type);
    return Stamp(
      size: size,
      tilt: tilt,
      elevation: elevation,
      color: Color.alphaBlend(
        c.withValues(alpha: dark ? 0.30 : 0.17),
        Theme.of(context).colorScheme.surface,
      ),
      child: Icon(
        typeIcon(type),
        size: size * 0.46,
        color: typeInk(type, dark: dark),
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

/// A small, steady tilt for a stamp, picked from an id so it never jiggles between rebuilds.
double stampTilt(int seed, {double max = 5}) =>
    (((seed * 2654435761) & 0xffff) / 0xffff * 2 - 1) * max;

class TypeTile extends StatelessWidget {
  final String type;
  final double size;
  const TypeTile({super.key, required this.type, this.size = 52});
  factory TypeTile.of(Place p, {double size = 52}) =>
      TypeTile(type: p.type, size: size);

  @override
  Widget build(BuildContext context) =>
      Stamp.type(context, type: type, size: size);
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
    // ink pressed at one size: its letters don't follow the phone's text size (the place says the same in words)
    final mark = MediaQuery.withNoTextScaling(child: _ink());
    if (!animate) return Opacity(opacity: 0.88, child: mark);
    return _landing(mark);
  }

  Widget _ink() {
    return Transform.rotate(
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
                TextSize.body,
                weight: FontWeight.w800,
                color: color,
              ).copyWith(letterSpacing: 1.6, height: 1.1),
            ),
            if (sub.isNotEmpty)
              Text(
                sub,
                style: TextStyle(
                  fontSize: TextSize.tiny,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.4,
                  color: color,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _landing(Widget mark) {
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
TextStyle tagStyle(
  BuildContext context, {
  Color? color,
  double size = TextSize.tiny,
}) => TextStyle(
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
          Text(
            text,
            style: TextStyle(
              fontSize: TextSize.small,
              fontWeight: FontWeight.w700,
              color: fg,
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
  final bool fresh; // just saved: mint rings ripple out from it
  const SpotPin({
    super.key,
    required this.place,
    this.selected = false,
    this.index = 0,
    this.fresh = false,
  });

  static const double width = 160,
      height = 110; // marker box; the pin's tip sits at the bottom centre

  @override
  Widget build(BuildContext context) {
    final c = typeColor(place.type);
    final size = selected ? 50.0 : 40.0;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final delay = (index.clamp(0, 12)) * 40;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 520 + delay),
      curve: Interval(delay / (520 + delay), 1, curve: Curves.elasticOut),
      builder: (_, t, child) => Transform.scale(
        scale: t,
        alignment: Alignment.bottomCenter,
        child: child,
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
                          color: Colors.black.withValues(alpha: 0.18),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Text(
                      place.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: TextSize.small,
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
                  painter: StampPainter(
                    fill: Colors.white,
                    elevation: selected ? 7 : 3.5,
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(size * 0.13),
                    child: Container(
                      decoration: BoxDecoration(
                        color: c,
                        borderRadius: BorderRadius.circular(2),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        typeIcon(place.type),
                        size: size * 0.42,
                        color: Colors.white,
                      ),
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
          CustomPaint(
            size: const Size(12, 7),
            painter: _PointerPainter(Colors.white),
          ),
        ],
      ),
    );
  }
}

/// Saves too close together to tell apart at this zoom: a small pile of the same paper stamps, the top one
/// inked with how many there are. The ones underneath peek out in the colours of the kinds of place inside.
class StampPile extends StatelessWidget {
  final int count;
  final List<Color> colors; // kinds in the pile, most common first
  final int index; // for a staggered drop-in
  const StampPile({
    super.key,
    required this.count,
    required this.colors,
    this.index = 0,
  });

  static const double box = 84; // marker box; the tip sits at the bottom centre

  Widget _under(double s, Color c, double angle, Offset shift) =>
      Transform.translate(
        offset: shift,
        child: Transform.rotate(
          angle: angle,
          child: CustomPaint(
            painter: const StampPainter(fill: Colors.white, elevation: 2.5),
            child: SizedBox.square(
              dimension: s,
              child: Padding(
                padding: EdgeInsets.all(s * 0.13),
                child: ColoredBox(color: c),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final s = count < 10
        ? 42.0
        : count < 100
        ? 46.0
        : 50.0;
    final under = colors.isEmpty ? [typeColor('other')] : colors;
    final delay = (index.clamp(0, 12)) * 40;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 520 + delay),
      curve: Interval(delay / (520 + delay), 1, curve: Curves.elasticOut),
      builder: (_, t, child) => Transform.scale(
        scale: t,
        alignment: Alignment.bottomCenter,
        child: child,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: s + 18,
            height: s + 8,
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                if (count > 2)
                  _under(
                    s * 0.92,
                    under[under.length > 2 ? 2 : under.length - 1],
                    0.24,
                    const Offset(9, -4),
                  ),
                _under(
                  s * 0.92,
                  under[under.length > 1 ? 1 : 0],
                  -0.27,
                  const Offset(-9, 3),
                ),
                CustomPaint(
                  painter: const StampPainter(fill: Colors.white, elevation: 4),
                  child: SizedBox.square(
                    dimension: s,
                    child: Padding(
                      padding: EdgeInsets.all(s * 0.13),
                      child: Container(
                        decoration: BoxDecoration(
                          color: ink,
                          borderRadius: BorderRadius.circular(2),
                        ),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        // a fixed-size stamp: big system text shrinks to fit rather than spilling out
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '$count',
                            maxLines: 1,
                            style: display(
                              count < 100 ? s * 0.4 : s * 0.32,
                              weight: FontWeight.w800,
                              color: Colors.white,
                              height: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          CustomPaint(
            size: const Size(12, 7),
            painter: _PointerPainter(Colors.white),
          ),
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

class _PointerPainter extends CustomPainter {
  final Color color;
  _PointerPainter(this.color);
  @override
  void paint(Canvas canvas, Size s) {
    final p = Path()
      ..moveTo(0, 0)
      ..lineTo(s.width, 0)
      ..lineTo(s.width / 2, s.height)
      ..close();
    canvas.drawPath(p, Paint()..color = Colors.white);
    final inner = Path()
      ..moveTo(2.5, 0)
      ..lineTo(s.width - 2.5, 0)
      ..lineTo(s.width / 2, s.height - 2.6)
      ..close();
    canvas.drawPath(inner, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_PointerPainter old) => old.color != color;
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
    duration: const Duration(seconds: 2),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: AnimatedBuilder(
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
                BoxShadow(color: Colors.black26, blurRadius: 6),
              ],
            ),
          ),
        ],
      ),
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
  @override
  Widget build(BuildContext context) {
    final pts = widget.places.where((p) => p.hasLocation).toList();
    if (pts.isEmpty) return const SizedBox.shrink();
    final coords = [for (final p in pts) LatLng(p.lat!, p.lng!)];
    return ClipRRect(
      borderRadius: widget.radius,
      child: SizedBox(
        height: widget.height,
        child: FlutterMap(
          options: MapOptions(
            backgroundColor: mapLand(context),
            backgroundGridOptions: null,
            initialCenter: coords.first,
            initialZoom: widget.zoom,
            initialCameraFit: coords.length > 1
                ? CameraFit.coordinates(
                    coordinates: coords,
                    padding: const EdgeInsets.fromLTRB(40, 70, 40, 30),
                    maxZoom: widget.zoom,
                  )
                : null,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.none,
            ),
          ),
          children: [
            spotTiles(context),
            MarkerLayer(
              markers: [
                for (final (i, p) in pts.indexed)
                  Marker(
                    point: LatLng(p.lat!, p.lng!),
                    width: SpotPin.width,
                    height: SpotPin.height,
                    alignment: Alignment.topCenter,
                    child: IgnorePointer(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: SpotPin(place: p, index: i),
                      ),
                    ),
                  ),
              ],
            ),
            const MapCredits(),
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

/// Bobs its child gently up and down, forever: empty states feel alive rather than broken.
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
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: AnimatedBuilder(
      animation: _c,
      builder: (_, child) {
        final e = Curves.easeInOutSine.transform(_c.value);
        return Transform.translate(
          offset: Offset(0, -widget.lift * e),
          child: Transform.rotate(angle: (e - 0.5) * 0.08, child: child),
        );
      },
      child: widget.child,
    ),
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
  color: const Color(0xFFFBF8F2),
  frame: ink.withValues(alpha: 0.55),
  tilt: tilt,
  elevation: elevation,
  // an emoji drawn as a plain glyph (some ✈ or ❤) takes the text colour: dark ink, so it shows on the paper
  child: Text(
    emoji,
    style: TextStyle(fontSize: size * 0.46, color: const Color(0xFF2B2722)),
  ),
);

// ------------------------------------------------------------------ tab pages
/// A page behind one of the bottom bar's tabs. Its big title scrolls away under a flat bar that then shows the
/// title small, so the page always says where you are and nothing ever runs under the status bar. Pull down
/// to [onRefresh].
class TabPage extends StatefulWidget {
  final String title;
  final String? subtitle;
  final Widget? action;
  final List<Widget> slivers;
  final Future<void> Function()? onRefresh;
  const TabPage({
    super.key,
    required this.title,
    this.subtitle,
    this.action,
    required this.slivers,
    this.onRefresh,
  });

  @override
  State<TabPage> createState() => _TabPageState();
}

class _TabPageState extends State<TabPage> {
  final _scroll = ScrollController();

  /// 0 while the big title shows, 1 once it has gone under the bar.
  final _small = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      final t = ((_scroll.offset - 30) / 24).clamp(0.0, 1.0);
      if (t != _small.value) _small.value = t;
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    _small.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final top = MediaQuery.paddingOf(context).top;
    final bg = theme.scaffoldBackgroundColor;
    Widget list = CustomScrollView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, top + 16, 16, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          widget.title,
                          style: display(
                            TextSize.hero,
                            weight: FontWeight.w800,
                          ),
                        ),
                      ),
                      if (widget.subtitle != null) ...[
                        const SizedBox(height: 5),
                        Text(
                          widget.subtitle!,
                          style: TextStyle(
                            color: theme.hintColor,
                            fontSize: TextSize.body,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (widget.action != null) ...[
                  const SizedBox(width: 12),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: widget.action!,
                  ),
                ],
              ],
            ),
          ),
        ),
        ...widget.slivers,
        const SliverToBoxAdapter(child: SizedBox(height: 32)),
      ],
    );
    if (widget.onRefresh != null) {
      list = RefreshIndicator(
        onRefresh: widget.onRefresh!,
        edgeOffset: top + 8,
        color: theme.colorScheme.primary,
        backgroundColor: theme.colorScheme.surface,
        child: list,
      );
    }
    return Scaffold(
      body: Stack(
        children: [
          list,
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: ValueListenableBuilder<double>(
                valueListenable: _small,
                builder: (context, t, _) => Column(
                  children: [
                    Container(height: top, color: bg),
                    Opacity(
                      opacity: t,
                      child: Container(
                        height: 46,
                        decoration: BoxDecoration(
                          color: bg,
                          border: Border(
                            bottom: BorderSide(
                              color: theme.colorScheme.outlineVariant,
                              width: 0.8,
                            ),
                          ),
                        ),
                        alignment: Alignment.center,
                        child: ExcludeSemantics(
                          child: Transform.translate(
                            offset: Offset(0, (1 - t) * 6),
                            child: Text(
                              widget.title,
                              style: display(
                                TextSize.title,
                                weight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The one action a tab's title carries ("Join", "Add"): a small tinted pill, quieter than a main button.
class HeaderButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const HeaderButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? brand : brandDeep;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        feel: Haptics.tap,
        child: Container(
          height: 40,
          padding: const EdgeInsets.fromLTRB(12, 0, 16, 0),
          decoration: BoxDecoration(
            color: brand.withValues(alpha: dark ? 0.18 : 0.12),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: fg),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: fg,
                  fontWeight: FontWeight.w800,
                  fontSize: TextSize.body,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The width to decode a post's cover at for a small tile: a reel's cover is about 1080 px wide and these tiles
/// are under 100 points, so decoding it whole wastes memory and stalls a scrolling list. Twice the tile keeps a
/// wide video cover sharp under BoxFit.cover.
int thumbDecodeWidth(BuildContext context, double side) =>
    (side * 2 * MediaQuery.devicePixelRatioOf(context)).round();
