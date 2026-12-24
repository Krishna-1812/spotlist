import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../haptics.dart';
import '../models.dart';
import '../saves.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';

/// "Where shall we go?" Shuffles the stamps and puts one down: a place from [places] you haven't been to yet.
/// [onOpen] shows the one they like.
Future<void> showPick(
  BuildContext context,
  List<Place> places, {
  (double, double)? from,
  required ValueChanged<Place> onOpen,
  math.Random? dice,
}) async {
  final draw = drawOrder(places, dice ?? math.Random(), from: from);
  if (draw.isEmpty) {
    Haptics.knock();
    toast(
      context,
      places.isEmpty
          ? 'Nothing to pick from here yet'
          : "You've been to every place here",
    );
    return;
  }
  Haptics.tap();
  final open = await showModalBottomSheet<Place>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _PickSheet(draw: draw),
  );
  if (open != null) onOpen(open);
}

class _PickSheet extends StatefulWidget {
  final List<Place> draw;
  const _PickSheet({required this.draw});
  @override
  State<_PickSheet> createState() => _PickSheetState();
}

class _PickSheetState extends State<_PickSheet> {
  int _at = 0; // the one drawn
  int _flick = 0; // stamps still to flick past before it lands
  Timer? _next;

  List<Place> get _draw => widget.draw;
  Place get _place => _draw[_at];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_next == null && _flick == 0) _shuffle();
  }

  /// Flicks past a few others, slower and slower, and then puts one down.
  void _shuffle() {
    if (calm(context) || _draw.length < 3) return;
    _flick = math.min(9, _draw.length + 3);
    _tick();
  }

  void _tick() {
    _next = Timer(Duration(milliseconds: 60 + (10 - _flick) * 14), () {
      if (!mounted) return;
      setState(() => _flick--);
      if (_flick > 0) {
        Haptics.tick();
        _tick();
      } else {
        Haptics.thud();
      }
    });
  }

  void _another() {
    Haptics.tap();
    _next?.cancel();
    setState(() => _at = (_at + 1) % _draw.length);
    _shuffle();
  }

  @override
  void dispose() {
    _next?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = _place;
    final landed = _flick == 0;
    final face = landed ? p : _draw[(_at + _flick) % _draw.length];
    final more = p.summary.isNotEmpty ? p.summary : p.note;
    final far = p.distanceM;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'HOW ABOUT',
              textAlign: TextAlign.center,
              style: tagStyle(context, size: 12),
            ),
            const SizedBox(height: 14),
            SizedBox(
              height: 156,
              child: Center(
                child: landed
                    ? Thump(
                        key: ValueKey('landed-$_at'),
                        child: PlaceStamp(
                          p,
                          size: 144,
                          tilt: stampTilt(p.id, max: 5),
                          elevation: 5,
                        ),
                      )
                    : PlaceStamp(
                        face,
                        size: 132,
                        tilt: stampTilt(face.id + _flick, max: 9),
                        elevation: 3,
                      ),
              ),
            ),
            const SizedBox(height: 14),
            // the words keep their room while the stamps fly by, so the buttons never move under a finger
            AnimatedOpacity(
              duration: const Duration(milliseconds: 200),
              opacity: landed ? 1 : 0,
              child: Semantics(
                liveRegion: true,
                child: Column(
                  children: [
                    WholeWords(
                      child: Text(
                        p.name,
                        maxLines: 3,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: display(28, weight: FontWeight.w800),
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      [
                        p.line,
                        if (far != null && far < 200000)
                          '${fmtDistance(far)} away',
                      ].join(' · '),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: theme.hintColor,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (more.isNotEmpty) ...[
                      const SizedBox(height: 9),
                      Text(
                        more,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(height: 1.4),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            MainButton(
              label: 'Take me there',
              icon: Icons.directions_rounded,
              onTap: landed ? () => openUrl(context, mapsLinkFor(p)) : null,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                if (_draw.length > 1) ...[
                  Expanded(
                    child: SoftButton(
                      label: 'Another one',
                      icon: Icons.casino_rounded,
                      height: 50,
                      onTap: _another,
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: SoftButton(
                    label: 'See more',
                    icon: Icons.info_outline_rounded,
                    height: 50,
                    onTap: landed ? () => Navigator.pop(context, p) : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
