import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../api.dart';
import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'rate.dart';

/// The year the recap is about: this year from December on, last year in January and February.
int recapYear([DateTime? now]) {
  final d = now ?? DateTime.now();
  return d.month <= 2 ? d.year - 1 : d.year;
}

/// Recap season: December to February, when people look back.
bool recapSeason([DateTime? now]) {
  final m = (now ?? DateTime.now()).month;
  return m == 12 || m <= 2;
}

void openRecap(BuildContext context, {int? year}) {
  Haptics.tap();
  Navigator.of(context).push(
    PageRouteBuilder(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 380),
      pageBuilder: (_, _, _) => RecapScreen(year: year ?? recapYear()),
      transitionsBuilder: (_, a, _, child) => FadeTransition(
        opacity: a,
        child: ScaleTransition(
          scale: Tween(
            begin: 1.06,
            end: 1.0,
          ).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
          child: child,
        ),
      ),
    ),
  );
}

const _pageColors = [
  Color(0xFF2F6F5E),
  Color(0xFF8A4B3C),
  Color(0xFF2E5E73),
  Color(0xFF55507A),
  Color(0xFF8A6A2F),
  Color(0xFF3F6B45),
  Color(0xFF3E4F7A),
  Color(0xFF1E2430),
];

class RecapScreen extends StatefulWidget {
  final int year;
  const RecapScreen({super.key, required this.year});
  @override
  State<RecapScreen> createState() => _RecapScreenState();
}

class _RecapScreenState extends State<RecapScreen>
    with SingleTickerProviderStateMixin {
  static const pageTime = Duration(milliseconds: 5600);
  late final AnimationController timer =
      AnimationController(vsync: this, duration: pageTime)
        ..addStatusListener((st) {
          if (st == AnimationStatus.completed) _next(auto: true);
        });
  Recap? recap;
  String? error;
  Uint8List? card;
  int page = 0;
  List<String> pages = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    timer.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final api = context.read<AppState>().api;
    try {
      final r = await api.recap(widget.year);
      if (!mounted) return;
      setState(() {
        recap = r;
        pages = [
          'intro',
          if (r.visited == 0) 'empty',
          if (r.visited > 0) 'count',
          if (r.cityCount > 0) 'cities',
          if (r.visited >= 2 && r.personaType.isNotEmpty) 'persona',
          if (r.visited >= 2) 'months',
          if (r.top.isNotEmpty) 'top',
          if (r.votesDecided > 0) 'votes',
          if (r.visited > 0) 'share',
        ];
      });
      timer.forward(from: 0);
      if (r.visited > 0) {
        api
            .recapCard(widget.year)
            .then((b) {
              if (mounted) setState(() => card = b);
            })
            .catchError((_) {});
      }
    } catch (e) {
      if (mounted) setState(() => error = friendlyError(e));
    }
  }

  void _go(int i) {
    if (i < 0 || i >= pages.length) return;
    setState(() => page = i);
    pages[i] == 'top' ? Haptics.celebrate() : Haptics.tick();
    if (pages[i] == 'share' || pages[i] == 'empty') {
      timer.value = 1; // the last page stays
      timer.stop();
    } else {
      timer.forward(from: 0);
    }
  }

  void _next({bool auto = false}) {
    if (page < pages.length - 1) {
      _go(page + 1);
    } else if (!auto) {
      Navigator.pop(context);
    }
  }

  Future<void> _share(BuildContext bc) async {
    final b = card;
    if (b == null) return;
    Haptics.tap();
    final box = bc.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile.fromData(
            b,
            mimeType: 'image/jpeg',
            name: 'spotlist-${widget.year}.jpg',
          ),
        ],
        fileNameOverrides: ['spotlist-${widget.year}.jpg'],
        text: 'My ${widget.year} on Spotlist 📍',
        sharePositionOrigin: box == null
            ? null
            : box.localToGlobal(Offset.zero) & box.size,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final tone = _pageColors[page % _pageColors.length];
    final kind = pages.isEmpty ? 'intro' : pages[page];
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: AnimatedContainer(
          duration: const Duration(milliseconds: 500),
          curve: Curves.easeOut,
          decoration: BoxDecoration(color: tone),
          child: Stack(
            children: [
              // taps: left third goes back, the rest goes on; hold to pause
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => d.localPosition.dx < mq.size.width / 3
                      ? _go(page - 1)
                      : _next(),
                  onLongPressStart: (_) => timer.stop(),
                  onLongPressEnd: (_) {
                    if (kind != 'share' && kind != 'empty') timer.forward();
                  },
                ),
              ),
              Positioned.fill(
                child: SafeArea(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                        child: Row(
                          children: [
                            for (var i = 0; i < math.max(1, pages.length); i++)
                              Expanded(
                                child: Container(
                                  height: 3.5,
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.3),
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                  child: AnimatedBuilder(
                                    animation: timer,
                                    builder: (_, _) => FractionallySizedBox(
                                      alignment: Alignment.centerLeft,
                                      widthFactor: i < page
                                          ? 1
                                          : (i == page ? timer.value : 0),
                                      child: Container(
                                        decoration: BoxDecoration(
                                          color: Colors.white,
                                          borderRadius: BorderRadius.circular(
                                            2,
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
                      Row(
                        children: [
                          const SizedBox(width: 18),
                          Text(
                            'Spotlist · ${widget.year}',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.9),
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            onPressed: () => Navigator.pop(context),
                            icon: const Icon(
                              Icons.close_rounded,
                              color: Colors.white,
                            ),
                            tooltip: 'Close',
                          ),
                        ],
                      ),
                      Expanded(
                        child: IgnorePointer(
                          ignoring: kind != 'share' && kind != 'empty',
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 420),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeIn,
                            // fill the page so left-aligned pages stay on the left edge
                            layoutBuilder: (cur, prev) => Stack(
                              fit: StackFit.expand,
                              children: [...prev, ?cur],
                            ),
                            transitionBuilder: (w, a) => FadeTransition(
                              opacity: a,
                              child: ScaleTransition(
                                scale: Tween(begin: 0.94, end: 1.0).animate(a),
                                child: w,
                              ),
                            ),
                            child: KeyedSubtree(
                              key: ValueKey('$kind-$page'),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  28,
                                  10,
                                  28,
                                  24,
                                ),
                                child: _pageFor(kind),
                              ),
                            ),
                          ),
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
    );
  }

  Widget _pageFor(String kind) {
    final r = recap;
    if (r == null) {
      return Center(
        child: error == null
            ? const CircularProgressIndicator(
                color: Colors.white,
                strokeWidth: 2.4,
              )
            : Text(error!, textAlign: TextAlign.center, style: _body),
      );
    }
    return switch (kind) {
      'intro' => _Intro(year: r.year),
      'empty' => _Empty(year: r.year),
      'count' => _Count(r: r),
      'cities' => _Cities(r: r),
      'persona' => _Persona(r: r),
      'months' => _Months(r: r),
      'top' => _Top(r: r),
      'votes' => _Votes(r: r),
      _ => _SharePage(
        year: r.year,
        card: card,
        onShare: _share,
        onDone: () => Navigator.pop(context),
      ),
    };
  }
}

const _body = TextStyle(
  color: Colors.white,
  fontWeight: FontWeight.w700,
  fontSize: 18,
  height: 1.35,
);
TextStyle _soft([double size = 18]) => TextStyle(
  color: Colors.white.withValues(alpha: 0.86),
  fontWeight: FontWeight.w700,
  fontSize: size,
  height: 1.35,
);

class _Intro extends StatelessWidget {
  final int year;
  const _Intro({required this.year});
  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Floaty(lift: 8, child: Text('🗺️', style: TextStyle(fontSize: 84))),
      const SizedBox(height: 22),
      FadeSlideIn(
        child: Text('Your', style: display(40, color: Colors.white)),
      ),
      FadeSlideIn(
        index: 1,
        child: Text(
          '$year',
          style: display(120, color: Colors.white, height: 0.95),
        ),
      ),
      FadeSlideIn(
        index: 2,
        child: Text('on Spotlist', style: display(40, color: Colors.white)),
      ),
      const SizedBox(height: 22),
      FadeSlideIn(
        index: 3,
        child: Text(
          'Where you went, what you loved, and your #1 spot.',
          style: _soft(),
        ),
      ),
      const SizedBox(height: 40),
      FadeSlideIn(index: 4, child: Text('Tap to begin  →', style: _soft(15))),
    ],
  );
}

class _Empty extends StatelessWidget {
  final int year;
  const _Empty({required this.year});
  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text('🧭', style: TextStyle(fontSize: 72)),
      const SizedBox(height: 18),
      Text(
        'Your $year starts with one “Been”',
        style: display(36, color: Colors.white),
      ),
      const SizedBox(height: 12),
      Text(
        'Open a place you went to and tap “Been?”. Say how it was, and your recap fills up with where you went and what you loved.',
        style: _soft(),
      ),
      const SizedBox(height: 28),
      _WhiteButton(label: 'Got it', onTap: () => Navigator.pop(context)),
    ],
  );
}

class _Count extends StatelessWidget {
  final Recap r;
  const _Count({required this.r});
  @override
  Widget build(BuildContext context) {
    final more = r.saved - r.visited;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FadeSlideIn(
          child: Text(
            'This year you went to',
            style: display(30, color: Colors.white),
          ),
        ),
        CountUp(
          value: r.visited,
          text: (v) => '$v',
          style: display(170, color: Colors.white, height: 1.05),
        ),
        FadeSlideIn(
          index: 2,
          child: Text(
            r.visited == 1 ? 'place' : 'places',
            style: display(40, color: Colors.white),
          ),
        ),
        const SizedBox(height: 26),
        if (more > 0)
          FadeSlideIn(
            index: 4,
            child: Text(
              '…and saved $more more for next time.',
              style: _soft(20),
            ),
          ),
        if (r.first != null) ...[
          const SizedBox(height: 10),
          FadeSlideIn(
            index: 5,
            child: Text(
              'It started with ${r.first!.name} ${r.first!.emoji}',
              style: _soft(16),
            ),
          ),
        ],
      ],
    );
  }
}

class _Cities extends StatelessWidget {
  final Recap r;
  const _Cities({required this.r});
  @override
  Widget build(BuildContext context) {
    final top = r.cities.isEmpty ? 1 : r.cities.first.count;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FadeSlideIn(
          child: Text(
            r.cityCount == 1
                ? 'All in one city'
                : 'Across ${r.cityCount} cities',
            style: display(44, color: Colors.white),
          ),
        ),
        if (r.countryCount > 1)
          FadeSlideIn(
            index: 1,
            child: Text('in ${r.countryCount} countries 🌍', style: _soft(22)),
          ),
        const SizedBox(height: 26),
        for (final (i, c) in r.cities.take(5).indexed)
          FadeSlideIn(
            index: i + 2,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  SizedBox(
                    width: 34,
                    child: Text(
                      '${i + 1}',
                      style: display(
                        26,
                        color: Colors.white.withValues(alpha: 0.75),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.city,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 21,
                          ),
                        ),
                        const SizedBox(height: 5),
                        LayoutBuilder(
                          builder: (_, k) => TweenAnimationBuilder<double>(
                            tween: Tween(begin: 0, end: c.count / top),
                            duration: Duration(milliseconds: 700 + 120 * i),
                            curve: Curves.easeOutCubic,
                            builder: (_, v, _) => Container(
                              width: math.max(10, k.maxWidth * 0.8 * v),
                              height: 8,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(
                                  alpha: i == 0 ? 1 : 0.55,
                                ),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text('${c.count}', style: display(24, color: Colors.white)),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _Persona extends StatelessWidget {
  final Recap r;
  const _Persona({required this.r});
  @override
  Widget build(BuildContext context) {
    const plural = {
      'restaurant': 'restaurants',
      'cafe': 'cafés',
      'bar': 'bars',
      'food': 'food spots',
      'attraction': 'sights',
      'nature': 'outdoor spots',
      'shopping': 'shops',
      'accommodation': 'stays',
      'event': 'events',
      'activity': 'activities',
    };
    final label = plural[r.personaType];
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FadeSlideIn(child: Text('Your vibe this year', style: _soft(20))),
        const SizedBox(height: 18),
        Floaty(
          lift: 10,
          child: Text(r.personaEmoji, style: const TextStyle(fontSize: 110)),
        ),
        const SizedBox(height: 18),
        FadeSlideIn(
          index: 1,
          child: Text('The', style: display(34, color: Colors.white)),
        ),
        FadeSlideIn(
          index: 2,
          child: Text(
            r.personaTitle,
            style: display(58, color: Colors.white, height: 1.0),
          ),
        ),
        const SizedBox(height: 18),
        FadeSlideIn(
          index: 3,
          child: Text(
            label == null
                ? '${r.personaShare}% of the places you went to were spots like this.'
                : '${r.personaShare}% of the places you went to were $label.',
            style: _soft(19),
          ),
        ),
      ],
    );
  }
}

class _Months extends StatelessWidget {
  final Recap r;
  const _Months({required this.r});
  @override
  Widget build(BuildContext context) {
    final peak = r.months.fold(0, math.max);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FadeSlideIn(
          child: Text(r.busiestName, style: display(64, color: Colors.white)),
        ),
        FadeSlideIn(
          index: 1,
          child: Text(
            'was your busiest month',
            style: display(30, color: Colors.white),
          ),
        ),
        const SizedBox(height: 8),
        if (r.busiestMonth != null)
          FadeSlideIn(
            index: 2,
            child: Text(
              '${r.months[r.busiestMonth!]} ${r.months[r.busiestMonth!] == 1 ? 'place' : 'places'} in one month',
              style: _soft(18),
            ),
          ),
        const SizedBox(height: 34),
        SizedBox(
          height: 200,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var m = 0; m < 12; m++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TweenAnimationBuilder<double>(
                          tween: Tween(
                            begin: 0,
                            end: peak == 0 ? 0 : r.months[m] / peak,
                          ),
                          duration: Duration(milliseconds: 600 + 60 * m),
                          curve: Curves.easeOutBack,
                          builder: (_, v, _) => Container(
                            height: 8 + 150 * v.clamp(0.0, 1.2),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(
                                alpha: m == r.busiestMonth ? 1 : 0.38,
                              ),
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'JFMAMJJASOND'[m],
                          style: TextStyle(
                            color: Colors.white.withValues(
                              alpha: m == r.busiestMonth ? 1 : 0.7,
                            ),
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Top extends StatelessWidget {
  final Recap r;
  const _Top({required this.r});
  @override
  Widget build(BuildContext context) {
    final best = r.top.first;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FadeSlideIn(child: Text('Your #1 spot of ${r.year}', style: _soft(20))),
        const SizedBox(height: 16),
        FadeSlideIn(
          index: 1,
          child: Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(28),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.18),
                  blurRadius: 30,
                  offset: const Offset(0, 14),
                ),
              ],
            ),
            child: Row(
              children: [
                Floaty(
                  lift: 4,
                  child: TypeTile(type: best.type, emoji: best.emoji, size: 72),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        best.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: display(26, color: const Color(0xFF0F172A)),
                      ),
                      if (best.city.isNotEmpty)
                        Text(
                          best.city,
                          style: const TextStyle(
                            color: Color(0xFF64748B),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                    ],
                  ),
                ),
                if (best.score != null)
                  TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: best.score!),
                    duration: const Duration(milliseconds: 1400),
                    curve: Curves.easeOutCubic,
                    builder: (_, v, _) => Container(
                      width: 66,
                      height: 66,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: scoreColor(best.score!),
                      ),
                      child: Text(
                        v.toStringAsFixed(1),
                        style: display(22, color: Colors.white),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 22),
        for (final (i, p) in r.top.skip(1).take(4).indexed)
          FadeSlideIn(
            index: i + 2,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  SizedBox(
                    width: 34,
                    child: Text(
                      '${i + 2}',
                      style: display(
                        24,
                        color: Colors.white.withValues(alpha: 0.75),
                      ),
                    ),
                  ),
                  Text(p.emoji, style: const TextStyle(fontSize: 22)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 19,
                      ),
                    ),
                  ),
                  if (p.score != null)
                    Text(
                      p.score!.toStringAsFixed(1),
                      style: display(20, color: Colors.white),
                    ),
                ],
              ),
            ),
          ),
        if (r.rated == 0)
          FadeSlideIn(
            index: 6,
            child: Text(
              'Rate the places you went to and this becomes your real top 5.',
              style: _soft(15),
            ),
          ),
      ],
    );
  }
}

class _Votes extends StatelessWidget {
  final Recap r;
  const _Votes({required this.r});
  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Floaty(lift: 8, child: Text('🗳️', style: TextStyle(fontSize: 90))),
      const SizedBox(height: 20),
      FadeSlideIn(
        child: Text('You ended', style: display(36, color: Colors.white)),
      ),
      FadeSlideIn(
        index: 1,
        child: Text(
          '${r.votesDecided} “where should we go?” ${r.votesDecided == 1 ? 'debate' : 'debates'}',
          style: display(44, color: Colors.white),
        ),
      ),
      const SizedBox(height: 14),
      FadeSlideIn(
        index: 2,
        child: Text('Your friends thank you.', style: _soft(20)),
      ),
    ],
  );
}

class _SharePage extends StatelessWidget {
  final int year;
  final Uint8List? card;
  final Future<void> Function(BuildContext) onShare;
  final VoidCallback onDone;
  const _SharePage({
    required this.year,
    required this.card,
    required this.onShare,
    required this.onDone,
  });

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Text(
        'Your $year, in one picture',
        style: display(28, color: Colors.white),
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: 16),
      Expanded(
        child: Center(
          child: AspectRatio(
            aspectRatio: 1080 / 1920,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 400),
              child: card == null
                  ? Container(
                      key: const ValueKey('wait'),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(22),
                      ),
                      child: const Center(
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2.4,
                        ),
                      ),
                    )
                  : Container(
                      key: const ValueKey('card'),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(22),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.35),
                            blurRadius: 30,
                            offset: const Offset(0, 14),
                          ),
                        ],
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Image.memory(
                        card!,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                      ),
                    ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 18),
      Builder(
        builder: (bc) => _WhiteButton(
          label: card == null ? 'Getting it ready…' : 'Share my $year',
          icon: Icons.ios_share_rounded,
          onTap: card == null ? null : () => onShare(bc),
        ),
      ),
      const SizedBox(height: 6),
      TextButton(
        onPressed: onDone,
        child: const Text(
          'Done',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w800,
            fontSize: 16,
          ),
        ),
      ),
    ],
  );
}

class _WhiteButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  const _WhiteButton({required this.label, this.icon, this.onTap});
  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    child: AnimatedOpacity(
      duration: const Duration(milliseconds: 200),
      opacity: onTap == null ? 0.7 : 1,
      child: Container(
        height: 56,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, color: const Color(0xFF0F172A), size: 20),
              const SizedBox(width: 8),
            ],
            Text(
              label,
              style: const TextStyle(
                color: Color(0xFF0F172A),
                fontWeight: FontWeight.w800,
                fontSize: 17,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The banner on the Saves tab in recap season.
class RecapBanner extends StatelessWidget {
  const RecapBanner({super.key});
  @override
  Widget build(BuildContext context) {
    final y = recapYear();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: Pressable(
        onTap: () => openRecap(context, year: y),
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          decoration: BoxDecoration(
            color: const Color(0xFF2F6F5E),
            borderRadius: BorderRadius.circular(22),
          ),
          child: Row(
            children: [
              const Floaty(
                lift: 3,
                child: Text('🗓️', style: TextStyle(fontSize: 26)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Your $y recap is ready',
                      style: display(18, color: Colors.white),
                    ),
                    Text(
                      'Where you went, what you loved, your #1',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.9),
                        fontWeight: FontWeight.w600,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.play_circle_fill_rounded,
                color: Colors.white,
                size: 32,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
